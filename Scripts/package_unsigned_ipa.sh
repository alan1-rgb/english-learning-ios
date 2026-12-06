#!/bin/bash
# 将 Xcode archive 中的真机 App 装入 Payload 目录，再压缩成 SideStore 可重新签名的 IPA。
# 不使用 xcodebuild -exportArchive：常规导出流程会要求签名配置，本流程明确不提供证书。
set -euo pipefail

if [[ $# -ne 2 ]]; then
  printf '%s\n' '用法：bash Scripts/package_unsigned_ipa.sh <archive 路径> <输出目录>' >&2
  exit 1
fi

archive="$1"
output="$2"
shopt -s nullglob
apps=("$archive"/Products/Applications/*.app)
if [[ ${#apps[@]} -ne 1 || ! -d "${apps[0]}" ]]; then
  printf '%s\n' '归档必须恰好包含一个主 App，请检查 archive 路径和 Scheme。' >&2
  exit 1
fi
app="${apps[0]}"

# 防止把已签名或带有个人 provisioning profile 的归档误当成未签名产物发布。
if [[ -e "$app/embedded.mobileprovision" || -d "$app/_CodeSignature" ]]; then
  printf '%s\n' 'App 含签名资料，拒绝打包；请使用 CODE_SIGNING_ALLOWED=NO 重新归档。' >&2
  exit 1
fi
if /usr/bin/codesign -d "$app" >/dev/null 2>&1; then
  printf '%s\n' 'App 已有代码签名，拒绝作为 unsigned.ipa 发布。' >&2
  exit 1
fi

mkdir -p "$output"
output="$(cd "$output" && pwd)"
ipa="$output/unsigned.ipa"
# 不覆盖旧文件，避免 ZIP 更新模式把上次构建残留的内容混入本次发布。
if [[ -e "$ipa" ]]; then
  printf '%s\n' "输出文件已存在，请改用空目录：$ipa" >&2
  exit 1
fi

# 临时目录只用于这次打包，退出时只清理 mktemp 创建的目录，不删除用户传入的归档。
staging="$(mktemp -d "$output/.ipa-payload.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
mkdir "$staging/Payload"
/usr/bin/ditto "$app" "$staging/Payload/$(basename "$app")"
# --keepParent 保留 IPA 必需的顶层 Payload；禁用 Mac 资源叉与扩展属性，避免无关元数据。
/usr/bin/ditto -c -k --keepParent --norsrc --noextattr "$staging/Payload" "$ipa"
/usr/bin/unzip -tq "$ipa"
printf '已生成未签名 IPA：%s\n' "$ipa"
