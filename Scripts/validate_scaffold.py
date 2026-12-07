"""在 Linux 上检查工程配置和资源；这不能替代 XcodeGen 生成、Swift 编译或 XCTest。"""

import argparse
import json
from pathlib import Path
import re
import shutil
import struct
import zlib

import yaml


def check(condition, message):
    """主动报错而非使用 assert，避免 Python 优化模式意外跳过校验。"""
    if not condition:
        raise ValueError(message)


def validate_project(root):
    # safe_load 只读取 YAML 数据，不允许配置文件构造任意 Python 对象。
    project = yaml.safe_load((root / "project.yml").read_text(encoding="utf-8"))
    check(project["options"]["deploymentTarget"]["iOS"] == "16.0", "最低版本必须为 iOS 16.0")
    settings = project["settings"]["base"]
    check(settings["TARGETED_DEVICE_FAMILY"] == "1", "只允许 iPhone")
    check(settings["SUPPORTS_MACCATALYST"] is False, "不应启用 Mac Catalyst")
    app = project["targets"]["EnglishLearning"]
    check(app["type"] == "application" and app["platform"] == "iOS", "App target 类型不正确")
    check(app["settings"]["base"]["PRODUCT_BUNDLE_IDENTIFIER"] == "com.englishlearning.app", "Bundle ID 不匹配")
    info = app["info"]["properties"]
    # 显示名会被 SideStore 用于注册 Apple App ID；固定为英文，防止中文名称导致注册失败。
    check(info["CFBundleDisplayName"] == "English Learning", "显示名称不匹配")
    check(info["UISupportedInterfaceOrientations"] == ["UIInterfaceOrientationPortrait"], "只允许竖屏")
    check("UIUserInterfaceStyle" not in info, "不能强制固定浅色或深色")
    for target in project["targets"].values():
        for source in target["sources"]:
            check((root / source["path"]).is_dir(), f"缺少源目录：{source['path']}")
    tests = project["targets"]["EnglishLearningTests"]
    check(tests["type"] == "bundle.unit-test", "需要 XCTest target")
    check({"target": "EnglishLearning"} in tests["dependencies"], "测试需要依赖 App target")
    check(project["schemes"]["EnglishLearning"]["test"]["targets"] == ["EnglishLearningTests"], "Scheme 未包含测试")
    test_source = (root / "Tests/EnglishLearningTests.swift").read_text(encoding="utf-8")
    check(len(re.findall(r"func test\w+\(", test_source)) == 1, "应保留一个 XCTest 测试入口")
    print("通过：project.yml YAML 解析、目标配置、源码路径和测试配置静态检查")


def validate_assets(root):
    catalog = root / "Resources/Assets.xcassets"
    tokens = (root / "Core/DesignSystem/Tokens.swift").read_text(encoding="utf-8")
    names = set(re.findall(r'Color\("([A-Za-z]+)"\)', tokens))
    # Speaker 配对值现在直接定义在 Tokens.swift；仅未实测的第三级文字色继续引用旧资源。
    # 对照实测记录逐项检查，防止仅更改注释或漏掉某个深色值也能通过原来的资源检查。
    check(names == {"TextTertiary"}, "仅第三级文字色应保留旧 Asset 引用")
    expected_pairs = {
        "primary": ("007AFF", "007AFF"),
        "background": ("FFFFFF", "131313"),
        "card": ("F8F8F8", "262626"),
        "surfaceBlue": ("E6F2FF", "00254D"),
        "textPrimary": ("131313", "FFFFFF"),
        "textSecondary": ("D7D7D7", "4C4C4C"),
        "onPrimary": ("FFFFFF", "FFFFFF"),
        "border": ("F2F2F2", "393939"),
        "success": ("38AD49", "38AD49"),
        "error": ("D53F36", "D53F36"),
    }
    pairs = re.findall(
        r"static let (\w+) = adaptive\(light: 0x([0-9A-F]{6}), dark: 0x([0-9A-F]{6})\)", tokens
    )
    check({name: (light, dark) for name, light, dark in pairs} == expected_pairs,
          "Speaker 颜色配对必须与 speaker-values-20261208.md 实测一致")
    # 原有七组资源不在本阶段修改，仍检查它们的明暗结构和不透明度。
    asset_names = {path.stem for path in catalog.glob("*.colorset")}
    check(len(asset_names) == 7, "应保留原有七组颜色资源")
    for name in sorted(asset_names):
        contents = json.loads((catalog / f"{name}.colorset/Contents.json").read_text())
        colors = contents["colors"]
        check(len(colors) == 2, f"{name} 缺少明暗变体")
        variants = {"dark" if item.get("appearances") else "light": item for item in colors}
        check(set(variants) == {"light", "dark"}, f"{name} 明暗变体重复")
        for appearance, item in variants.items():
            if appearance == "dark":
                check(item["appearances"] == [{"appearance": "luminosity", "value": "dark"}], f"{name} 深色外观错误")
            components = item["color"]["components"]
            hex_value = "".join(f"{int(components[c], 16):02X}" for c in ("red", "green", "blue"))
            if name in names:
                check(f"{appearance} #{hex_value}" in tokens, f"{name} 与 Tokens.swift 注释不一致")
            check(components["alpha"] == "1.000", f"{name} 颜色应不透明")
    for path in catalog.rglob("Contents.json"):
        json.loads(path.read_text())
    print("通过：Speaker 实测颜色配对、七组原有资源的 light/dark 变体和 Asset Catalog JSON")

    contents = json.loads((catalog / "AppIcon.appiconset/Contents.json").read_text())
    image = contents["images"][0]
    check(image["size"] == "1024x1024" and image["platform"] == "ios", "图标配置不正确")
    data = (catalog / "AppIcon.appiconset" / image["filename"]).read_bytes()
    check(data[:8] == b"\x89PNG\r\n\x1a\n", "图标不是 PNG")
    offset, compressed, header = 8, bytearray(), None
    # 检查 PNG 的数据块完整性并解压像素，确认不是只有正确文件名的损坏图片。
    while offset < len(data):
        length = struct.unpack_from(">I", data, offset)[0]
        kind = data[offset + 4:offset + 8]
        payload = data[offset + 8:offset + 8 + length]
        crc = struct.unpack_from(">I", data, offset + 8 + length)[0]
        check(zlib.crc32(kind + payload) == crc, "PNG CRC 校验失败")
        if kind == b"IHDR":
            header = struct.unpack(">IIBBBBB", payload)
        elif kind == b"IDAT":
            compressed.extend(payload)
        offset += length + 12
    check(header == (1024, 1024, 8, 2, 0, 0, 0), "图标必须为 1024px、8 位 RGB、不含 alpha")
    check(len(zlib.decompress(compressed)) == 1024 * (1 + 1024 * 3), "PNG 像素数据尺寸错误")
    print("通过：1024×1024 RGB 占位图标、CRC 和像素数据完整性")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path, help="仓库根目录")
    root = parser.parse_args().root.resolve()
    validate_project(root)
    validate_assets(root)
    print(f"xcodegen：{shutil.which('xcodegen') or '未安装，已使用 PyYAML 校验'}")
    print("未执行：XcodeGen 工程生成、Swift/iOS 编译、XCTest 和模拟器验证；需要 macOS + Xcode。")


if __name__ == "__main__":
    main()
