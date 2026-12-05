"""生成初始化用的颜色集和 App 图标；只使用 Python 标准库，不下载外部图片。"""

import argparse
import json
from pathlib import Path
import struct
import zlib


# 数值来源与补充规则详见 Tokens.swift；每组依次是浅色、深色的 sRGB 十六进制颜色。
# 修改主题时同时更新此表和 Tokens.swift 中的来源注释，再运行本脚本生成颜色资源。
PALETTE = {
    "Primary": ("245C43", "9AC8AB"),
    "Background": ("F6F7F2", "121A16"),
    "Card": ("FFFFFF", "1C2821"),
    "TextPrimary": ("202E29", "EDF3EE"),
    "TextSecondary": ("637067", "B4C2B7"),
    "TextTertiary": ("68736A", "94A598"),
    "OnPrimary": ("FFFFFF", "12271B"),
}
INFO = {"author": "xcode", "version": 1}


def write_json(path, value):
    """Asset Catalog 使用固定的 Contents.json 文件名，写入换行便于 Git 比较。"""
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2) + "\n", encoding="utf-8")


def color_entry(hex_value, dark=False):
    """普通条目是浅色默认值；luminosity=dark 条目由系统在深色模式自动选择。"""
    components = {
        name: "0x" + hex_value[index:index + 2]
        for name, index in (("red", 0), ("green", 2), ("blue", 4))
    }
    entry = {
        "idiom": "universal",
        "color": {"color-space": "srgb", "components": {**components, "alpha": "1.000"}},
    }
    if dark:
        entry["appearances"] = [{"appearance": "luminosity", "value": "dark"}]
    return entry


def png_chunk(kind, data):
    """PNG 每个数据块都带长度和 CRC 校验码，便于图片工具检查文件完整性。"""
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))


def icon_png():
    """绘制 1024×1024 的不透明 RGB 占位图：绿色底、浅色书页，不预裁系统圆角。"""
    size = 1024
    primary = bytes.fromhex(PALETTE["Primary"][0])
    paper = bytes.fromhex(PALETTE["Background"][0])
    rows = bytearray()
    for y in range(size):
        rows.append(0)  # PNG 的每一行以过滤类型开头，0 表示直接存储像素。
        for x in range(size):
            left_page = 244 <= x <= 489 and 270 <= y <= 728
            right_page = 534 <= x <= 779 and 270 <= y <= 728
            # 三行短横线作为书页细节；只是抽象占位图，不使用第三方素材。
            text_line = (330 <= y <= 350 or 410 <= y <= 430 or 490 <= y <= 510) and (
                284 <= x <= 449 or 574 <= x <= 739
            )
            rows.extend(paper if (left_page or right_page) and not text_line else primary)
    header = struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + png_chunk(b"IHDR", header) + png_chunk(
        b"IDAT", zlib.compress(bytes(rows), 9)
    ) + png_chunk(b"IEND", b"")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("catalog", type=Path, help="目标 Assets.xcassets 路径")
    args = parser.parse_args()
    catalog = args.catalog.resolve()
    write_json(catalog / "Contents.json", {"info": INFO})
    for name, (light, dark) in PALETTE.items():
        write_json(catalog / f"{name}.colorset" / "Contents.json", {
            "colors": [color_entry(light), color_entry(dark, dark=True)], "info": INFO,
        })
    icon = catalog / "AppIcon.appiconset"
    # Xcode 14 / iOS 16 起支持单个 1024px 通用图标，由 Xcode 生成设备所需的尺寸。
    write_json(icon / "Contents.json", {
        "images": [{"filename": "AppIcon.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}],
        "info": INFO,
    })
    (icon / "AppIcon.png").write_bytes(icon_png())
    print(f"已生成 {len(PALETTE)} 组明暗颜色与 1024px App 图标：{catalog}")


if __name__ == "__main__":
    main()
