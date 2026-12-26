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
        # test job 必须依赖 plan，并在 skip_xctest == 'true' 时跳过整个 macOS XCTest job
        self.assertIn("needs: plan", workflow_text)
        self.assertIn("if: ${{ needs.plan.outputs.skip_xctest != 'true' }}", workflow_text)
        self.assertIn("\n  test:\n", workflow_text)
        self.assertIn("options: ['1', '2']", workflow_text)
        self.assertIn("continue-on-error: true", workflow_text)
        self.assertIn("ref: ${{ env.TEST_SHA }}", workflow_text)
        self.assertNotIn("ios-ipa.yml", workflow_text)

    def test_runner_script_uses_verified_prebuilt_xcodegen_and_real_xctest(self) -> None:
        """校验默认安装来源、固定摘要与真实的 build/test 两阶段命令。"""
        script = (ROOT / "Scripts/run_xctest.sh").read_text(encoding="utf-8")
        self.assertIn("xcodegen.zip", script)
        self.assertIn("shasum -a 256 -c -", script)
        self.assertIn("85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b", script)
        self.assertIn("xcodebuild build-for-testing", script)
        self.assertIn("xcodebuild test-without-building", script)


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

    def test_shard_verification_rejects_missing_duplicate_and_mismatched_toolchain(self) -> None:
        tools = {"xcode": "16"}
        plan = {"shards": [["A"], ["B"]], "head_ref": "same", "baseline_ids": ["A/test", "B/test"], "baseline_tools": tools}
        reports = [
            {"shard": 1, "sha": "same", "tools": tools, "ids": ["A/test"], "total": 1},
            {"shard": 2, "sha": "same", "tools": tools, "ids": ["B/test"], "total": 1},
        ]
        results.verify_shards(plan, reports, "same")
        for invalid in (
            [reports[0], {**reports[1], "ids": ["A/test"]}],
            [reports[0], {**reports[1], "tools": {"xcode": "17"}}],
            [reports[0], {**reports[1], "sha": "other"}],
        ):
            with self.subTest(invalid=invalid[1]):
                with self.assertRaises(ValueError):
                    results.verify_shards(plan, invalid, "same")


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

    def test_cli_shards_require_same_sha_unfiltered_baseline_and_write_separate_args(self) -> None:
        """只有同 SHA 无过滤结果才分片；多类同文件按类拆开，full 参数文件保持为空。"""
        inventory = selector.scan_test_inventory(ROOT)
        classes = selector.all_known_test_classes(inventory)
        identifiers = [f"{name}/test{index}" for index, name in enumerate(sorted(classes))]
        baseline = {
            "sha": "same-sha", "unfiltered": True, "total": len(identifiers),
            "ids": identifiers, "tools": {"xcode": "16"},
        }
        shards = selector.split_full_suite(classes, baseline, "same-sha")
        self.assertEqual(len(shards), 2)
        self.assertTrue(all(shards))
        self.assertFalse(set(shards[0]) & set(shards[1]))
        self.assertEqual(set(shards[0]) | set(shards[1]), classes)
        self.assertEqual(selector.split_full_suite(classes, baseline, "other-sha"), [])
        self.assertEqual(selector.split_full_suite(classes, {key: value for key, value in baseline.items() if key != "tools"}, "same-sha"), [])
        incomplete = {**baseline, "ids": identifiers[:-1], "total": len(identifiers) - 1}
        self.assertEqual(selector.split_full_suite(classes, incomplete, "same-sha"), [])

        baseline_file = self.work_dir / "baseline.json"
        baseline_file.write_text(json.dumps(baseline), encoding="utf-8")
        plan_file = self.work_dir / "xctest-plan.json"
        args_file = self.work_dir / "only-testing-args.txt"
        proc = self._run_cli([
            "--mode", "full", "--head-ref", "same-sha", "--shard-baseline", str(baseline_file),
            "--plan-file", str(plan_file), "--args-file", str(args_file),
        ])
        self.assertEqual(proc.returncode, 0, msg=proc.stderr)
        plan = json.loads(plan_file.read_text(encoding="utf-8"))
        self.assertEqual(plan["scope"], "full")
        self.assertEqual(plan["only_testing_args"], [])
        self.assertEqual(args_file.read_text(encoding="utf-8"), "")
        args_by_class = []
        for index, names in enumerate(plan["shards"], start=1):
            path = args_file.with_name(f"only-testing-args-{index}.txt")
            lines = path.read_text(encoding="utf-8").splitlines()
            self.assertEqual(len(lines), len(names))
            args_by_class.extend(line.rsplit("/", 1)[-1] for line in lines)
        self.assertEqual(set(args_by_class), classes)

    def test_cli_shard_fallback_reports_baseline_lookup_status_consistently(self) -> None:
        """基线查找失败时，计划 JSON、GitHub 输出和摘要必须说明同一个单片回退原因。"""
        cases = (
            ("lookup_failed", "GitHub Actions 基线查询失败"),
            ("no_candidate", "同 SHA 没有可检索的成功全量候选"),
            ("download_failed", "候选基线产物下载失败"),
            ("file_missing", "候选产物缺少非空 manifest-1.json"),
        )
        for status, expected_reason in cases:
            with self.subTest(status=status):
                plan_file = self.work_dir / f"{status}-plan.json"
                args_file = self.work_dir / f"{status}-args.txt"
                output_file = self.work_dir / f"{status}-output.txt"
                summary_file = self.work_dir / f"{status}-summary.md"
                proc = self._run_cli([
                    "--mode", "full", "--head-ref", "same-sha",
                    "--shard-baseline", str(self.work_dir / "missing-baseline.json"),
                    "--shard-baseline-status", status,
                    "--plan-file", str(plan_file), "--args-file", str(args_file),
                    "--github-output", str(output_file), "--summary-file", str(summary_file),
                ])
                self.assertEqual(proc.returncode, 0, msg=proc.stderr)
                plan = json.loads(plan_file.read_text(encoding="utf-8"))
                output = output_file.read_text(encoding="utf-8")
                summary = summary_file.read_text(encoding="utf-8")
                self.assertEqual(plan["baseline_status"], status)
                self.assertEqual(plan["shard_fallback_reason"], expected_reason)
                self.assertEqual(plan.get("shards", []), [])
                self.assertEqual(args_file.read_text(encoding="utf-8"), "")
                self.assertIn("shards=[1]", output)
                self.assertIn(f"baseline_status={status}", output)
                self.assertIn(expected_reason, output)
                self.assertIn(expected_reason, summary)
                self.assertIn("相同 SHA 和环境再次发起 full + 2", summary)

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
