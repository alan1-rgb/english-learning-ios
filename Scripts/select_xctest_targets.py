"""根据 Git 变更文件自动选择本次 CI 需要执行的 XCTest 测试类。

设计原则（Fail-Safe / 宁可多跑，绝不漏测）：
1. Level 1（强制全量）：修改了 Core/App/Resources 共享层、任意 .xcassets 资源目录、
   project.yml、测试工作流、本脚本/校验脚本、全局网络夹具 MockURLProtocol.swift，
   或命中了任何未知路径、git diff 执行失败、非手动模式变更为空时，
   全部安全回退到全量测试（scope=full，skip_xctest=False）。
2. Level 2（纯文档与非 XCTest 工具忽略列表）：docs/**、Docs/**、Documentation/** 下的
   Markdown 与图片等文档资产（如 docs/design/*.md、docs/design/assets/*.png/.jpg），
   仓库根目录与 .github/ 下的 *.md 文档，以及不参与 XCTest 的独立工具/工作流变更，
   不会扩展测试范围；如果整次变更全部落在忽略列表内，则判定为 scope=smoke 且
   skip_xctest=True，CI 跳过 macOS 工程生成、模拟器创建与 XCTest 执行。
   注意：App 内的 Assets.xcassets 图片及非文档目录图片属于代码/未知资源，绝不能跳过。
3. Level 3（Feature 模块映射）：修改 Features/<Module>/** 时，展开为该模块的直接测试
   文件 + 跨模块联动测试文件，并解析这些 Swift 文件内声明的全部 XCTestCase 类名。
4. Level 4（Tests 直接变更与聚合收敛）：修改含 XCTestCase 的测试文件时直接提取其类名；
   修改模块专属 *TestSupport.swift 时展开为该模块完整测试集；重命名双边路径均参与判定；
   当选中类数达到全仓类数的 65% 及以上时，自动升级为全量测试。

仅使用 Python 3 标准库，可在 Linux 与 macOS 上离线直接运行。
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from typing import Dict, Iterable, List, Optional, Sequence, Set, Tuple


# Xcode 工程中唯一的单元测试 target 名称（对应 project.yml 中的 EnglishLearningTests）
TEST_TARGET_NAME = "EnglishLearningTests"

# 当去重后的选中 XCTestCase 类数占比达到或超过此阈值时，自动升级为全量执行，
# 避免命令行参数过长及收益倒挂。
FULL_UPGRADE_RATIO = 0.65

# ---------------------------------------------------------------------------
# Level 1：强制全量回退规则
# 只要 diff 中任意一个文件命中下方前缀、精确路径或任意 .xcassets 资源目录，
# 就直接回退到 scope = "full"，绝不跳过 XCTest。
# ---------------------------------------------------------------------------
FORCE_FULL_PREFIXES: Tuple[str, ...] = (
    "Core/",
    "App/",
    "Resources/",
)

FORCE_FULL_FILES: frozenset[str] = frozenset({
    "project.yml",
    ".github/workflows/ios-tests.yml",
    "Scripts/validate_scaffold.py",
    "Scripts/select_xctest_targets.py",
    "Scripts/xctest_results.py",
    "Scripts/run_xctest.sh",
    ".github/workflows/ios-ipa.yml",
    "Tests/MockURLProtocol.swift",
})

# ---------------------------------------------------------------------------
# Level 2：忽略列表（纯文档资产与不参与 XCTest 的独立工具/工作流）
# 如果所有变更文件都命中这里，最终进入 scope = "smoke" 且 skip_xctest = True，
# 让 CI 仅做静态校验并跳过耗时的 macOS 构建和 XCTest 执行。
# ---------------------------------------------------------------------------
# 纯文档目录前缀（不区分大小写）：这些目录均不在 project.yml 的任何编译或打包目标内，
# 其下的 Markdown 文档与设计图片（如 docs/design/*.md、docs/design/assets/*.png/.jpg）
# 都属于纯文档资产。注意：图片跳过严格限定在这些文档目录内，不能放行 App 资源图片。
DOC_DIR_PREFIXES: Tuple[str, ...] = (
    "docs/",
    "documentation/",
)

# 兼容保留的显式文档目录前缀清单（便于阅读与排查）
IGNORED_PREFIXES: Tuple[str, ...] = (
    "Docs/",
    "docs/",
    "Documentation/",
)

# 仓库根目录与 .github/ 下允许按纯文档判定的 Markdown 扩展名（不区分大小写）。
# 注意：Features/、App/、Core/、Resources/、Tests/ 下的文件不走此规则，
# 防止把可能被 XcodeGen 打包进 App Bundle 的文件误判为纯文档。
ROOT_MARKDOWN_EXTENSIONS: Tuple[str, ...] = (
    ".md",
    ".markdown",
)

IGNORED_FILES: frozenset[str] = frozenset({
    "README.md",
    ".gitignore",
    ".github/workflows/ios-simulator-screenshot.yml",
    "Scripts/capture_simulator_screenshots.py",
    "Scripts/generate_assets.py",
    "Scripts/generate_sidestore_source.py",
    "Scripts/package_unsigned_ipa.sh",
    "Scripts/test_distribution.py",
    "Scripts/test_select_xctest_targets.py",
})


@dataclass(frozen=True)
class ModuleTestMapping:
    """描述单个 Feature 模块对应的测试文件映射规则。

    字段说明：
    - direct_files：精确列出的本模块直接测试文件名（位于 Tests/ 下）
    - direct_prefixes：按文件名前缀自动匹配本模块含 XCTestCase 的测试文件
      （用于 Chat*.swift / Lesson*.swift 等文件数较多的模块，新增同类测试自动纳入）
    - linked_files：跨模块联动测试文件名（防隐式回归）
    """

    direct_files: Tuple[str, ...] = ()
    direct_prefixes: Tuple[str, ...] = ()
    linked_files: Tuple[str, ...] = ()


# ---------------------------------------------------------------------------
# Level 3：Features/<Module>/** 模块 → 测试文件映射表
# 键名必须与仓库 Features/ 下的子目录名完全一致（由单元测试守卫保证不遗漏）。
# ---------------------------------------------------------------------------
FEATURE_MODULE_MAP: Dict[str, ModuleTestMapping] = {
    "Auth": ModuleTestMapping(
        direct_files=(
            "AuthSessionTests.swift",
        ),
        linked_files=(
            "AuthenticationEventsTests.swift",
            "UILayoutAndContrastRegressionTests.swift",
        ),
    ),
    "Chat": ModuleTestMapping(
        # 匹配 Tests/ 下全部含 XCTestCase 的 Chat*.swift 文件
        direct_prefixes=("Chat",),
        linked_files=(
            "StudyEntryMigrationTests.swift",
        ),
    ),
    "Dictation": ModuleTestMapping(
        direct_files=(
            "DictationDiffTests.swift",
            "DictationModelTests.swift",
            "DictationPlaybackTests.swift",
            "DictationPresentationTests.swift",
            "DictationServiceTests.swift",
        ),
        linked_files=(
            "PracticeDictationSessionTests.swift",
            "LessonReaderRoutingTests.swift",
            "OfflineLessonReadListenTests.swift",
        ),
    ),
    "Dictionary": ModuleTestMapping(
        direct_files=(
            "DictionaryBrowseTests.swift",
            "DictionaryCollectionTests.swift",
            "DictionaryDetailTests.swift",
            "DictionaryPronunciationTests.swift",
            "DictionarySearchTests.swift",
            "DictionaryServiceTests.swift",
            "DictionaryTagsTests.swift",
        ),
        linked_files=(
            "LessonLookupTests.swift",
            "LessonLookupCardTests.swift",
            "LessonLookupViewportTests.swift",
            "NotebookModelTests.swift",
            "UILayoutAndContrastRegressionTests.swift",
        ),
    ),
    "Examples": ModuleTestMapping(
        direct_files=(
            "ExamplesModelTests.swift",
            "ExamplesServiceTests.swift",
        ),
        linked_files=(
            "LessonSentenceSheetsTests.swift",
        ),
    ),
    "Grammar": ModuleTestMapping(
        direct_files=(
            "GrammarDetailModelTests.swift",
            "GrammarListModelTests.swift",
            "GrammarModelsTests.swift",
            "GrammarPresentationTests.swift",
            "GrammarServiceTests.swift",
        ),
        linked_files=(
            "LessonGrammarPointsTests.swift",
        ),
    ),
    "Home": ModuleTestMapping(
        direct_files=(
            "HomeLessonModelTests.swift",
            "HomeQuickEntryNavigationTests.swift",
            "HomeRoutingTests.swift",
            "TodayModelTests.swift",
        ),
        linked_files=(
            "RootTabNavigationContainerTests.swift",
            "UILayoutAndContrastRegressionTests.swift",
        ),
    ),
    "Hubs": ModuleTestMapping(
        direct_files=(
            "HubRouteTests.swift",
            "PracticeDictationSessionTests.swift",
        ),
        linked_files=(
            "HomeQuickEntryNavigationTests.swift",
            "HomeRoutingTests.swift",
            "RootTabNavigationContainerTests.swift",
        ),
    ),
    "Lessons": ModuleTestMapping(
        # 匹配 Tests/ 下全部含 XCTestCase 的 Lesson*.swift（包含 LessonsTests.swift 与 LessonAudioStreamingTests.swift）
        direct_prefixes=("Lesson",),
        direct_files=(
            "OfflineLessonReadListenTests.swift",
            "TranscriptComparisonTests.swift",
        ),
        linked_files=(
            "PracticeDictationSessionTests.swift",
            "HomeLessonModelTests.swift",
            "UILayoutAndContrastRegressionTests.swift",
        ),
    ),
    "Matching": ModuleTestMapping(
        direct_files=(
            "MatchingGameTests.swift",
            "MatchingModelTests.swift",
            "MatchingPresentationTests.swift",
            "MatchingServiceTests.swift",
        ),
        linked_files=(
            "UILayoutAndContrastRegressionTests.swift",
        ),
    ),
    "Me": ModuleTestMapping(
        direct_files=(
            "MeOverviewModelTests.swift",
            "LearningHistoryPresentationTests.swift",
            "OfflineContentPresentationTests.swift",
        ),
        linked_files=(
            "OfflineFlashcardStudyTests.swift",
            "RootTabNavigationContainerTests.swift",
        ),
    ),
    "Notebook": ModuleTestMapping(
        direct_files=(
            "NotebookModelTests.swift",
            "NotebookPracticeModelTests.swift",
            "NotebookPresentationTests.swift",
            "NotebookServiceTests.swift",
        ),
        linked_files=(
            "DictionaryDetailTests.swift",
        ),
    ),
    "Settings": ModuleTestMapping(
        direct_files=(
            "SettingsModelTests.swift",
            "SettingsServiceTests.swift",
        ),
        linked_files=(
            "AppDisplayPreferencesTests.swift",
        ),
    ),
    "SpeakingTasks": ModuleTestMapping(
        direct_files=(
            "SpeakingTaskDetailModelTests.swift",
            "SpeakingTasksModelTests.swift",
            "SpeakingTasksPresentationTests.swift",
            "SpeakingTasksServiceTests.swift",
        ),
        linked_files=(
            "StudyEntryMigrationTests.swift",
        ),
    ),
    "Statistics": ModuleTestMapping(
        direct_files=(
            "StatisticsModelTests.swift",
            "StatisticsServiceTests.swift",
        ),
        linked_files=(
            "MeOverviewModelTests.swift",
        ),
    ),
    "Study": ModuleTestMapping(
        direct_files=(
            "OfflineFlashcardStudyTests.swift",
            "SpellingModelTests.swift",
            "StudyGestureTests.swift",
            "StudyModelTests.swift",
            "StudyPageLayoutTests.swift",
        ),
        linked_files=(
            "TodayModelTests.swift",
            "UILayoutAndContrastRegressionTests.swift",
        ),
    ),
    "Wordbook": ModuleTestMapping(
        direct_files=(
            "WordbookFavoritesTests.swift",
            "WordbookListModelTests.swift",
            "WordbookPresentationTests.swift",
            "WordbookServiceTests.swift",
            "WordbookWordsModelTests.swift",
        ),
        linked_files=(
            "StudyModelTests.swift",
        ),
    ),
}

# ---------------------------------------------------------------------------
# Level 4：Tests/ 下的模块专属 Support 辅助文件 → 归属 Feature 模块
# 这些文件自身不包含 XCTestCase 类，改动它们会展开为对应模块的完整测试集合。
# ---------------------------------------------------------------------------
TEST_SUPPORT_MAP: Dict[str, str] = {
    "ChatTestSupport.swift": "Chat",
    "ChatSyncTestSupport.swift": "Chat",
    "ChatVoiceTestSupport.swift": "Chat",
    "DictationTestSupport.swift": "Dictation",
    "GrammarTestSupport.swift": "Grammar",
    "MatchingTestSupport.swift": "Matching",
    "NotebookTestSupport.swift": "Notebook",
    "SettingsTestSupport.swift": "Settings",
    "SpeakingTasksTestSupport.swift": "SpeakingTasks",
    "StatisticsTestSupport.swift": "Statistics",
    "StudyTestSupport.swift": "Study",
}

# ---------------------------------------------------------------------------
# 归属于 Core/** 或 App/** 全量覆盖范围的测试文件清单
# 作用：供单元测试的「零孤儿守卫」确认仓库内每一个含 XCTestCase 的文件都有明确归属，
#      改动 Core/App 时会在 Level 1 触发全量，因此这些测试一定会执行。
# ---------------------------------------------------------------------------
CORE_APP_TEST_FILES: frozenset[str] = frozenset({
    "APIClientTests.swift",
    "AppDisplayPreferencesTests.swift",
    "AppHapticsTests.swift",
    "AppNavigationTests.swift",
    "AppStateViewTests.swift",
    "AppUndoToastTests.swift",
    "AudioSessionCoordinatorTests.swift",
    "AuthenticationEventsTests.swift",
    "CrashLogStoreTests.swift",
    "DebugSeedTests.swift",
    "EnglishLearningTests.swift",
    # 内容玻璃属于共享设计系统，而非某个业务页；修改 Core 时随全量测试执行。
    "GlassContentSurfaceTests.swift",
    "GlassTabBarBehaviorTests.swift",
    "KeychainTokenStoreTests.swift",
    "LessonHistoryTests.swift",
    "MainThreadWatchdogTests.swift",
    "MotionTokensTests.swift",
    "OfflineCacheStoreTests.swift",
    "OfflineReviewQueueStoreTests.swift",
    "RootTabLayoutTests.swift",
    "RootTabNavigationContainerTests.swift",
    "SSEClientTests.swift",
    "TTSFallbackTests.swift",
    "TTSPlaybackQueueTests.swift",
    "TTSReadingModelTests.swift",
    "TTSReadingPreferencesTests.swift",
    "TTSSentenceSplitterTests.swift",
    "TTSServiceTests.swift",
    "ThemeTokensContrastTests.swift",
    "UILayoutAndContrastRegressionTests.swift",
})


# 匹配 Swift 类声明，例如：
#   final class FooTests: XCTestCase {
#   @MainActor class BarTests: XCTestCase, SomeProtocol {
# 配合先剥离注释的文本，准确提取类名称与继承列表。
_CLASS_DECL_RE = re.compile(
    r"^\s*(?:@[A-Za-z_][A-Za-z0-9_]*(?:\([^)]*\))?\s+)*"
    r"(?:(?:public|internal|private|fileprivate|open)\s+)?"
    r"(?:final\s+)?class\s+([A-Za-z_][A-Za-z0-9_]*)\s*:\s*([^{]+)",
    re.MULTILINE,
)

# 检查继承列表中是否出现独立的 XCTestCase 标识符（允许带模块前缀 XCTest.XCTestCase）
_XCTESTCASE_SUPER_RE = re.compile(r"\b(?:XCTest\.)?XCTestCase\b")

# 校验 Swift 标识符格式（用于 custom 模式的类名与可选方法名检查）
_SWIFT_IDENT_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")


@dataclass(frozen=True)
class ChangedEntry:
    """表示一条 Git diff 变更记录。

    - status：Git 状态码（如 M、A、D、R100、C100 等；离线列表未给状态时默认 M）
    - path：主路径（修改/新增/删除的文件路径，或重命名后的目标路径）
    - old_path：重命名或复制时的源路径（其余状态为 None）
    """

    status: str
    path: str
    old_path: Optional[str] = None

    def all_paths(self) -> Tuple[str, ...]:
        """返回需要参与判定的全部路径（重命名时同时包含源路径和目标路径）。"""
        if self.old_path:
            return (self.old_path, self.path)
        return (self.path,)


def normalize_repo_path(raw: str) -> str:
    """将路径规范化为仓库相对的 POSIX 风格路径（如 Features/Lessons/LessonModel.swift）。"""
    cleaned = raw.strip().replace("\\", "/")
    while cleaned.startswith("./"):
        cleaned = cleaned[2:]
    return cleaned.lstrip("/")


def strip_swift_comments(source: str) -> str:
    """移除 Swift 源码中的单行注释（//）与可嵌套块注释（/* ... */），保留字符串内容。

    为什么要做这一步？
    因为如果某个测试文件在注释里写了示例 `// class DummyTests: XCTestCase`，
    直接做正则匹配会误提取一个不存在的类名，传给 xcodebuild -only-testing 后会导致构建或筛选异常。
    保留换行符可以让行首锚点 `^` 继续正常工作。
    """
    result: List[str] = []
    i = 0
    n = len(source)
    block_depth = 0
    in_line_comment = False
    in_string = False
    in_multiline_string = False

    while i < n:
        ch = source[i]
        nxt = source[i + 1] if i + 1 < n else ""

        # 处于单行注释中：直到遇到换行才结束
        if in_line_comment:
            if ch == "\n":
                in_line_comment = False
                result.append("\n")
            i += 1
            continue

        # 处于块注释中：Swift 允许嵌套 /* /* ... */ */，因此用计数跟踪层级
        if block_depth > 0:
            if ch == "/" and nxt == "*":
                block_depth += 1
                i += 2
            elif ch == "*" and nxt == "/":
                block_depth -= 1
                i += 2
            else:
                if ch == "\n":
                    result.append("\n")
                i += 1
            continue

        # 处于多行字符串 """ ... """ 中：直接原样跳过，不把里面的 // 或 /* 当成注释
        if in_multiline_string:
            if source[i : i + 3] == '"""':
                in_multiline_string = False
                result.append('"""')
                i += 3
            elif ch == "\\" and i + 1 < n:
                result.append(source[i : i + 2])
                i += 2
            else:
                result.append(ch)
                i += 1
            continue

        # 处于普通字符串 "..." 中：处理转义字符，防止误判引号或注释符号
        if in_string:
            if ch == "\\" and i + 1 < n:
                result.append(source[i : i + 2])
                i += 2
            elif ch == '"':
                in_string = False
                result.append(ch)
                i += 1
            else:
                result.append(ch)
                i += 1
            continue

        # 正常代码态：检查是否进入注释或字符串
        if ch == "/" and nxt == "/":
            in_line_comment = True
            i += 2
        elif ch == "/" and nxt == "*":
            block_depth = 1
            i += 2
        elif source[i : i + 3] == '"""':
            in_multiline_string = True
            result.append('"""')
            i += 3
        elif ch == '"':
            in_string = True
            result.append(ch)
            i += 1
        else:
            result.append(ch)
            i += 1

    return "".join(result)


def extract_xctest_classes(swift_source: str) -> List[str]:
    """从单份 Swift 源码字符串中提取全部 XCTestCase 子类名（按出现顺序去重）。"""
    cleaned = strip_swift_comments(swift_source)
    classes: List[str] = []
    seen: Set[str] = set()
    for match in _CLASS_DECL_RE.finditer(cleaned):
        class_name, inheritance_clause = match.group(1), match.group(2)
        if _XCTESTCASE_SUPER_RE.search(inheritance_clause) and class_name not in seen:
            seen.add(class_name)
            classes.append(class_name)
    return classes


def scan_test_inventory(repo_root: Path) -> Dict[str, List[str]]:
    """扫描仓库 Tests/ 目录下的全部 .swift 文件，返回 {相对文件名: [XCTestCase 类名列表]}。

    说明：
    - 键名是相对于 Tests/ 的 POSIX 路径（如 'LessonsTests.swift'）。
    - 不含 XCTestCase 的辅助文件（如 ChatTestSupport.swift）也会作为键出现，其值为空列表 []。
    """
    tests_dir = repo_root / "Tests"
    if not tests_dir.is_dir():
        raise FileNotFoundError(f"未找到测试目录：{tests_dir}")

    inventory: Dict[str, List[str]] = {}
    for swift_file in sorted(tests_dir.rglob("*.swift")):
        rel_name = swift_file.relative_to(tests_dir).as_posix()
        source = swift_file.read_text(encoding="utf-8")
        inventory[rel_name] = extract_xctest_classes(source)
    return inventory


def resolve_module_test_files(
    module_name: str,
    inventory: Dict[str, List[str]],
) -> Set[str]:
    """根据 FEATURE_MODULE_MAP 展开某个模块对应的全部含测试文件集合（直接 + 跨模块联动）。"""
    mapping = FEATURE_MODULE_MAP[module_name]
    matched: Set[str] = set()

    # 1. 精确列出的直接测试文件
    for filename in mapping.direct_files:
        if filename in inventory and inventory[filename]:
            matched.add(filename)

    # 2. 按前缀自动匹配的直接测试文件（仅收入包含至少一个 XCTestCase 类的文件）
    if mapping.direct_prefixes:
        for filename, classes in inventory.items():
            if not classes:
                continue
            if any(filename.startswith(prefix) for prefix in mapping.direct_prefixes):
                matched.add(filename)

    # 3. 跨模块联动测试文件
    for filename in mapping.linked_files:
        if filename in inventory and inventory[filename]:
            matched.add(filename)

    return matched


def all_known_test_classes(inventory: Dict[str, List[str]]) -> Set[str]:
    """返回仓库内所有扫描到的 XCTestCase 类名集合。"""
    classes: Set[str] = set()
    for file_classes in inventory.values():
        classes.update(file_classes)
    return classes


class UnsupportedInventory(ValueError):
    """源码超出静态清单支持范围；只有这种情况允许在派发前回退。"""


def swift_code(source: str) -> str:
    """统一屏蔽注释和字符串，保留换行和标记间的空白，避免伪造声明。"""
    token = re.compile(r'//|/\*|(#*)("""|")|#+/')
    chunks = []
    end = 0
    while match := token.search(source, end):
        start = match.start()
        chunks.append(source[end:start])
        end = match.end()
        if match[0] == "//":
            end = source.find("\n", end)
            if end < 0:
                end = len(source)
        elif match[0] == "/*":
            depth = 1
            for marker in re.finditer(r'/\*|\*/', source[end:]):
                depth += 1 if marker[0] == "/*" else -1
                if not depth:
                    end += marker.end()
                    break
            if depth:
                raise UnsupportedInventory("Swift 块注释未闭合。")
        elif match[2]:
            # raw 字符串的结束引号和转义都必须带相同数量的 #。
            closing, escape = match[2] + match[1], "\\" + match[1]
            while end < len(source) and not source.startswith(closing, end):
                end += len(escape) + 1 if source.startswith(escape, end) else 1
            if end >= len(source):
                raise UnsupportedInventory("Swift 字符串未闭合。")
            end += len(closing)
        else:
            raise UnsupportedInventory("静态清单暂不支持 Swift raw regex。")
        chunks.append(re.sub(r'[^\n]', ' ', source[start:end]))
    chunks.append(source[end:])
    return "".join(chunks)


_DECL = re.compile(r'\bclass\s+(\w+)\s*:\s*([^{}]+)\{')
_METHOD = re.compile(r'\bfunc\s+(test\w*)\s*(\(\s*\)\s*(?:async\s*)?(?:throws\s*)?\{)?')


def scan_method_inventory(repo_root: Path) -> Dict[str, List[str]]:
    """每份源码只扫描一次；仅记录顶层 XCTestCase 的直接无参实例方法。"""
    methods: Dict[str, List[str]] = {}
    for path in sorted((repo_root / "Tests").rglob("*.swift")):
        code = swift_code(path.read_text(encoding="utf-8"))
        if re.search(r'\bimport\s+Testing\b|@Test\b|\b(?:testInvocations|defaultTestSuite)\b', code):
            raise UnsupportedInventory(f"{path.name} 使用了不支持的测试入口。")
        # 当前 scheme 是 Debug。已知 DEBUG 声明可用；未知条件下的声明不能猜测。
        declarations = list(_DECL.finditer(code))
        braces = list(re.finditer(r'[{}]', code))
        opens = {}
        stack = []
        for brace in braces:
            if brace[0] == '{':
                stack.append(brace.start())
            elif stack:
                opens[stack.pop()] = (brace.start(), len(stack))
            else:
                raise UnsupportedInventory(f"{path.name} 的花括号不匹配。")
        if stack:
            raise UnsupportedInventory(f"{path.name} 的花括号不匹配。")
        direct_positions = set()
        for declaration in declarations:
            name, inheritance = declaration.groups()
            if not _XCTESTCASE_SUPER_RE.search(inheritance):
                continue
            start = declaration.end()
            end, depth = opens[start - 1]
            if depth or name in methods or not _SWIFT_IDENT_RE.fullmatch(name):
                raise UnsupportedInventory(f"{path.name} 的测试类 {name} 嵌套、重名或无法识别。")
            direct_positions.add(declaration.start())
            body = code[start:end]
            # 先略过类方法和其他成员的内部作用域，局部 func test… 不属于 XCTest。
            for brace in reversed(braces):
                if brace[0] == '{' and start <= brace.start() < end and opens[brace.start()][1] == 1:
                    left, right = brace.start() - start + 1, opens[brace.start()][0] - start
                    body = body[:left] + re.sub(r'[^\n]', ' ', body[left:right]) + body[right:]
            found = []
            for method in _METHOD.finditer(body):
                prefix = body[max(body.rfind('\n', 0, method.start()), body.rfind('}', 0, method.start())) + 1:method.start()]
                if not method[2] or re.search(r'\b(?:static|class|private|fileprivate)\b', prefix):
                    raise UnsupportedInventory(f"{name}/{method[1]} 不是可确认的无参实例测试。")
                direct_positions.add(start + method.start())
                found.append(method[1])
            if not found or len(found) != len(set(found)):
                raise UnsupportedInventory(f"{name} 的测试方法为空或重名。")
            methods[name] = sorted(found)
        # 检查条件编译中的声明，允许方法体内部使用任何条件，但不猜未知分支里的用例。
        position = 0
        conditions = []
        for line in code.splitlines(keepends=True):
            directive = re.match(r'\s*#(if|elseif|else|endif)\b(.*)', line)
            if directive:
                kind, condition = directive.groups()
                if kind == "if":
                    conditions.append(condition.strip() == "DEBUG")
                elif kind == "endif":
                    conditions.pop()
                else:
                    conditions[-1] = False
            elif conditions and not all(conditions) and any(position <= item < position + len(line) for item in direct_positions):
                raise UnsupportedInventory(f"{path.name} 有无法判定的条件测试声明。")
            position += len(line)
        # 测试扩展或间接继承不能按这里的直接声明证明归属；真实枚举再独立证明覆盖。
        if re.search(r'\bextension\s+\w+Tests\b[^{}]*\{\s*(?:@\w+\s+)*func\s+test', code):
            raise UnsupportedInventory(f"{path.name} 使用了测试扩展。")
    if not methods:
        raise UnsupportedInventory("未扫描到 XCTest 方法。")
    return methods
def split_test_classes(classes: Set[str], method_counts: Dict[str, int], shard_count: int) -> List[List[str]]:
    """按方法估重稳定地将整类分片，确保各片互斥且完整覆盖输入范围。"""
    if shard_count not in (1, 2):
        raise ValueError("--shards 只能是 1 或 2。")
    if not classes or any(method_counts.get(name, 0) <= 0 for name in classes):
        raise ValueError("测试类清单为空或存在没有测试方法的类，拒绝生成可能空跑的计划。")
    if shard_count == 1:
        return [sorted(classes)]
    if len(classes) < 2:
        return [sorted(classes)]
    shards: List[List[str]] = [[] for _ in range(shard_count)]
    loads = [0] * shard_count
    for name in sorted(classes, key=lambda key: (-method_counts[key], key)):
        index = min(range(shard_count), key=lambda item: (loads[item], item))
        shards[index].append(name)
        loads[index] += method_counts[name]
    return [sorted(names) for names in shards]


def prepare_shards(plan: dict, repo_root: Path, requested_shards: int, sha: str) -> None:
    """从本次源码生成方法级清单，并对当前执行范围确定性分片。"""
    scope = plan["scope"]
    plan.update(sha=sha, requested_shards=requested_shards, shard_count=1, matrix=[1],
                shards=[], expected_ids=[], all_expected_ids=[], expected_shards=[], method_counts={})
    if scope == "smoke":
        plan.update(shard_count=0, matrix=[])
        return
    if scope == "full" and requested_shards == 1:
        # 单机全量不加过滤，也不依赖静态清单；可作为工具链对照和回滚。
        return
    try:
        methods = scan_method_inventory(repo_root)
        selected = set(methods) if scope == "full" else set(plan["selected_test_classes"])
        if not selected or not selected <= methods.keys() or set(methods) != all_known_test_classes(scan_test_inventory(repo_root)):
            raise UnsupportedInventory("类清单与现有选测 inventory 不一致。")
    except UnsupportedInventory as exc:
        if scope == "custom":
            raise
        plan.update(scope="full", selected_test_classes=[], selected_test_files=[], only_testing_args=[],
                    test_class_count=plan["total_test_class_count"], fallback_reason=str(exc))
        plan["reason"] += f" 静态清单不可用，回退单机无过滤全量：{exc}"
        return
    shards = split_test_classes(selected, {name: len(methods[name]) for name in selected},
                                1 if scope == "custom" else requested_shards)
    ids_by_class = {name: [f"{name}/{method}" for method in items] for name, items in methods.items()}
    expected_shards = [sorted(identifier for name in names for identifier in ids_by_class[name]) for names in shards]
    if scope == "custom":
        # 按原过滤粒度展开。指定单方法并不授权执行整个类。
        expected = set()
        for argument in plan["only_testing_args"]:
            identifier = argument.removeprefix(f"-only-testing:{TEST_TARGET_NAME}/")
            name, slash, _ = identifier.partition("/")
            if slash and identifier not in ids_by_class[name]:
                raise ValueError(f"未知 XCTest 方法：{identifier}")
            expected.update([identifier] if slash else ids_by_class[name])
        expected_shards = [sorted(expected)]
    if len(shards) == 1 and scope == "full":
        # 全库只有一个类时也不需要为单机加过滤。
        return
    if len(shards) == 2:
        plan["parallel_workers"] = "1"
    plan.update(
        shards=shards, shard_count=len(shards), matrix=list(range(1, len(shards) + 1)),
        expected_ids=sorted(sum(expected_shards, [])), all_expected_ids=sorted(sum(ids_by_class.values(), [])),
        expected_shards=expected_shards, method_counts={name: len(methods[name]) for name in sorted(selected)},
    )
    plan["reason"] += f" 静态估重（方法数，非耗时）：{[len(ids) for ids in expected_shards]}。"


def parse_git_name_status_z(raw_output: str) -> List[ChangedEntry]:
    """解析 `git diff --name-status -M -z` 的 NUL 分隔输出。

    使用 `-z` 选项可以彻底避免文件名包含空格或非 ASCII 字符时被 git 转义的问题。
    格式示例：
    - 修改/新增/删除：`M\0Features/Lessons/LessonModel.swift\0`
    - 重命名/复制：`R100\0old/path.swift\0new/path.swift\0`
    """
    tokens = [token for token in raw_output.split("\0") if token != ""]
    entries: List[ChangedEntry] = []
    idx = 0
    while idx < len(tokens):
        status = tokens[idx]
        idx += 1
        if status.startswith(("R", "C")):
            if idx + 1 >= len(tokens):
                raise ValueError(f"git diff 重命名/复制记录不完整：{status}")
            old_path = normalize_repo_path(tokens[idx])
            new_path = normalize_repo_path(tokens[idx + 1])
            idx += 2
            entries.append(ChangedEntry(status=status, path=new_path, old_path=old_path))
        else:
            if idx >= len(tokens):
                raise ValueError(f"git diff 记录缺少文件路径：{status}")
            path = normalize_repo_path(tokens[idx])
            idx += 1
            entries.append(ChangedEntry(status=status, path=path))
    return entries


def load_changed_entries_from_git(
    repo_root: Path,
    base_ref: str,
    head_ref: str,
) -> Tuple[Optional[List[ChangedEntry]], Optional[str]]:
    """调用 git diff 获取三点差异（base_ref...head_ref）变更列表。

    返回值：(entries, error_message)
    - 成功时返回 (ChangedEntry 列表, None)
    - 失败时返回 (None, 错误说明)，供调用方安全回退到 full。
    """
    cmd = ["git", "diff", "--name-status", "-M", "-z", f"{base_ref}...{head_ref}"]
    try:
        completed = subprocess.run(
            cmd,
            cwd=str(repo_root),
            capture_output=True,
            text=True,
            check=False,
        )
    except OSError as exc:
        return None, f"无法执行 git diff：{exc}"

    if completed.returncode != 0:
        stderr = (completed.stderr or "").strip() or f"exit code {completed.returncode}"
        return None, f"git diff {base_ref}...{head_ref} 失败：{stderr}"

    try:
        entries = parse_git_name_status_z(completed.stdout)
    except ValueError as exc:
        return None, str(exc)

    return entries, None


def load_changed_entries_from_file(path: Path) -> List[ChangedEntry]:
    """从离线文件加载变更列表，供本地干跑或单元测试使用。

    支持三种行格式（自动忽略空行和 # 注释行）：
    1. 纯路径：`Features/Lessons/LessonModel.swift`（默认视作 M）
    2. 状态 + 路径（Tab 分隔）：`D\tTests/OldTests.swift`
    3. 重命名（Tab 分隔）：`R100\tFeatures/Lessons/A.swift\tFeatures/Dictation/A.swift`
    """
    entries: List[ChangedEntry] = []
    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue
        if "\t" in line:
            parts = line.split("\t")
            status = parts[0].strip()
            if status.startswith(("R", "C")) and len(parts) >= 3:
                entries.append(
                    ChangedEntry(
                        status=status,
                        old_path=normalize_repo_path(parts[1]),
                        path=normalize_repo_path(parts[2]),
                    )
                )
            elif len(parts) >= 2:
                entries.append(
                    ChangedEntry(
                        status=status,
                        path=normalize_repo_path(parts[1]),
                    )
                )
            else:
                entries.append(ChangedEntry(status="M", path=normalize_repo_path(line)))
        else:
            entries.append(ChangedEntry(status="M", path=normalize_repo_path(line)))
    return entries


def _is_asset_catalog_path(path: str) -> bool:
    """判断路径是否位于任意 Xcode Asset Catalog（*.xcassets）目录内。

    为什么单独做这个检查？
    因为 iOS 的 AppIcon、配色表和业务图片都存放在 Assets.xcassets 中（通常是 .png/.jpg/.json），
    它们会直接参与 App 编译和打包，属于代码资源而非文档图片，任何情况下都不能跳过 XCTest。
    """
    return any(segment.lower().endswith(".xcassets") for segment in path.split("/"))


def _is_force_full_path(path: str) -> bool:
    """判断路径是否直接命中 Level 1 强制全量规则。"""
    # 任意位置的 .xcassets 资源目录均视为代码资源，优先级高于文档规则，强制触发全量测试
    if _is_asset_catalog_path(path):
        return True
    if path in FORCE_FULL_FILES:
        return True
    return any(path.startswith(prefix) for prefix in FORCE_FULL_PREFIXES)


def _is_doc_only_path(path: str) -> bool:
    """判断路径是否属于不参与 App 编译的纯文档或文档图片资产。

    判定口径（遵循 Fail-Safe 原则，只放行确定不会进入 Xcode 编译的文档位置）：
    1. 若路径含 .xcassets，直接返回 False（双保险，确保代码图片永不误判为文档）。
    2. 位于 docs/**、Docs/**、Documentation/**（不区分大小写）下的所有文档与文档图片
       （例如 docs/design/*.md、docs/design/assets/*.png/.jpg/.jpeg/.webp/.svg 等）。
    3. 位于仓库根目录（路径不含斜杠）或 .github/ 目录下的 Markdown 文档（*.md / *.markdown）。
    4. 其他位置（如 Resources/、App/、Core/、Features/、Tests/ 或未知目录）里的图片或文档
       一律不在此放行，交由后续模块映射或未知路径全量回退处理。
    """
    if _is_asset_catalog_path(path):
        return False

    lower = path.lower()
    # 规则 1：纯文档目录树（覆盖 docs/design/*.md、docs/design/assets/*.png/.jpg 等全部文档资产）
    if lower.startswith(DOC_DIR_PREFIXES):
        return True

    # 规则 2：仓库根目录或 .github/ 下的纯 Markdown 说明文档（如 CHANGELOG.md、PR 模板等）
    is_root_file = "/" not in lower
    is_github_meta_file = lower.startswith(".github/")
    if (is_root_file or is_github_meta_file) and lower.endswith(ROOT_MARKDOWN_EXTENSIONS):
        return True

    return False


def _is_ignored_path(path: str) -> bool:
    """判断路径是否命中 Level 2 忽略规则（纯文档资产或非 XCTest 工具/工作流）。"""
    if path in IGNORED_FILES:
        return True
    return _is_doc_only_path(path)


def parse_custom_only_testing(
    raw_value: str,
    known_classes: Set[str],
) -> Tuple[List[str], List[str]]:
    """解析并校验 custom 模式的 --only-testing 输入。

    支持逗号或空白分隔的条目，允许以下写法：
    - `LessonAudioPlayerTests`
    - `EnglishLearningTests/LessonAudioPlayerTests`
    - `LessonAudioPlayerTests/testFoo`
    - `EnglishLearningTests/LessonAudioPlayerTests/testFoo`

    返回：(去重后的类名列表, 传给 xcodebuild 的 -only-testing 参数列表)。
    若输入为空、格式非法或类名不存在于仓库中，直接抛出 ValueError 防止 CI 浪费时间。
    """
    tokens = [item.strip() for item in re.split(r"[\s,]+", raw_value.strip()) if item.strip()]
    if not tokens:
        raise ValueError("scope=custom 时必须提供非空的 only_testing 测试类名列表。")

    selected_classes: List[str] = []
    seen_classes: Set[str] = set()
    args: List[str] = []
    seen_args: Set[str] = set()

    for token in tokens:
        # 兼容用户误贴了 `-only-testing:` 前缀的情况，便于操作但不放宽类名校验
        spec = token[len("-only-testing:") :] if token.startswith("-only-testing:") else token
        parts = spec.split("/")
        if parts[0] == TEST_TARGET_NAME:
            parts = parts[1:]

        if len(parts) == 1:
            class_name = parts[0]
            method_name = None
        elif len(parts) == 2:
            class_name, method_name = parts[0], parts[1]
        else:
            raise ValueError(f"非法的 only_testing 条目格式：{token!r}")

        if not _SWIFT_IDENT_RE.match(class_name):
            raise ValueError(f"非法的测试类名：{class_name!r}")
        if class_name not in known_classes:
            raise ValueError(
                f"仓库 Tests/ 中未找到测试类 {class_name!r}，请检查拼写（注意部分测试类名与文件名不同）。"
            )
        if method_name is not None and not _SWIFT_IDENT_RE.match(method_name):
            raise ValueError(f"非法的测试方法名：{method_name!r}")

        if class_name not in seen_classes:
            seen_classes.add(class_name)
            selected_classes.append(class_name)

        target_spec = (
            f"{TEST_TARGET_NAME}/{class_name}/{method_name}"
            if method_name is not None
            else f"{TEST_TARGET_NAME}/{class_name}"
        )
        arg = f"-only-testing:{target_spec}"
        if arg not in seen_args:
            seen_args.add(arg)
            args.append(arg)

    return selected_classes, args


def build_test_plan(
    repo_root: Path,
    *,
    mode: str = "auto",
    changed_entries: Optional[Sequence[ChangedEntry]] = None,
    diff_error: Optional[str] = None,
    only_testing_raw: str = "",
    base_ref: str = "",
    head_ref: str = "",
    parallel_workers: str = "1",
) -> Dict[str, object]:
    """核心判定函数：根据模式与变更记录生成完整的 XCTest 执行计划字典。

    返回值可直接序列化为 build/xctest-plan.json，并供下游写出参数文件与 Step Summary。
    """
    inventory = scan_test_inventory(repo_root)
    known_classes = all_known_test_classes(inventory)
    total_class_count = len(known_classes)

    # 汇总扁平化的变更路径列表（便于在日志和 JSON 中查阅）
    flat_changed_files: List[str] = []
    if changed_entries is not None:
        for entry in changed_entries:
            if entry.old_path:
                flat_changed_files.append(f"{entry.old_path} -> {entry.path}")
            else:
                flat_changed_files.append(entry.path)

    def make_plan(
        *,
        scope: str,
        reason: str,
        selected_classes: Sequence[str],
        only_testing_args: Sequence[str],
        skip_xctest: bool = False,
        force_full_triggers: Sequence[str] = (),
        ignored_files: Sequence[str] = (),
        matched_modules: Sequence[str] = (),
        selected_test_files: Sequence[str] = (),
    ) -> Dict[str, object]:
        # full 模式下不传 -only-testing，因此将 test_class_count 记为全仓总类数方便直观展示；
        # smoke 跳过模式下 selected_classes 为空，test_class_count 如实记为 0。
        effective_class_count = total_class_count if scope == "full" else len(selected_classes)
        return {
            "mode": mode,
            "scope": scope,
            "skip_xctest": bool(skip_xctest),
            "reason": reason,
            "base_ref": base_ref,
            "head_ref": head_ref,
            "parallel_workers": str(parallel_workers),
            "changed_files": flat_changed_files,
            "force_full_triggers": sorted(set(force_full_triggers)),
            "ignored_files": sorted(set(ignored_files)),
            "matched_modules": sorted(set(matched_modules)),
            "selected_test_files": sorted(set(selected_test_files)),
            "selected_test_classes": list(selected_classes),
            "only_testing_args": list(only_testing_args),
            "test_class_count": effective_class_count,
            "total_test_class_count": total_class_count,
        }

    # --- 手动模式 1：强制全量 ---
    if mode == "full":
        return make_plan(
            scope="full",
            reason="手动触发指定 scope=full，执行全部 XCTest。",
            selected_classes=[],
            only_testing_args=[],
        )

    # --- 手动模式 2：自定义测试类 ---
    if mode == "custom":
        selected_classes, only_testing_args = parse_custom_only_testing(
            only_testing_raw,
            known_classes,
        )
        return make_plan(
            scope="custom",
            reason=f"手动触发指定 scope=custom，精确运行 {len(selected_classes)} 个测试类。",
            selected_classes=selected_classes,
            only_testing_args=only_testing_args,
        )

    if mode != "auto":
        raise ValueError(f"不支持的运行模式：{mode!r}（仅支持 auto / full / custom）")

    # --- 自动增量模式：异常保护（Level 1） ---
    if diff_error:
        return make_plan(
            scope="full",
            reason=f"变更探测异常，安全回退全量：{diff_error}",
            selected_classes=[],
            only_testing_args=[],
        )

    if not changed_entries:
        return make_plan(
            scope="full",
            reason="未检测到任何变更文件（可能缺少基准提交或 diff 为空），安全回退全量。",
            selected_classes=[],
            only_testing_args=[],
        )

    # --- 逐条分类聚合 ---
    force_full_triggers: List[str] = []
    ignored_files: List[str] = []
    matched_modules: Set[str] = set()
    selected_test_files: Set[str] = set()
    deleted_test_files: List[str] = []

    for entry in changed_entries:
        is_deleted_entry = entry.status.startswith("D")
        for path in entry.all_paths():
            # 判断当前这条路径本身是否已从工作区消失（纯删除，或重命名的旧路径）
            path_removed = is_deleted_entry or (entry.old_path is not None and path == entry.old_path)

            # Level 1：强制全量路径
            if _is_force_full_path(path):
                force_full_triggers.append(path)
                continue

            # Level 2：忽略列表
            if _is_ignored_path(path):
                ignored_files.append(path)
                continue

            # Level 3：Features/<Module>/** 业务模块
            if path.startswith("Features/"):
                parts = path.split("/")
                if len(parts) >= 3 and parts[1] in FEATURE_MODULE_MAP:
                    module_name = parts[1]
                    matched_modules.add(module_name)
                    selected_test_files.update(resolve_module_test_files(module_name, inventory))
                else:
                    # 未来新增但尚未登记到 FEATURE_MODULE_MAP 的 Feature 模块 → 安全回退全量
                    force_full_triggers.append(path)
                continue

            # Level 4：Tests/** 测试源码与 Support 文件
            if path.startswith("Tests/"):
                rel_test = path[len("Tests/") :]
                # 4a. 模块专属 *TestSupport.swift → 展开对应模块完整测试集合
                if rel_test in TEST_SUPPORT_MAP:
                    module_name = TEST_SUPPORT_MAP[rel_test]
                    matched_modules.add(module_name)
                    selected_test_files.update(resolve_module_test_files(module_name, inventory))
                    continue

                # 4b. 当前磁盘存在该测试文件
                if rel_test in inventory:
                    if inventory[rel_test]:
                        # 包含至少一个 XCTestCase 类：直接选中该文件
                        selected_test_files.add(rel_test)
                    else:
                        # 存在但不含 XCTestCase 且未在 TEST_SUPPORT_MAP 登记的未知辅助文件 → 回退全量
                        force_full_triggers.append(path)
                    continue

                # 4c. 磁盘已不存在该 Tests/*.swift（删除测试文件，或重命名的旧测试路径）
                if path_removed and rel_test.endswith(".swift"):
                    deleted_test_files.append(path)
                    continue

                # 其他未知 Tests/ 下非 Swift 资源或异常路径 → 安全回退全量
                force_full_triggers.append(path)
                continue

            # 未命中任何已知规则的新增/未知路径 → Level 1 Fail-Safe 强制全量
            force_full_triggers.append(path)

    # 只要存在任何 Level 1 触发文件，立即回退全量
    if force_full_triggers:
        unique_triggers = sorted(set(force_full_triggers))
        preview = ", ".join(unique_triggers[:5])
        extra = f" 等共 {len(unique_triggers)} 个文件" if len(unique_triggers) > 5 else ""
        return make_plan(
            scope="full",
            reason=f"命中强制全量或未映射路径（{preview}{extra}），自动回退全量 XCTest。",
            selected_classes=[],
            only_testing_args=[],
            force_full_triggers=unique_triggers,
            ignored_files=ignored_files,
            matched_modules=sorted(matched_modules),
            selected_test_files=sorted(selected_test_files),
        )

    # 展开所有选中的测试文件到真实 XCTestCase 类名
    selected_classes_set: Set[str] = set()
    for test_file in selected_test_files:
        selected_classes_set.update(inventory.get(test_file, ()))
    selected_classes = sorted(selected_classes_set)

    # 若删除了测试文件且没有任何其他映射测试类，回退全量防止误删核心用例后漏检
    if deleted_test_files and not selected_classes:
        unique_deleted = sorted(set(deleted_test_files))
        preview = ", ".join(unique_deleted[:5])
        return make_plan(
            scope="full",
            reason=f"仅删除了测试文件（{preview}）且无其他映射测试，安全回退全量 XCTest。",
            selected_classes=[],
            only_testing_args=[],
            force_full_triggers=unique_deleted,
            ignored_files=ignored_files,
        )

    # 全部变更均命中忽略列表（纯文档资产或非 XCTest 工具）→ 进入 scope=smoke 并跳过 XCTest
    # 说明：相比之前在 macOS 上仍需执行 xcodegen + 模拟器 + 编译全量工程来跑 1 个测试类，
    # 跳过 XCTest 可让纯文档 PR 在前置静态校验通过后立即完成，省掉 20+ 分钟 macOS runner 耗时。
    if all(_is_ignored_path(path) for entry in changed_entries for path in entry.all_paths()):
        unique_ignored_count = len(set(ignored_files))
        return make_plan(
            scope="smoke",
            skip_xctest=True,
            reason=(
                f"全部 {unique_ignored_count} 个变更文件均属于纯文档资产或非 XCTest 工具，"
                "判定为 scope=smoke，跳过 macOS XCTest 构建与执行。"
            ),
            selected_classes=[],
            only_testing_args=[],
            ignored_files=ignored_files,
            selected_test_files=[],
        )

    # 兜底：理论上不会出现既无触发又无选中又无忽略的情况，保险起见回退全量
    if not selected_classes:
        return make_plan(
            scope="full",
            reason="未能解析出任何可执行的 XCTestCase 类，安全回退全量 XCTest。",
            selected_classes=[],
            only_testing_args=[],
            ignored_files=ignored_files,
        )

    # Level 4 阈值保护：选中测试类数 >= 65% 全仓类数时，自动升级为全量
    if total_class_count > 0 and (len(selected_classes) / total_class_count) >= FULL_UPGRADE_RATIO:
        ratio_pct = round((len(selected_classes) / total_class_count) * 100, 1)
        return make_plan(
            scope="full",
            reason=(
                f"增量命中 {len(selected_classes)}/{total_class_count} 个测试类（{ratio_pct}% ≥ "
                f"{int(FULL_UPGRADE_RATIO * 100)}% 阈值），自动升级为全量 XCTest。"
            ),
            selected_classes=[],
            only_testing_args=[],
            ignored_files=ignored_files,
            matched_modules=sorted(matched_modules),
            selected_test_files=sorted(selected_test_files),
        )

    only_testing_args = [f"-only-testing:{TEST_TARGET_NAME}/{cls}" for cls in selected_classes]
    module_desc = (
        f"模块 {', '.join(sorted(matched_modules))}"
        if matched_modules
        else "直接变更的测试文件"
    )
    return make_plan(
        scope="incremental",
        reason=(
            f"增量命中{module_desc}，共选择 {len(selected_classes)}/{total_class_count} 个 XCTestCase 类。"
        ),
        selected_classes=selected_classes,
        only_testing_args=only_testing_args,
        ignored_files=ignored_files,
        matched_modules=sorted(matched_modules),
        selected_test_files=sorted(selected_test_files),
    )


def render_markdown_summary(plan: Dict[str, object]) -> str:
    """生成写入 $GITHUB_STEP_SUMMARY 的 Markdown 摘要。"""
    scope = str(plan["scope"])
    mode = str(plan["mode"])
    skip_xctest = bool(plan.get("skip_xctest", False))
    reason = str(plan["reason"])
    parallel_workers = str(plan.get("parallel_workers", "1"))
    changed_files: List[str] = list(plan.get("changed_files", []))  # type: ignore[arg-type]
    force_full_triggers: List[str] = list(plan.get("force_full_triggers", []))  # type: ignore[arg-type]
    ignored_files: List[str] = list(plan.get("ignored_files", []))  # type: ignore[arg-type]
    matched_modules: List[str] = list(plan.get("matched_modules", []))  # type: ignore[arg-type]
    selected_classes: List[str] = list(plan.get("selected_test_classes", []))  # type: ignore[arg-type]
    test_class_count = int(plan.get("test_class_count", 0))  # type: ignore[arg-type]
    total_class_count = int(plan.get("total_test_class_count", 0))  # type: ignore[arg-type]

    skip_label = "是（仅执行前置静态校验，跳过 macOS 工程生成与 XCTest）" if skip_xctest else "否"
    lines = [
        "### XCTest 范围判定",
        "",
        f"- **生效范围 (`scope`)**：`{scope}`（触发模式：`{mode}`，并发模拟器：`{parallel_workers}`）",
        f"- **跳过 XCTest (`skip_xctest`)**：{skip_label}",
        f"- **判定原因**：{reason}",
        f"- **变更文件数**：{len(changed_files)}",
        f"- **计划测试类数**：{test_class_count} / {total_class_count}",
    ]

    if matched_modules:
        modules_text = ", ".join(f"`{m}`" for m in matched_modules)
        lines.append(f"- **命中 Feature 模块**：{modules_text}")

    if skip_xctest and ignored_files:
        lines.append("")
        lines.append("**判定为纯文档/非 XCTest 忽略的文件**：")
        for item in ignored_files[:20]:
            lines.append(f"- `{item}`")
        if len(ignored_files) > 20:
            lines.append(f"- … 其余 {len(ignored_files) - 20} 个文件")

    if force_full_triggers:
        lines.append("")
        lines.append("**触发全量回退的文件**：")
        for item in force_full_triggers[:20]:
            lines.append(f"- `{item}`")
        if len(force_full_triggers) > 20:
            lines.append(f"- … 其余 {len(force_full_triggers) - 20} 个文件")

    if selected_classes:
        lines.append("")
        if len(selected_classes) <= 15:
            lines.append("**本次选中的 XCTestCase 类**：")
            for cls in selected_classes:
                lines.append(f"- `{cls}`")
        else:
            lines.append(f"<details><summary>展开本次选中的 {len(selected_classes)} 个 XCTestCase 类</summary>")
            lines.append("")
            for cls in selected_classes:
                lines.append(f"- `{cls}`")
            lines.append("")
            lines.append("</details>")

    lines.append("")
    return "\n".join(lines)


def write_github_outputs(
    github_output_path: Path,
    plan: Dict[str, object],
    args_file: Path,
    plan_file: Path,
) -> None:
    """将关键判定结果以 key=value 形式追加到 GitHub Actions 的 $GITHUB_OUTPUT 文件。"""
    # 替换换行符确保单行 key=value 格式安全，不会破坏 GITHUB_OUTPUT 解析
    single_line_reason = " ".join(str(plan["reason"]).splitlines()).strip()
    pairs = {
        "scope": str(plan["scope"]),
        # 显式输出片数；smoke 为 0，执行 job 由 if 跳过后再展开矩阵。
        "matrix": json.dumps(plan["matrix"], separators=(",", ":")),
        "shard_count": str(plan["shard_count"]),
        "workers": str(plan["parallel_workers"]),
        # 布尔值统一输出小写 true/false，方便 GitHub Actions 表达式直接比较
        "skip_xctest": "true" if plan.get("skip_xctest") else "false",
        "test_class_count": str(plan["test_class_count"]),
        "total_test_class_count": str(plan["total_test_class_count"]),
        "reason": single_line_reason,
        "args_file": str(args_file),
        "plan_file": str(plan_file),
    }
    github_output_path.parent.mkdir(parents=True, exist_ok=True)
    with github_output_path.open("a", encoding="utf-8") as handle:
        for key, value in pairs.items():
            handle.write(f"{key}={value}\n")


def parse_args(argv: Optional[Sequence[str]] = None) -> argparse.Namespace:
    """定义并解析命令行参数。"""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--repo-root",
        type=Path,
        default=Path("."),
        help="仓库根目录路径（默认当前目录）",
    )
    parser.add_argument(
        "--mode",
        choices=("auto", "full", "custom"),
        default="auto",
        help="判定模式：auto（按 diff 增量）/ full（强制全量）/ custom（自定义测试类）",
    )
    parser.add_argument(
        "--base-ref",
        default="",
        help="Git 基准引用或 SHA（用于 git diff <base>...<head>）",
    )
    parser.add_argument(
        "--head-ref",
        default="HEAD",
        help="Git 目标引用或 SHA（默认 HEAD）",
    )
    parser.add_argument(
        "--changed-files-file",
        type=Path,
        default=None,
        help="离线变更文件列表路径（传入后不再调用 git diff，便于本地测试）",
    )
    parser.add_argument(
        "--only-testing",
        default="",
        help="仅 --mode custom 时生效：逗号分隔的 XCTestCase 类名列表",
    )
    parser.add_argument(
        "--shards", type=int, choices=(1, 2), default=1,
        help="请求 1 或 2 个静态 XCTest 分片；按本次源码的方法清单生成",
    )
    parser.add_argument(
        "--parallel-workers",
        default="1",
        help="并发模拟器数量（用于摘要展示，默认 1）",
    )
    parser.add_argument(
        "--plan-file",
        type=Path,
        default=Path("build/xctest-plan.json"),
        help="输出完整 JSON 计划的文件路径",
    )
    parser.add_argument(
        "--args-file",
        type=Path,
        default=Path("build/only-testing-args.txt"),
        help="输出 -only-testing 参数列表的文件路径（每行一个；full 模式为空文件）",
    )
    parser.add_argument(
        "--github-output",
        type=Path,
        default=None,
        help="GitHub Actions GITHUB_OUTPUT 文件路径（留空则检查环境变量 GITHUB_OUTPUT）",
    )
    parser.add_argument(
        "--summary-file",
        type=Path,
        default=None,
        help="Markdown 摘要追加写入路径（例如 GITHUB_STEP_SUMMARY）",
    )
    return parser.parse_args(argv)


def main(argv: Optional[Sequence[str]] = None) -> int:
    """命令行主入口。"""
    args = parse_args(argv)
    repo_root = args.repo_root.resolve()

    changed_entries: Optional[List[ChangedEntry]] = None
    diff_error: Optional[str] = None

    # 仅在 auto 模式下需要计算变更文件列表；full 与 custom 模式直接按手动参数运行
    if args.mode == "auto":
        if args.changed_files_file is not None:
            try:
                changed_entries = load_changed_entries_from_file(args.changed_files_file)
            except OSError as exc:
                diff_error = f"读取变更文件列表失败：{exc}"
        else:
            if not args.base_ref:
                diff_error = "未提供 --base-ref 或 --changed-files-file"
            else:
                changed_entries, diff_error = load_changed_entries_from_git(
                    repo_root,
                    args.base_ref,
                    args.head_ref,
                )

    try:
        plan = build_test_plan(
            repo_root,
            mode=args.mode,
            changed_entries=changed_entries,
            diff_error=diff_error,
            only_testing_raw=args.only_testing,
            base_ref=args.base_ref,
            head_ref=args.head_ref,
            parallel_workers=args.parallel_workers,
        )
        # diff 的目标引用和实际检出必须相同，避免给其他 SHA 的源码贴错标签。
        sha = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=repo_root, text=True).strip()
        if args.head_ref not in ("HEAD", sha):
            raise ValueError("--head-ref 与当前检出 SHA 不一致。")
        prepare_shards(plan, repo_root, args.shards, sha)
    except ValueError as exc:
        print(f"错误：{exc}", file=sys.stderr)
        return 1

    # 1. 写出 JSON 计划文件
    args.plan_file.parent.mkdir(parents=True, exist_ok=True)
    args.plan_file.write_text(
        json.dumps(plan, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )

    # 2. 写出 -only-testing 参数文件（每行一条；full 模式写出空文件）
    args.args_file.parent.mkdir(parents=True, exist_ok=True)
    only_testing_args: List[str] = list(plan["only_testing_args"])  # type: ignore[arg-type]
    args_text = "\n".join(only_testing_args) + ("\n" if only_testing_args else "")
    args.args_file.write_text(args_text, encoding="utf-8")
    # 每片独立写入文件，避免在 shell 中拼接参数或误读原本为空的 full 参数文件。
    for index, names in enumerate(plan["shards"] if plan["shard_count"] == 2 else [], start=1):
        path = args.args_file.with_name(f"only-testing-args-{index}.txt")
        path.write_text("".join(f"-only-testing:{TEST_TARGET_NAME}/{name}\n" for name in names), encoding="utf-8")

    # 3. 写出 GITHUB_OUTPUT（如显式传入或处于 GitHub Actions 环境中）
    github_output_path = args.github_output
    if github_output_path is None and os.environ.get("GITHUB_OUTPUT"):
        github_output_path = Path(os.environ["GITHUB_OUTPUT"])
    if github_output_path is not None:
        write_github_outputs(github_output_path, plan, args.args_file, args.plan_file)

    # 4. 生成并输出 Markdown 摘要
    summary_markdown = render_markdown_summary(plan)
    print(summary_markdown)
    if args.summary_file is not None:
        args.summary_file.parent.mkdir(parents=True, exist_ok=True)
        with args.summary_file.open("a", encoding="utf-8") as handle:
            handle.write(summary_markdown + "\n")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
