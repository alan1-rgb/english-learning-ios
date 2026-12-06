"""从未签名 IPA 读取真实元数据，生成发布到同一 GitHub Release 的 SideStore source。"""

import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import plistlib
import re
from urllib.parse import quote
import zipfile


def require(condition, message):
    """使用明确异常阻止发布不一致的元数据，不依赖可被 Python -O 禁用的 assert。"""
    if not condition:
        raise ValueError(message)


def make_source(ipa, repository, tag):
    # repository 和 tag 既影响版本也影响公开 URL，先限制格式，再分别编码 URL 的路径段。
    require(re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repository), "仓库必须为 owner/repo")
    require(re.fullmatch(r"v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)", tag),
            "发布 tag 必须为 v主版本.次版本.修订版本")
    require(ipa.name == "unsigned.ipa", "IPA 文件名必须为 unsigned.ipa，与 Release 资产名保持一致")
    with zipfile.ZipFile(ipa) as archive:
        # 只读取主 App 的 Info.plist，不会把扩展或 Framework 的 plist 误认成主应用。
        names = archive.namelist()
        plists = [name for name in names if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", name)]
        require(len(plists) == 1, "IPA 必须恰好包含一个 Payload/*.app/Info.plist")
        require(archive.testzip() is None, "IPA ZIP 内容校验失败")
        require(not any("_CodeSignature" in name.split("/") or
                        name.endswith("embedded.mobileprovision") for name in names),
                "IPA 不得包含代码签名目录或 provisioning profile")
        info = plistlib.loads(archive.read(plists[0]))
        require("iPhoneOS" in info.get("CFBundleSupportedPlatforms", []), "必须使用 iPhoneOS 真机归档")
        executable = info.get("CFBundleExecutable", "")
        require(isinstance(executable, str) and executable and "/" not in executable,
                "Info.plist 缺少有效的主程序名称")
        binary = plists[0].removesuffix("Info.plist") + executable
        require(binary in names and archive.getinfo(binary).file_size > 0, "IPA 缺少非空的主程序文件")

    # 从已打包的 plist 取值，而不是重新解析 project.yml；这样能覆盖 xcodebuild 的版本覆盖参数。
    for key in ("CFBundleIdentifier", "CFBundleShortVersionString", "CFBundleVersion", "MinimumOSVersion"):
        require(isinstance(info.get(key), str) and info[key], f"Info.plist 缺少字符串字段：{key}")
    version = info["CFBundleShortVersionString"]
    require(version == tag[1:], f"IPA 版本 {version} 与 tag {tag} 不一致")
    app_name = info.get("CFBundleDisplayName") or info.get("CFBundleName")
    require(isinstance(app_name, str) and app_name, "Info.plist 缺少应用名称")

    repository_url = "https://github.com/" + "/".join(quote(part, safe="") for part in repository.split("/"))
    asset_url = f"{repository_url}/releases/download/{quote(tag, safe='')}"
    download_url = f"{asset_url}/unsigned.ipa"
    icon_url = f"{asset_url}/icon.png"
    date = datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")
    size = ipa.stat().st_size
    description = "英语学习 iPhone 应用，包含登录、学习、课文、对话和词典入口。"
    release_description = f"{tag} 未签名构建；请通过 SideStore 使用自己的 Apple ID 签名并定期续签。"
    return {
        "name": "英语学习 · SideStore",
        "identifier": f"com.github.{repository.replace('/', '.').lower()}.sidestore",
        "subtitle": "英语学习 iOS 未签名发行版",
        "description": "由本仓库 GitHub Actions 构建，签名仅在用户设备端完成。",
        "website": repository_url,
        "iconURL": icon_url,
        "sourceURL": f"{repository_url}/releases/latest/download/apps.json",
        "apps": [{
            "name": app_name,
            "bundleIdentifier": info["CFBundleIdentifier"],
            "developerName": repository.split("/")[0],
            "localizedDescription": description,
            "iconURL": icon_url,
            "tintColor": "245C43",
            "versions": [{
                "version": version,
                "buildVersion": info["CFBundleVersion"],
                "date": date,
                "localizedDescription": release_description,
                "downloadURL": download_url,
                "size": size,
                "minOSVersion": info["MinimumOSVersion"],
            }],
            # 同时保留旧版 source 客户端使用的扁平字段；它们与 versions 引用相同的真实值。
            "version": version,
            "versionDate": date,
            "versionDescription": release_description,
            "downloadURL": download_url,
            "size": size,
            "minOSVersion": info["MinimumOSVersion"],
        }],
        "news": [],
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ipa", required=True, type=Path, help="要发布的 unsigned.ipa")
    parser.add_argument("--repository", required=True, help="GitHub 仓库 owner/repo")
    parser.add_argument("--tag", required=True, help="与 IPA 版本一致的 vX.Y.Z tag")
    parser.add_argument("--output", required=True, type=Path, help="生成的 apps.json 路径")
    args = parser.parse_args()
    source = make_source(args.ipa, args.repository, args.tag)
    # 创建新文件而非覆盖已有 source；发布失败后重跑应使用干净的构建目录。
    with args.output.open("x", encoding="utf-8") as output:
        json.dump(source, output, ensure_ascii=False, indent=2)
        output.write("\n")
    print(f"已生成 SideStore source：{args.output}")


if __name__ == "__main__":
    main()
