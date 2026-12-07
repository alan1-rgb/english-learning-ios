"""分发工具的回归测试：使用合成 IPA，不需要 Apple 凭据、Xcode 或网络。"""

import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
import zipfile

from generate_sidestore_source import make_source


ROOT = Path(__file__).resolve().parents[1]


class DistributionTests(unittest.TestCase):
    def setUp(self):
        # 所有测试数据都留在仓库忽略的 build 目录中；TemporaryDirectory 在测试结束时清理。
        build = ROOT / "build"
        build.mkdir(exist_ok=True)
        self.temporary = tempfile.TemporaryDirectory(dir=build, prefix="distribution-test-")
        self.addCleanup(self.temporary.cleanup)
        self.directory = Path(self.temporary.name)
        self.ipa = self.directory / "unsigned.ipa"
        # 合成 IPA 使用与 project.yml 一致的英文显示名；下方断言验证 source 和 CLI 均保留此名称。
        # 这样 SideStore 展示的应用名与安装包一致，也避免重新引入 Apple 不接受的中文 appIdName。
        self.info = {
            "CFBundleDisplayName": "English Learning",
            "CFBundleIdentifier": "com.englishlearning.app",
            "CFBundleShortVersionString": "1.2.3",
            "CFBundleVersion": "42",
            "MinimumOSVersion": "16.0",
            "CFBundleSupportedPlatforms": ["iPhoneOS"],
            "CFBundleExecutable": "EnglishLearning",
        }

    def write_ipa(self, *, binary=True, include_executable=True, extras=None):
        # Xcode 产物通常使用二进制 plist，也覆盖 XML，确保脚本不依赖 plist 的存储格式。
        plist_format = plistlib.FMT_BINARY if binary else plistlib.FMT_XML
        with zipfile.ZipFile(self.ipa, "w") as archive:
            archive.writestr("Payload/EnglishLearning.app/Info.plist",
                             plistlib.dumps(self.info, fmt=plist_format))
            if include_executable:
                # 合成字节只用于测 ZIP 结构，不代表可运行的 Mach-O，也不冒充编译验证。
                archive.writestr("Payload/EnglishLearning.app/EnglishLearning", b"test executable")
            for name, value in (extras or {}).items():
                archive.writestr(name, value)

    def source(self, tag="v1.2.3", repository="alan1-rgb/english-learning-ios"):
        return make_source(self.ipa, repository, tag)

    def test_metadata_matches_binary_plist_and_release_assets(self):
        self.write_ipa()
        source = self.source()
        app = source["apps"][0]
        version = app["versions"][0]
        asset_url = "https://github.com/alan1-rgb/english-learning-ios/releases/download/v1.2.3"
        self.assertEqual(source["sourceURL"],
                         "https://github.com/alan1-rgb/english-learning-ios/releases/latest/download/apps.json")
        self.assertEqual(app["name"], "English Learning")
        self.assertEqual(app["bundleIdentifier"], self.info["CFBundleIdentifier"])
        self.assertEqual(version["version"], "1.2.3")
        self.assertEqual(version["buildVersion"], "42")
        self.assertEqual(version["minOSVersion"], "16.0")
        self.assertEqual(version["size"], self.ipa.stat().st_size)
        self.assertEqual(version["downloadURL"], f"{asset_url}/unsigned.ipa")
        self.assertEqual(app["iconURL"], f"{asset_url}/icon.png")
        self.assertEqual(source["iconURL"], app["iconURL"])
        self.assertTrue(version["date"].endswith("Z"))
        for field in ("version", "downloadURL", "size", "minOSVersion"):
            self.assertEqual(app[field], version[field])
        self.assertEqual(app["versionDate"], version["date"])

    def test_xml_plist_and_bundle_name_fallback(self):
        del self.info["CFBundleDisplayName"]
        self.info["CFBundleName"] = "EnglishLearning"
        self.write_ipa(binary=False)
        self.assertEqual(self.source()["apps"][0]["name"], "EnglishLearning")

    def test_rejects_version_mismatch(self):
        self.write_ipa()
        with self.assertRaisesRegex(ValueError, "不一致"):
            self.source(tag="v1.2.4")

    def test_rejects_invalid_tags(self):
        self.write_ipa()
        for tag in ("1.2.3", "v1", "v1.2.3-beta", "v01.2.3", "v1.2.3/extra"):
            with self.subTest(tag=tag), self.assertRaisesRegex(ValueError, "发布 tag"):
                self.source(tag=tag)

    def test_rejects_invalid_repository(self):
        self.write_ipa()
        for repository in ("owner", "https://github.com/owner/repo", "owner/repo/extra", "owner/repo?x"):
            with self.subTest(repository=repository), self.assertRaisesRegex(ValueError, "owner/repo"):
                self.source(repository=repository)

    def test_rejects_simulator_archive(self):
        self.info["CFBundleSupportedPlatforms"] = ["iPhoneSimulator"]
        self.write_ipa()
        with self.assertRaisesRegex(ValueError, "真机归档"):
            self.source()

    def test_rejects_missing_metadata(self):
        del self.info["CFBundleVersion"]
        self.write_ipa()
        with self.assertRaisesRegex(ValueError, "CFBundleVersion"):
            self.source()

    def test_rejects_missing_executable(self):
        self.write_ipa(include_executable=False)
        with self.assertRaisesRegex(ValueError, "主程序文件"):
            self.source()

    def test_rejects_multiple_main_apps(self):
        self.write_ipa(extras={"Payload/Other.app/Info.plist": plistlib.dumps(self.info)})
        with self.assertRaisesRegex(ValueError, "恰好包含一个"):
            self.source()

    def test_ignores_framework_plist(self):
        self.write_ipa(extras={"Payload/EnglishLearning.app/Frameworks/Other.framework/Info.plist": b"ignored"})
        self.assertEqual(self.source()["apps"][0]["version"], "1.2.3")

    def test_rejects_signing_material_including_nested_bundles(self):
        for name in ("Payload/EnglishLearning.app/embedded.mobileprovision",
                     "Payload/EnglishLearning.app/_CodeSignature/CodeResources",
                     "Payload/EnglishLearning.app/PlugIns/Other.appex/embedded.mobileprovision"):
            with self.subTest(name=name):
                self.write_ipa(extras={name: b"test signing material"})
                with self.assertRaisesRegex(ValueError, "签名目录"):
                    self.source()

    def test_rejects_wrong_asset_filename(self):
        self.write_ipa()
        other = self.ipa.with_name("other.ipa")
        self.ipa.rename(other)
        with self.assertRaisesRegex(ValueError, "文件名"):
            make_source(other, "owner/repo", "v1.2.3")

    def test_cli_writes_json_and_refuses_overwrite(self):
        self.write_ipa()
        output = self.directory / "apps.json"
        command = [sys.executable, "-I", str(ROOT / "Scripts/generate_sidestore_source.py"),
                   "--ipa", str(self.ipa), "--repository", "owner/repo", "--tag", "v1.2.3",
                   "--output", str(output)]
        first = subprocess.run(command, capture_output=True, text=True)
        self.assertEqual(first.returncode, 0, first.stderr)
        original = output.read_text(encoding="utf-8")
        self.assertEqual(json.loads(original)["apps"][0]["name"], "English Learning")
        second = subprocess.run(command, capture_output=True, text=True)
        self.assertNotEqual(second.returncode, 0)
        self.assertIn("FileExistsError", second.stderr)
        self.assertEqual(output.read_text(encoding="utf-8"), original)

    @unittest.skipUnless(sys.platform == "darwin", "实际 ditto 打包需要 macOS；Linux 仅验证 source 生成")
    def test_macos_packaging_and_source_end_to_end(self):
        # macOS CI 会额外执行真正的 ditto 打包；这里仍使用合成 App，不代替 xcodebuild。
        archive = self.directory / "test archive.xcarchive"
        app = archive / "Products/Applications/EnglishLearning.app"
        app.mkdir(parents=True)
        (app / "Info.plist").write_bytes(plistlib.dumps(self.info))
        executable = app / "EnglishLearning"
        executable.write_bytes(b"test executable")
        executable.chmod(0o755)
        output = self.directory / "output with spaces"
        command = ["bash", str(ROOT / "Scripts/package_unsigned_ipa.sh"), str(archive), str(output)]
        result = subprocess.run(command, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.ipa = output / "unsigned.ipa"
        self.assertEqual(self.source()["apps"][0]["version"], "1.2.3")
        with zipfile.ZipFile(self.ipa) as packaged:
            binary = packaged.getinfo("Payload/EnglishLearning.app/EnglishLearning")
            self.assertTrue((binary.external_attr >> 16) & 0o111, "必须保留主程序执行权限")
        self.assertEqual(list(output.glob(".ipa-payload.*")), [])
        repeated = subprocess.run(command, capture_output=True, text=True)
        self.assertNotEqual(repeated.returncode, 0)
        self.assertIn("输出文件已存在", repeated.stderr)


if __name__ == "__main__":
    unittest.main()
