"""增量 XCTest 选择脚本（Scripts/select_xctest_targets.py）的单元测试与仓库守卫。

可在 Linux 与 macOS 上离线运行：
    python3 -I -m unittest discover -s Scripts -p 'test_select_xctest_targets.py' -v
"""

from __future__ import annotations

import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import select_xctest_targets as selector
import xctest_results as results


# 仓库根目录：Scripts/test_select_xctest_targets.py 的上一级目录
ROOT = Path(__file__).resolve().parents[1]


class RepositoryConsistencyGuardTests(unittest.TestCase):
    """仓库一致性守卫：防止未来新增 Feature 模块或测试文件后漏配映射表。"""

    @classmethod
    def setUpClass(cls) -> None:
        # 只扫描一次真实 Tests/ 目录，供本测试类所有守卫用例复用
        cls.inventory = selector.scan_test_inventory(ROOT)

    def test_every_feature_directory_is_registered(self) -> None:
        """真实 Features/ 下的每个子目录都必须登记在 FEATURE_MODULE_MAP 中，反之亦然。"""
        features_dir = ROOT / "Features"
        actual_modules = {p.name for p in features_dir.iterdir() if p.is_dir()}
        mapped_modules = set(selector.FEATURE_MODULE_MAP.keys())
        self.assertEqual(
            actual_modules,
            mapped_modules,
            msg=(
                f"Features/ 目录与 FEATURE_MODULE_MAP 不一致："
                f"未登记={sorted(actual_modules - mapped_modules)}，"
                f"多余={sorted(mapped_modules - actual_modules)}"
            ),
        )

    def test_all_referenced_test_files_exist_and_have_xctest_cases(self) -> None:
        """映射表与 CORE_APP_TEST_FILES 引用的所有精确测试文件都必须真实存在且含 XCTestCase。"""
        for module_name, mapping in selector.FEATURE_MODULE_MAP.items():
            for filename in (*mapping.direct_files, *mapping.linked_files):
                self.assertIn(
                    filename,
                    self.inventory,
                    msg=f"模块 {module_name} 引用了不存在的测试文件：Tests/{filename}",
                )
                self.assertTrue(
                    self.inventory[filename],
                    msg=f"模块 {module_name} 引用的 Tests/{filename} 不包含任何 XCTestCase 类",
                )
            for prefix in mapping.direct_prefixes:
                matched = [
                    name
                    for name, classes in self.inventory.items()
                    if classes and name.startswith(prefix)
                ]
                self.assertTrue(
                    matched,
                    msg=f"模块 {module_name} 的前缀 {prefix!r} 未匹配到任何含 XCTestCase 的测试文件",
                )

        for filename in selector.CORE_APP_TEST_FILES:
            self.assertIn(
                filename,
                self.inventory,
                msg=f"CORE_APP_TEST_FILES 引用了不存在的测试文件：Tests/{filename}",
            )
            self.assertTrue(
                self.inventory[filename],
                msg=f"CORE_APP_TEST_FILES 引用的 Tests/{filename} 不包含任何 XCTestCase 类",
            )

    def test_support_files_are_valid_and_complete(self) -> None:
        """所有不含 XCTestCase 的 Tests/*.swift 辅助文件都必须归属到全局夹具或 TEST_SUPPORT_MAP。"""
        for filename, module_name in selector.TEST_SUPPORT_MAP.items():
            self.assertIn(
                filename,
                self.inventory,
                msg=f"TEST_SUPPORT_MAP 引用了不存在的文件：Tests/{filename}",
            )
            self.assertIn(
                module_name,
                selector.FEATURE_MODULE_MAP,
                msg=f"TEST_SUPPORT_MAP 中 Tests/{filename} 指向未知模块 {module_name}",
            )
            self.assertEqual(
                self.inventory[filename],
                [],
                msg=f"Tests/{filename} 含有 XCTestCase，不应放在 TEST_SUPPORT_MAP 中",
            )

        # 检查仓库中所有不含 XCTestCase 的文件，防止漏登记新的 *TestSupport.swift
        actual_support_files = {
            name for name, classes in self.inventory.items() if not classes
        }
        known_support_files = set(selector.TEST_SUPPORT_MAP.keys()) | {
            path[len("Tests/") :]
            for path in selector.FORCE_FULL_FILES
            if path.startswith("Tests/")
        }
        self.assertEqual(
            actual_support_files,
            known_support_files,
            msg=(
                f"Tests/ 辅助文件未完整登记："
                f"未登记={sorted(actual_support_files - known_support_files)}，"
                f"多余={sorted(known_support_files - actual_support_files)}"
            ),
        )

    def test_zero_orphan_xctest_files(self) -> None:
        """零孤儿守卫：Tests/ 下每一个含 XCTestCase 的文件都必须被 Feature 映射或 Core/App 覆盖。"""
        all_test_files = {
            name for name, classes in self.inventory.items() if classes
        }
        covered_files = set(selector.CORE_APP_TEST_FILES)
        for module_name in selector.FEATURE_MODULE_MAP:
            covered_files.update(
                selector.resolve_module_test_files(module_name, self.inventory)
            )

        orphans = sorted(all_test_files - covered_files)
        self.assertEqual(
            orphans,
            [],
            msg=f"发现未归属到任何 Feature 模块或 Core/App 全量清单的孤儿测试文件：{orphans}",
        )

    def test_ios_tests_workflow_wires_skip_xctest_gate(self) -> None:
        """工作流守卫：确认 ios-tests.yml 已接通 plan -> test 的 skip_xctest 跳过门禁。"""
        workflow_text = (ROOT / ".github/workflows/ios-tests.yml").read_text(encoding="utf-8")
        # plan job 必须把判定脚本写出的 skip_xctest 暴露为 job output
        self.assertIn("skip_xctest: ${{ steps.test_plan.outputs.skip_xctest }}", workflow_text)
        # 只有明确要求执行时才展开矩阵；缺字段由始终运行的 test 汇总拒绝。
        self.assertIn("needs: plan", workflow_text)
        self.assertIn("if: ${{ needs.plan.outputs.skip_xctest == 'false' }}", workflow_text)
        self.assertIn("\n  test:\n", workflow_text)
        self.assertIn("options: ['1', '2']", workflow_text)
        self.assertNotIn("continue-on-error: true", workflow_text)
        self.assertIn("vars.PR_XCTEST_SHARDS || '2'", workflow_text)
        self.assertEqual(workflow_text.count("github.event.pull_request.head.sha || github.sha"), 3)
        self.assertNotIn("push:", workflow_text.split("on:\n", 1)[1].split("permissions:", 1)[0])
        self.assertIn("fromJSON(needs.plan.outputs.matrix)", workflow_text)
        self.assertIn("needs: [plan, execute]", workflow_text)
        self.assertNotIn("gh run download", workflow_text)
        self.assertNotIn("actions: read", workflow_text)
        self.assertIn("ref: ${{ env.TEST_SHA }}", workflow_text)
        self.assertNotIn("ios-ipa.yml", workflow_text)

    def test_both_workflows_verify_before_the_only_archive(self) -> None:
        """不触发 IPA 也能守住依赖链：只有 tag push 的 release 有写权限。"""
        ipa = (ROOT / ".github/workflows/ios-ipa.yml").read_text()
        pr = (ROOT / ".github/workflows/ios-tests.yml").read_text()
        for workflow in (ipa, pr):
            self.assertIn("needs: [plan, execute]\n    if: ${{ always() }}", workflow)
            self.assertIn("fail-fast: false", workflow)
            self.assertIn("max-parallel: 2", workflow)
            self.assertIn("matrix.shard == 1", workflow)
            self.assertIn("Scripts/xctest_results.py verify", workflow)
            self.assertLess(workflow.index("run_xctest.sh check-inputs"), workflow.index("run_xctest.sh install"))
            self.assertNotIn("[1,2]", workflow)
        self.assertNotIn("xcodebuild archive", pr)
        self.assertIn("vars.IPA_XCTEST_SHARDS || '2'", ipa)
        self.assertIn('test "$PLAN_SCOPE" = full', ipa)
        self.assertIn("--mode full", ipa)
        self.assertNotIn("\n  pull_request:", ipa)
        self.assertIn("- 'v*'", ipa)
        self.assertIn("cancel-in-progress: false", ipa)
        self.assertEqual(ipa.count("xcodebuild archive"), 1)
        build, release = ipa.split("\n  release:\n")
        self.assertNotIn("contents: write", build)
        self.assertIn("contents: write", release)
        archive = build.split("\n  build:\n")[1]
        self.assertIn("needs: verify", archive)
        self.assertNotIn("matrix:", archive)
        self.assertNotIn("run_xctest.sh", archive)
        self.assertIn("test_distribution.py", archive)
        self.assertIn("needs: build", release)
        for part in (archive, release):
            self.assertIn("github.event_name == 'push' && startsWith(github.ref, 'refs/tags/')", part)

    def test_runner_script_uses_verified_prebuilt_xcodegen_and_real_xctest(self) -> None:
        """校验默认安装来源、固定摘要与真实的 build/test 两阶段命令。"""
        script = (ROOT / "Scripts/run_xctest.sh").read_text(encoding="utf-8")
        self.assertIn("xcodegen.zip", script)
        self.assertIn("shasum -a 256 -c -", script)
        self.assertIn("85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b", script)
        self.assertIn("xcodebuild build-for-testing", script)
        self.assertIn("xcodebuild test-without-building", script)
        self.assertIn("-enumerate-tests -test-enumeration-style flat -test-enumeration-format json", script)
        self.assertIn("-showdestinations", script)


class SwiftClassExtractionTests(unittest.TestCase):
    """验证 Swift 源码中 XCTestCase 类名的准确提取。"""

    def test_multi_class_real_files_expand_correctly(self) -> None:
        """核对仓库内已知的“多类测试文件”和“类名与文件名不同”的文件展开结果。"""
        inventory = selector.scan_test_inventory(ROOT)
        self.assertEqual(
            set(inventory["LessonsTests.swift"]),
            {"LessonsPaginationTests", "LessonContractTests", "LessonTimelineTests"},
        )
        self.assertNotIn("LessonsTests", inventory["LessonsTests.swift"])
        self.assertEqual(
            set(inventory["DictionaryDetailTests.swift"]),
            {
                "DictionaryPresentationTests",
                "DictionaryNotebookStateTests",
                "DictionaryCompactLayoutTests",
                "DictionaryDetailTests",
            },
        )
        self.assertEqual(
            set(inventory["LessonProgressTests.swift"]),
            {"LessonProgressSaverTests", "LessonModelTests"},
        )
        self.assertEqual(
            set(inventory["TodayModelTests.swift"]),
            {"TodayModelTests", "StudyIntervalTests"},
        )

    def test_comments_strings_and_modifiers_handled_safely(self) -> None:
        """注释与字符串里的伪类声明不应误报，合法修饰符与嵌套注释应正确处理。"""
        sample = '''
        import XCTest
        // final class CommentedOutTests: XCTestCase {}
        /*
         /* 嵌套块注释中的类也不应被提取 */
         class NestedCommentTests: XCTestCase {}
        */
        let text = "class InsideStringTests: XCTestCase {}"
        class HelperOnly: SomeProtocol {}
        @MainActor final class RealMainActorTests: XCTestCase {}
        public class RealPublicTests: XCTest.XCTestCase, Sendable {}
        '''
        self.assertEqual(
            selector.extract_xctest_classes(sample),
            ["RealMainActorTests", "RealPublicTests"],
        )


class IncrementalSelectionBehaviorTests(unittest.TestCase):
    """验证四级判定优先级、跨模块联动、回退保护与手动模式。"""

    def _plan_for_paths(self, paths, **kwargs):
        entries = [selector.ChangedEntry(status="M", path=p) for p in paths]
        return selector.build_test_plan(ROOT, mode="auto", changed_entries=entries, **kwargs)

    def test_lessons_module_expands_classes_and_excludes_unrelated_modules(self) -> None:
        """仅改 Features/Lessons/ 时应展开全部 Lessons 直接+联动测试类，排除无关模块。"""
        plan = self._plan_for_paths(["Features/Lessons/LessonModel.swift"])
        self.assertEqual(plan["scope"], "incremental")
        classes = set(plan["selected_test_classes"])
        # 多类文件 LessonsTests.swift 与 LessonProgressTests.swift 必须展开为真实类名
        self.assertTrue(
            {
                "LessonsPaginationTests",
                "LessonContractTests",
                "LessonTimelineTests",
                "LessonProgressSaverTests",
                "LessonModelTests",
                "LessonAudioPlayerTests",
                "TranscriptComparisonTests",
                "PracticeDictationSessionTests",
                "HomeLessonModelTests",
                "UILayoutAndContrastRegressionTests",
            }.issubset(classes)
        )
        # 无关模块不应混入
        self.assertNotIn("ChatServiceTests", classes)
        self.assertNotIn("WordbookServiceTests", classes)
        self.assertNotIn("MatchingGameTests", classes)
        self.assertIn(
            "-only-testing:EnglishLearningTests/LessonsPaginationTests",
            plan["only_testing_args"],
        )

    def test_cross_module_linkages(self) -> None:
        """验证计划要求的关键跨模块联动关系。"""
        examples_plan = self._plan_for_paths(["Features/Examples/ExamplesModel.swift"])
        self.assertEqual(examples_plan["scope"], "incremental")
        self.assertIn("LessonSentenceSheetsTests", examples_plan["selected_test_classes"])

        chat_plan = self._plan_for_paths(["Features/Chat/ChatModel.swift"])
        self.assertEqual(chat_plan["scope"], "incremental")
        self.assertIn("StudyEntryMigrationTests", chat_plan["selected_test_classes"])

        notebook_plan = self._plan_for_paths(["Features/Notebook/NotebookModel.swift"])
        self.assertEqual(notebook_plan["scope"], "incremental")
        self.assertIn("DictionaryNotebookStateTests", notebook_plan["selected_test_classes"])

        study_plan = self._plan_for_paths(["Features/Study/StudyModel.swift"])
        self.assertEqual(study_plan["scope"], "incremental")
        self.assertIn("StudyIntervalTests", study_plan["selected_test_classes"])

    def test_level1_force_full_triggers(self) -> None:
        """所有 Level 1 高风险路径与未知路径都必须安全回退到 scope=full。"""
        force_full_cases = [
            "Core/Networking/APIClient.swift",
            "App/EnglishLearningApp.swift",
            "Resources/Assets.xcassets/Contents.json",
            "project.yml",
            ".github/workflows/ios-tests.yml",
            ".github/workflows/ios-ipa.yml",
            "Scripts/validate_scaffold.py",
            "Scripts/select_xctest_targets.py",
            "Tests/MockURLProtocol.swift",
            "Features/BrandNewModule/NewView.swift",
            "SomeUnknownTopLevel/file.txt",
        ]
        for path in force_full_cases:
            with self.subTest(path=path):
                plan = self._plan_for_paths([path])
                self.assertEqual(plan["scope"], "full")
                self.assertEqual(plan["only_testing_args"], [])
                self.assertIn(path, plan["force_full_triggers"])

    def test_mixed_changes_aggregation(self) -> None:
        """验证混合变更：含 Core 回退 full、含 Docs 不影响增量、双模块取去重并集。"""
        # Lessons + Core → full
        mixed_core = self._plan_for_paths([
            "Features/Lessons/LessonModel.swift",
            "Core/Audio/AudioSessionCoordinator.swift",
        ])
        self.assertEqual(mixed_core["scope"], "full")

        # Lessons + Docs → 仅跑 Lessons
        lessons_only = self._plan_for_paths(["Features/Lessons/LessonModel.swift"])
        lessons_and_docs = self._plan_for_paths([
            "Features/Lessons/LessonModel.swift",
            "docs/plan/2026-12-23-ci-incremental-xctest-plan.md",
            "README.md",
        ])
        self.assertEqual(lessons_and_docs["scope"], "incremental")
        self.assertEqual(
            lessons_and_docs["selected_test_classes"],
            lessons_only["selected_test_classes"],
        )

        # Lessons + Dictation → 去重并集
        dictation_only = self._plan_for_paths(["Features/Dictation/DictationModel.swift"])
        both = self._plan_for_paths([
            "Features/Lessons/LessonModel.swift",
            "Features/Dictation/DictationModel.swift",
        ])
        self.assertEqual(both["scope"], "incremental")
        self.assertEqual(
            set(both["selected_test_classes"]),
            set(lessons_only["selected_test_classes"]) | set(dictation_only["selected_test_classes"]),
        )
        # 确认去重无重复项
        self.assertEqual(len(both["selected_test_classes"]), len(set(both["selected_test_classes"])))

    def test_ignored_only_changes_run_smoke_test(self) -> None:
        """纯文档与非 XCTest 工具脚本变更应进入 scope=smoke 并跳过 XCTest。"""
        plan = self._plan_for_paths([
            "docs/plan/2026-12-23-ci-incremental-xctest-plan.md",
            "Docs/notes.md",
            "README.md",
            "Scripts/test_select_xctest_targets.py",
        ])
        self.assertEqual(plan["scope"], "smoke")
        self.assertTrue(plan["skip_xctest"])
        self.assertEqual(plan["selected_test_classes"], [])
        self.assertEqual(plan["only_testing_args"], [])
        self.assertEqual(plan["test_class_count"], 0)

    def test_docs_design_md_and_png_assets_skip_xctest(self) -> None:
        """docs/design 下的 md + png/jpg 等文档资产应判定为 scope=smoke 且跳过 XCTest。"""
        # 场景 1：完整还原 PR #85 的纯文档与设计截图变更
        pr85_paths = [
            "docs/design/telegram-ios-design-inspiration-20261224.md",
            "docs/design/assets/telegram-ios-appstore-01.png",
            "docs/design/assets/telegram-ios-appstore-02.png",
            "docs/design/assets/telegram-ios-appstore-03.png",
            "docs/design/assets/telegram-ios-appstore-04.png",
        ]
        pr85_plan = self._plan_for_paths(pr85_paths)
        self.assertEqual(pr85_plan["scope"], "smoke")
        self.assertTrue(pr85_plan["skip_xctest"])
        self.assertEqual(pr85_plan["selected_test_classes"], [])
        self.assertEqual(pr85_plan["only_testing_args"], [])
        self.assertEqual(pr85_plan["test_class_count"], 0)
        self.assertEqual(set(pr85_plan["ignored_files"]), set(pr85_paths))

        # 场景 2：更多文档目录（含大小写与 jpg/jpeg/webp/svg 等图片格式）以及根目录/.github 下的 Markdown
        extra_doc_paths = [
            "docs/design/assets/mockup.jpg",
            "docs/design/assets/flow.JPEG",
            "docs/design/assets/preview.webp",
            "docs/design/assets/diagram.svg",
            "DOCS/guide/setup.MD",
            "Documentation/Design/Phase1.2b/speaker-chat-screen-20261208.png",
            "CHANGELOG.md",
            ".github/PULL_REQUEST_TEMPLATE.md",
        ]
        extra_plan = self._plan_for_paths(extra_doc_paths)
        self.assertEqual(extra_plan["scope"], "smoke")
        self.assertTrue(extra_plan["skip_xctest"])
        self.assertEqual(extra_plan["only_testing_args"], [])

    def test_app_assets_xcassets_and_non_docs_images_never_skip_xctest(self) -> None:
        """App 内 Assets.xcassets 图片与 docs/ 外的散落图片绝不能误判为纯文档跳过 XCTest。"""
        # 这些路径都必须触发全量回退（scope=full, skip_xctest=False）
        must_force_full_images = [
            "Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png",
            "Resources/Assets.xcassets/Banner.imageset/banner.jpg",
            "App/Assets.xcassets/Launch.imageset/bg.png",
            "Features/Lessons/Custom.xcassets/cover.png",
            "docs/fake.xcassets/icon.png",
            "screenshot.png",
            "SomeUnknownDir/diagram.jpg",
        ]
        for path in must_force_full_images:
            with self.subTest(path=path):
                plan = self._plan_for_paths([path])
                self.assertEqual(plan["scope"], "full")
                self.assertFalse(plan["skip_xctest"])
                self.assertIn(path, plan["force_full_triggers"])

        # Features 业务目录下的普通图片也不跳过，按所属 Feature 模块执行增量测试
        feature_img_plan = self._plan_for_paths(["Features/Lessons/cover.png"])
        self.assertEqual(feature_img_plan["scope"], "incremental")
        self.assertFalse(feature_img_plan["skip_xctest"])
        self.assertIn("Lessons", feature_img_plan["matched_modules"])

    def test_mixed_code_and_docs_design_assets_do_not_skip_xctest(self) -> None:
        """混合变更（代码或 App 资源 + docs/design md/png）不能跳过 XCTest，并保持正确范围。"""
        # 1. Feature 业务代码 + docs/design md & png → 仅跑对应 Feature 增量测试，不跳过
        lessons_only = self._plan_for_paths(["Features/Lessons/LessonModel.swift"])
        mixed_feature = self._plan_for_paths([
            "Features/Lessons/LessonModel.swift",
            "docs/design/telegram-ios-design-inspiration-20261224.md",
            "docs/design/assets/telegram-ios-appstore-01.png",
        ])
        self.assertEqual(mixed_feature["scope"], "incremental")
        self.assertFalse(mixed_feature["skip_xctest"])
        self.assertEqual(
            mixed_feature["selected_test_classes"],
            lessons_only["selected_test_classes"],
        )
        self.assertIn(
            "docs/design/assets/telegram-ios-appstore-01.png",
            mixed_feature["ignored_files"],
        )

        # 2. Core 共享层代码 + docs/design md & png → 全量测试，不跳过
        mixed_core = self._plan_for_paths([
            "Core/DesignSystem/Tokens.swift",
            "docs/design/telegram-ios-design-inspiration-20261224.md",
            "docs/design/assets/telegram-ios-appstore-01.png",
        ])
        self.assertEqual(mixed_core["scope"], "full")
        self.assertFalse(mixed_core["skip_xctest"])

        # 3. Assets.xcassets 图片 + docs/design md & png → 全量测试，不跳过
        mixed_assets = self._plan_for_paths([
            "Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png",
            "docs/design/telegram-ios-design-inspiration-20261224.md",
            "docs/design/assets/telegram-ios-appstore-01.png",
        ])
        self.assertEqual(mixed_assets["scope"], "full")
        self.assertFalse(mixed_assets["skip_xctest"])
        self.assertIn(
            "Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png",
            mixed_assets["force_full_triggers"],
        )

    def test_direct_test_file_and_support_file_changes(self) -> None:
        """改单个测试文件只跑其内部类；改模块 Support 文件展开为该模块完整测试集合。"""
        single_test = self._plan_for_paths(["Tests/LessonProgressTests.swift"])
        self.assertEqual(single_test["scope"], "incremental")
        self.assertEqual(
            single_test["selected_test_classes"],
            ["LessonModelTests", "LessonProgressSaverTests"],
        )

        support_plan = self._plan_for_paths(["Tests/StudyTestSupport.swift"])
        study_module_plan = self._plan_for_paths(["Features/Study/StudyModel.swift"])
        self.assertEqual(support_plan["scope"], "incremental")
        self.assertEqual(
            support_plan["selected_test_classes"],
            study_module_plan["selected_test_classes"],
        )

    def test_rename_across_modules_uses_both_sides(self) -> None:
        """跨模块重命名文件时，源路径与目标路径双边都必须参与判定。"""
        entries = [
            selector.ChangedEntry(
                status="R100",
                old_path="Features/Examples/SharedHelper.swift",
                path="Features/Grammar/SharedHelper.swift",
            )
        ]
        plan = selector.build_test_plan(ROOT, mode="auto", changed_entries=entries)
        self.assertEqual(plan["scope"], "incremental")
        self.assertEqual(set(plan["matched_modules"]), {"Examples", "Grammar"})
        self.assertIn("ExamplesModelTests", plan["selected_test_classes"])
        self.assertIn("GrammarModelsTests", plan["selected_test_classes"])

    def test_deleting_test_file_only_falls_back_to_full(self) -> None:
        """仅删除某个不存在于磁盘的测试文件且无其他映射时，应安全回退 full。"""
        entries = [
            selector.ChangedEntry(status="D", path="Tests/DeletedLegacyTests.swift"),
        ]
        plan = selector.build_test_plan(ROOT, mode="auto", changed_entries=entries)
        self.assertEqual(plan["scope"], "full")
        self.assertEqual(plan["only_testing_args"], [])

    def test_diff_error_or_empty_diff_falls_back_to_full(self) -> None:
        """git diff 异常或非手动模式变更为空时，均必须安全回退 full。"""
        err_plan = selector.build_test_plan(
            ROOT,
            mode="auto",
            changed_entries=None,
            diff_error="fatal: bad revision",
        )
        self.assertEqual(err_plan["scope"], "full")
        self.assertIn("fatal: bad revision", str(err_plan["reason"]))

        empty_plan = selector.build_test_plan(ROOT, mode="auto", changed_entries=[])
        self.assertEqual(empty_plan["scope"], "full")

    def test_large_selection_upgrades_to_full(self) -> None:
        """当增量命中的测试类占比达到 >= 65% 时，自动升级为 full。"""
        # 同时改动多个大模块，确保去重类数超过总类数的 65%
        many_modules = [
            "Features/Chat/A.swift",
            "Features/Lessons/A.swift",
            "Features/Dictionary/A.swift",
            "Features/Dictation/A.swift",
            "Features/Grammar/A.swift",
            "Features/Wordbook/A.swift",
            "Features/Study/A.swift",
            "Features/Notebook/A.swift",
            "Features/Matching/A.swift",
            "Features/SpeakingTasks/A.swift",
            "Features/Home/A.swift",
        ]
        plan = self._plan_for_paths(many_modules)
        self.assertEqual(plan["scope"], "full")
        self.assertEqual(plan["only_testing_args"], [])
        self.assertIn("65%", str(plan["reason"]))

    def test_manual_full_and_custom_modes(self) -> None:
        """验证手动 full 模式和 custom 模式（含合法与非法输入校验）。"""
        # 即使变更里只有文档，mode=full 也必须返回 full
        full_plan = selector.build_test_plan(
            ROOT,
            mode="full",
            changed_entries=[selector.ChangedEntry(status="M", path="Docs/note.md")],
        )
        self.assertEqual(full_plan["scope"], "full")
        self.assertEqual(full_plan["only_testing_args"], [])

        # custom 合法输入（支持类名、带 target 前缀、带测试方法名）
        custom_plan = selector.build_test_plan(
            ROOT,
            mode="custom",
            only_testing_raw="LessonAudioPlayerTests, EnglishLearningTests/StudyGestureTests, TodayModelTests/testExample",
        )
        self.assertEqual(custom_plan["scope"], "custom")
        self.assertEqual(
            custom_plan["selected_test_classes"],
            ["LessonAudioPlayerTests", "StudyGestureTests", "TodayModelTests"],
        )
        self.assertEqual(
            custom_plan["only_testing_args"],
            [
                "-only-testing:EnglishLearningTests/LessonAudioPlayerTests",
                "-only-testing:EnglishLearningTests/StudyGestureTests",
                "-only-testing:EnglishLearningTests/TodayModelTests/testExample",
            ],
        )

        # custom 非法输入必须抛出 ValueError
        for invalid in ("", "   ", "NonExistentTests", "LessonsTests", "A/B/C/D"):
            with self.subTest(invalid=invalid):
                with self.assertRaises(ValueError):
                    selector.build_test_plan(ROOT, mode="custom", only_testing_raw=invalid)


class XCTestResultManifestTests(unittest.TestCase):
    """分片上线门禁比较 xcresult 实际用例 ID，失败、漏跑和重复均拒绝。"""

    def test_manifest_requires_every_case_to_pass_and_ids_to_be_unique(self) -> None:
        summary = {"totalTestCount": 2, "passedTests": 2, "failedTests": 0, "skippedTests": 0}
        tree = {"testNodes": [{"nodeType": "Test Suite", "children": [
            {"nodeType": "Test Case", "nodeIdentifier": "EnglishLearningTests/A/testOne", "durationInSeconds": 1.5},
            {"nodeType": "Test Case", "nodeIdentifier": "EnglishLearningTests/A/testTwo", "durationInSeconds": 2.0},
        ]}]}
        manifest = results.make_manifest(summary, tree)
        self.assertEqual(manifest["ids"], ["A/testOne", "A/testTwo"])
        self.assertEqual(manifest["durations"], {"A": 3.5})
        with self.assertRaises(ValueError):
            results.make_manifest({**summary, "skippedTests": 1}, tree)
        with self.assertRaises(ValueError):
            results.make_manifest(summary, {"testNodes": [tree["testNodes"][0] | {"children": [
                tree["testNodes"][0]["children"][0], tree["testNodes"][0]["children"][0],
            ]}]})

    def test_ambiguous_ids_zero_and_normalization_collisions_fail(self) -> None:
        # 类名和 target 重名时，带前缀与不带前缀必须得到同一个两段式 ID。
        same_name = "EnglishLearningTests/testExample"
        self.assertEqual(results.normalize_id(same_name), same_name)
        self.assertEqual(results.normalize_id("EnglishLearningTests/" + same_name + "()"), same_name)
        for raw in ("Other/A/testOne", "A/testOne/subcase", "A/", "A/testOne(x:)"):
            with self.assertRaises(ValueError):
                results.normalize_id(raw)
        summary = dict(totalTestCount=2, passedTests=2, failedTests=0, skippedTests=0)
        tree = {"testNodes": [{"nodeType": "Test Case", "nodeIdentifier": raw}
                              for raw in ("A/testOne", "EnglishLearningTests/A/testOne()")]}
        for counts in (summary, dict(summary, totalTestCount=0, passedTests=0), dict(summary, failedTests=1)):
            with self.assertRaises(ValueError):
                results.make_manifest(counts, tree)


class StaticShardTests(unittest.TestCase):
    """用极小的 Swift 样本串联计划、参数、枚举和汇总；不依赖历史 artifact 或 macOS。"""

    def setUp(self) -> None:
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        (self.root / "Tests").mkdir()
        self.source = self.root / "Tests/Example.swift"
        self.source.write_text('''
            #if DEBUG
            @MainActor final class A: XCTestCase {
                /* func testComment() {} /* 嵌套 */ */
                let example = #"class Fake: XCTestCase { func testFake() {} }"#
                @MainActor func testOne() async throws { func testLocal() {} }
                func testTwo() {}
            }
            final class B: XCTest.XCTestCase { func testOther() {} }
            #endif
        ''')
        # 单独保留其他类，让增量枚举必须检查范围以外的测试，避免静态清单自证。
        for name in "CD":
            (self.root / f"Tests/{name}.swift").write_text(f"class {name}: XCTestCase {{ func testMore() {{}} }}")
        self.plan = self.make_plan()
        self.tools = {key: "v1" for key in results.TOOL_FIELDS}
        self.reports = [dict(shard=i, sha="same", tools=self.tools, ids=ids, total=len(ids))
                        for i, ids in enumerate(self.plan["expected_shards"], 1)]
        self.reports[0]["enumerated_ids"] = self.plan["all_expected_ids"]

    def make_plan(self, mode="auto", shards=2, custom="", path="Tests/Example.swift"):
        plan = selector.build_test_plan(self.root, mode=mode, only_testing_raw=custom,
                                        changed_entries=[selector.ChangedEntry("M", path)])
        selector.prepare_shards(plan, self.root, shards, "same")
        results.validate_plan(plan, "same")
        return plan

    def test_real_pr_scopes_and_worker_limit(self) -> None:
        for path, scope, count in (("README.md", "smoke", 0), ("Tests/ChatAudioDurationTests.swift", "incremental", 1),
                                   ("Features/Lessons/Model.swift", "incremental", 2), ("Core/A.swift", "full", 2),
                                   (".github/workflows/ios-ipa.yml", "full", 2)):
            with self.subTest(path=path):
                plan = selector.build_test_plan(ROOT, changed_entries=[selector.ChangedEntry("M", path)], parallel_workers="2")
                selector.prepare_shards(plan, ROOT, 2, "same")
                results.validate_plan(plan, "same")
                self.assertEqual((plan["scope"], plan["shard_count"]), (scope, count))
                if count == 2:
                    self.assertEqual(plan["parallel_workers"], "1")
                if count == 1:
                    self.assertEqual(plan["selected_test_classes"], ["ChatAudioDurationTests"])
                    self.assertTrue(plan["only_testing_args"])

    def test_deterministic_whole_classes_and_strict_fallback(self) -> None:
        self.assertEqual(self.plan["expected_shards"], [["A/testOne", "A/testTwo"], ["B/testOther"]])
        self.assertEqual(self.plan["shard_weights"], [2, 1])
        self.assertEqual(self.make_plan("full")["shards"], [["A", "D"], ["B", "C"]])
        for fragment in ("class E: XCTestCase {}", "class A: XCTestCase { func testOther() {} }",
                         "class E: XCTestCase { func testFoo() {} func testFoo() {} }",
                         "extension A { func helper() {} func testExtra() {} }",
                         # 空子类也能继承测试；不能因为没有新方法就把它当作辅助类。
                         "class Inherited: A {}", "class Inherited: A { func testIndirect() {} }",
                         "class E: XCTestCase { static func testWrong() {} }",
                         "class E: XCTestCase { func testWithArgs(x: Int) {} }",
                         "#if OTHER\nclass E: XCTestCase { func testUnknown() {} }\n#endif"):
            with self.subTest(fragment=fragment):
                (self.root / "Tests/Unknown.swift").write_text(fragment)
                plan = self.make_plan()
                self.assertEqual((plan["scope"], plan["matrix"], plan["only_testing_args"]), ("full", [1], []))
                self.assertTrue(plan["fallback_reason"])
                self.assertEqual(self.make_plan("full")["matrix"], [1])
        # 编程错误不能伪装成可恢复的静态清单问题。
        with patch.object(selector, "scan_method_inventory", side_effect=RuntimeError), self.assertRaises(RuntimeError):
            self.make_plan()

    def test_single_full_incremental_and_custom_granularity(self) -> None:
        full = self.make_plan("full", shards=1)
        single = self.make_plan(shards=1)
        custom = self.make_plan("custom", custom="A/testTwo,B")
        self.assertEqual(custom["expected_ids"], ["A/testTwo", "B/testOther"])
        with self.assertRaises(ValueError):
            self.make_plan("custom", custom="A/testMissing")
        for plan in (full, single, custom):
            ids = plan["expected_ids"] or ["A/testNew"]
            report = dict(shard=1, ids=ids, total=len(ids), tools=self.tools, sha="same")
            results.verify_shards(plan, [report], "same")
            with self.assertRaises(ValueError):
                results.verify_shards(plan, [dict(report, ids=[], total=0)], "same")
            if plan is not full:
                with self.assertRaises(ValueError):
                    results.verify_shards(plan, [dict(report, ids=["A/testOne"], total=1)], "same")

    def test_preflight_checks_entire_file_and_checkout(self) -> None:
        env = dict(SHARD="1", SHARD_COUNT="2", TEST_SHA="same", PARALLEL_WORKERS="1")
        path = self.root / "only-testing-args-1.txt"
        good = "-only-testing:EnglishLearningTests/A\n"
        with patch.object(results, "BUILD", self.root):
            path.write_text(good)
            self.assertEqual(results.check_inputs(self.plan, env, "same"), path)
            for change in (dict(SHARD="3"), dict(SHARD_COUNT="1"), dict(PARALLEL_WORKERS="2"), dict(TEST_SHA="old")):
                with self.assertRaises(ValueError):
                    results.check_inputs(self.plan, env | change, "same")
            with self.assertRaises(ValueError):
                results.check_inputs(self.plan, env, "old")
            for text in ("", good.strip(), good + "-quiet\n", good * 2, good.replace("EnglishLearningTests", "Other")):
                path.write_text(text)
                with self.assertRaises(ValueError):
                    results.check_inputs(self.plan, env, "same")
            (self.root / "only-testing-args.txt").write_text("")
            results.check_inputs(self.make_plan("full", 1), dict(env, SHARD_COUNT="1"), "same")
            with self.assertRaises(ValueError):
                results.check_inputs(self.make_plan(shards=1), dict(env, SHARD_COUNT="1"), "same")

    def test_enumeration_requires_unfiltered_suite(self) -> None:
        ids = self.plan["all_expected_ids"]
        # 按 Xcode 16.4 的真实 flat 产物构造最小样本。即使本次增量只跑 A、B，
        # 无过滤枚举仍要包含 C、D；颠倒顺序是为了确认比较依据是方法 ID 而不是输出顺序。
        enabled = [{"identifier": f"EnglishLearningTests/{item}()"} for item in reversed(ids)]
        suite = {"testPlan": "EnglishLearning", "disabledTests": [], "enabledTests": enabled}
        data = {"errors": [], "values": [suite]}
        self.assertEqual(results.enumeration_ids(data, self.plan), ids)
        for invalid in (dict(data, errors=["failed"]), dict(data, values=[]), dict(data, values=[suite, suite]),
                        dict(data, values=[{"tests": ids}]), dict(data, values=[dict(suite, disabledTests=enabled[:1])])):
            with self.subTest(data=invalid), self.assertRaises(ValueError):
                results.enumeration_ids(invalid, self.plan)

        # 缺少未选中的 D、重复方法或对象格式错误，都必须在执行前被发现。
        for items in ([], enabled[1:], enabled + enabled[:1], ids, [{}], [{"identifier": None}]):
            with self.subTest(enabled=items), self.assertRaises(ValueError):
                results.enumeration_ids(dict(data, values=[dict(suite, enabledTests=items)]), self.plan)

    def test_gate_rejects_missing_duplicate_wrong_shard_and_wrong_tools(self) -> None:
        results.verify_shards(self.plan, self.reports, "same")
        first, second = self.reports
        all_ids = self.plan["all_expected_ids"]
        for reports in ([first], [first, first], [first, second, second],
                        [dict(item, ids=all_ids, total=len(all_ids)) for item in self.reports],
                        [dict(first, ids=["B/testOther", "A/testTwo"]), dict(second, ids=["A/testOne"])],
                        [dict(first, ids=["A/testOne"] * 2), second], [dict(first, enumerated_ids=all_ids[:-1]), second],
                        [first, dict(second, tools=dict(self.tools, xcode="other"))], [first, dict(second, sha="other")]):
            with self.assertRaises(ValueError):
                results.verify_shards(self.plan, reports, "same")

    def test_upstream_failures_and_missing_outputs_never_skip_verification(self) -> None:
        env = dict(TEST_SHA="same", PLAN_RESULT="success", EXECUTE_RESULT="success", PLAN_SCOPE="incremental",
                   PLAN_SKIP="false", SHARD_COUNT="2", PLAN_MATRIX="[1, 2]", PARALLEL_WORKERS="1")
        results.verify_outputs(self.plan, env)
        for change in (dict(PLAN_RESULT="failure"), dict(EXECUTE_RESULT="skipped"), dict(EXECUTE_RESULT="cancelled"),
                       dict(PLAN_SKIP=""), dict(SHARD_COUNT="1"), dict(PLAN_MATRIX="[2,1]"), dict(PLAN_MATRIX="")):
            with self.assertRaises(ValueError):
                results.verify_outputs(self.plan, env | change)
        smoke = self.make_plan(path="README.md")
        results.verify_outputs(smoke, dict(env, PLAN_SKIP="true", SHARD_COUNT="0", PLAN_MATRIX="[]",
                                           PLAN_SCOPE="smoke", EXECUTE_RESULT="skipped"))
        results.verify_shards(smoke, [], "same")


class CliEndToEndTests(unittest.TestCase):
    """通过子进程调用脚本 CLI，验证 JSON、参数文件、GITHUB_OUTPUT 与 Markdown 摘要写出。"""

    def setUp(self) -> None:
        build_dir = ROOT / "build"
        build_dir.mkdir(exist_ok=True)
        self.temp_dir = tempfile.TemporaryDirectory(dir=build_dir, prefix="select-xctest-test-")
        self.addCleanup(self.temp_dir.cleanup)
        self.work_dir = Path(self.temp_dir.name)

    def _run_cli(self, extra_args):
        script = ROOT / "Scripts" / "select_xctest_targets.py"
        return subprocess.run(
            [sys.executable, "-I", str(script), "--repo-root", str(ROOT), *extra_args],
            capture_output=True,
            text=True,
            check=False,
        )

    def test_cli_incremental_outputs_files_and_summary(self) -> None:
        """离线变更列表驱动 CLI，验证全部产物文件与 GITHUB_OUTPUT 键值对。"""
        changed_file = self.work_dir / "changed.txt"
        changed_file.write_text("Features/Lessons/LessonModel.swift\n", encoding="utf-8")
        plan_file = self.work_dir / "xctest-plan.json"
        args_file = self.work_dir / "only-testing-args.txt"
        gh_output = self.work_dir / "github-output.txt"
        summary_file = self.work_dir / "summary.md"

        proc = self._run_cli([
            "--mode", "auto",
            "--changed-files-file", str(changed_file),
            "--plan-file", str(plan_file),
            "--args-file", str(args_file),
            "--github-output", str(gh_output),
            "--summary-file", str(summary_file),
            "--parallel-workers", "1",
        ])
        self.assertEqual(proc.returncode, 0, msg=proc.stderr)

        plan = json.loads(plan_file.read_text(encoding="utf-8"))
        self.assertEqual(plan["scope"], "incremental")
        args_lines = [line for line in args_file.read_text(encoding="utf-8").splitlines() if line]
        self.assertEqual(len(args_lines), len(plan["selected_test_classes"]))
        self.assertIn("-only-testing:EnglishLearningTests/LessonAudioPlayerTests", args_lines)

        gh_text = gh_output.read_text(encoding="utf-8")
        self.assertIn("scope=incremental\n", gh_text)
        self.assertIn("skip_xctest=false\n", gh_text)
        self.assertIn(f"args_file={args_file}\n", gh_text)

        summary_text = summary_file.read_text(encoding="utf-8")
        self.assertIn("### XCTest 范围判定", summary_text)
        self.assertIn("`incremental`", summary_text)

    def test_cli_docs_only_outputs_skip_xctest_true(self) -> None:
        """纯 docs/design md+png 变更通过 CLI 运行时，应输出 scope=smoke 与 skip_xctest=true。"""
        changed_file = self.work_dir / "docs-only.txt"
        changed_file.write_text(
            "\n".join([
                "A\tdocs/design/telegram-ios-design-inspiration-20261224.md",
                "A\tdocs/design/assets/telegram-ios-appstore-01.png",
                "A\tdocs/design/assets/telegram-ios-appstore-02.png",
                "A\tdocs/design/assets/telegram-ios-appstore-03.png",
                "A\tdocs/design/assets/telegram-ios-appstore-04.png",
            ]) + "\n",
            encoding="utf-8",
        )
        plan_file = self.work_dir / "xctest-plan.json"
        args_file = self.work_dir / "only-testing-args.txt"
        gh_output = self.work_dir / "github-output.txt"
        summary_file = self.work_dir / "summary.md"

        proc = self._run_cli([
            "--mode", "auto",
            "--changed-files-file", str(changed_file),
            "--plan-file", str(plan_file),
            "--args-file", str(args_file),
            "--github-output", str(gh_output),
            "--summary-file", str(summary_file),
        ])
        self.assertEqual(proc.returncode, 0, msg=proc.stderr)

        plan = json.loads(plan_file.read_text(encoding="utf-8"))
        self.assertEqual(plan["scope"], "smoke")
        self.assertTrue(plan["skip_xctest"])
        self.assertEqual(plan["test_class_count"], 0)
        self.assertEqual(args_file.read_text(encoding="utf-8"), "")

        gh_text = gh_output.read_text(encoding="utf-8")
        self.assertIn("scope=smoke\n", gh_text)
        self.assertIn("shard_count=0\n", gh_text)
        self.assertIn("matrix=[]\n", gh_text)
        self.assertIn("skip_xctest=true\n", gh_text)
        self.assertIn("test_class_count=0\n", gh_text)

        summary_text = summary_file.read_text(encoding="utf-8")
        self.assertIn("`smoke`", summary_text)
        self.assertIn("跳过 XCTest", summary_text)
        self.assertIn("docs/design/assets/telegram-ios-appstore-01.png", summary_text)

    def test_cli_invalid_git_ref_safely_falls_back_to_full(self) -> None:
        """当传入无法解析的 git base-ref 时，CLI 应退出 0 并安全产出 scope=full。"""
        plan_file = self.work_dir / "xctest-plan.json"
        args_file = self.work_dir / "only-testing-args.txt"
        proc = self._run_cli([
            "--mode", "auto",
            "--base-ref", "nonexistent-commit-sha-0000000",
            "--head-ref", "HEAD",
            "--plan-file", str(plan_file),
            "--args-file", str(args_file),
        ])
        self.assertEqual(proc.returncode, 0, msg=proc.stderr)
        plan = json.loads(plan_file.read_text(encoding="utf-8"))
        self.assertEqual(plan["scope"], "full")
        self.assertEqual(args_file.read_text(encoding="utf-8"), "")

    def test_cli_static_shards_generate_method_ids_and_separate_args(self) -> None:
        """静态清单按当前源码生成真实方法 ID，并把整类稳定分到互斥分片。"""
        plan_file = self.work_dir / "xctest-plan.json"
        args_file = self.work_dir / "only-testing-args.txt"
        proc = self._run_cli([
            "--mode", "full", "--head-ref", "HEAD", "--shards", "2",
            "--plan-file", str(plan_file), "--args-file", str(args_file),
        ])
        self.assertEqual(proc.returncode, 0, msg=proc.stderr)
        plan = json.loads(plan_file.read_text(encoding="utf-8"))
        self.assertEqual(plan["scope"], "full")
        self.assertEqual(plan["shard_count"], 2)
        self.assertEqual(plan["only_testing_args"], [])
        self.assertEqual(args_file.read_text(encoding="utf-8"), "")
        self.assertTrue(plan["expected_ids"])
        self.assertEqual(plan["sha"], subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip())
        results.validate_plan(plan, plan["sha"])
        self.assertEqual(sorted(sum(plan["expected_shards"], [])), sorted(plan["expected_ids"]))
        self.assertFalse(set(plan["expected_shards"][0]) & set(plan["expected_shards"][1]))
        for index, names in enumerate(plan["shards"], start=1):
            path = args_file.with_name(f"only-testing-args-{index}.txt")
            lines = path.read_text(encoding="utf-8").splitlines()
            self.assertEqual(lines, [f"-only-testing:EnglishLearningTests/{name}" for name in names])

        with self.assertRaises(ValueError):
            selector.split_test_classes({"OnlyClass"}, {"OnlyClass": 1}, 0)
        with self.assertRaises(ValueError):
            selector.split_test_classes({"EmptyClass"}, {"EmptyClass": 0}, 2)

    def test_cli_invalid_custom_class_returns_nonzero(self) -> None:
        """custom 模式传入不存在的类名时，CLI 必须返回非 0 立即拦截。"""
        plan_file = self.work_dir / "xctest-plan.json"
        args_file = self.work_dir / "only-testing-args.txt"
        proc = self._run_cli([
            "--mode", "custom",
            "--only-testing", "DefinitelyNotATestClass",
            "--plan-file", str(plan_file),
            "--args-file", str(args_file),
        ])
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("DefinitelyNotATestClass", proc.stderr)


if __name__ == "__main__":
    unittest.main()
