#!/bin/bash
# 每个 Actions 步骤单独启动一次脚本。SECONDS 是 Bash 的计时器，失败退出时也写出已花的时间。
set -eo pipefail
stage=$1
SECONDS=0
trap 'printf -- "- %s：%s 秒\n" "$stage" "$SECONDS" >> "$GITHUB_STEP_SUMMARY"' EXIT

install_xcodegen() {
  # Homebrew 只供手动对照和回滚。下载或校验失败时绝不能自动改装其他版本。
  if [ "$XCODEGEN_SOURCE" = brew ]; then
    HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 brew install xcodegen
    return
  fi
  local version=2.49.1
  local digest=85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b
  local archive_dir tool_dir
  archive_dir=$(mktemp -d "$RUNNER_TEMP/xcodegen-download.XXXXXX")
  tool_dir=$(mktemp -d "$RUNNER_TEMP/xcodegen-tool.XXXXXX")
  curl --fail --location --silent --show-error --retry 3 \
    "https://github.com/yonaskolb/XcodeGen/releases/download/$version/xcodegen.zip" \
    --output "$archive_dir/xcodegen.zip"
  printf '%s  %s\n' "$digest" "$archive_dir/xcodegen.zip" | shasum -a 256 -c -
  # 上游通用二进制同时支持 Intel 和 Apple Silicon。完整解压，保留相邻的 share 设置模板。
  unzip -q "$archive_dir/xcodegen.zip" -d "$tool_dir"
  test -d "$tool_dir/xcodegen/share/xcodegen/SettingPresets"
  test -x "$tool_dir/xcodegen/bin/xcodegen"
  lipo "$tool_dir/xcodegen/bin/xcodegen" -verify_arch x86_64 arm64
  "$tool_dir/xcodegen/bin/xcodegen" --version | grep -F "$version"
  printf '%s\n' "$tool_dir/xcodegen/bin" >> "$GITHUB_PATH"
}

record_tools() {
  # 在独立步骤探测版本，避免把 Xcode 首次启动的耗时误算为下载或工程生成。
  python3 -I - <<'PY'
import json
import os
import platform
import subprocess
from pathlib import Path


def version(*args):
    return subprocess.check_output(args, text=True).strip().replace('\n', ' ')


tools = {
    'runner': os.environ['RUNNER_LABEL'], 'arch': platform.machine(),
    'image': os.environ.get('ImageOS'), 'image_version': os.environ.get('ImageVersion'),
    'xcode': version('xcodebuild', '-version'),
    'sdk': version('xcrun', '--sdk', 'iphonesimulator', '--show-sdk-version'),
    'xcodegen': version('xcodegen', '--version'), 'source': os.environ['XCODEGEN_SOURCE'],
}
Path('build/xctest-tools.json').write_text(json.dumps(tools))
with open(os.environ['GITHUB_STEP_SUMMARY'], 'a') as output:
    output.write(f"SHA `{os.environ['TEST_SHA']}`，环境 `{json.dumps(tools)}`\n\n")
PY
}

# 两次命令共用同一工程、scheme、模拟器和 DerivedData。第二次必须真正执行用例并产出结果包。
run_suite() {
  local args_file=build/only-testing-args.txt
  local common=(
    -project EnglishLearning.xcodeproj -scheme EnglishLearning -configuration Debug
    -destination "$TEST_DESTINATION" -derivedDataPath "$PWD/build/TestDerivedData"
  )
  if [ "$stage" = build-for-testing ]; then
    xcodebuild build-for-testing "${common[@]}" -showBuildTimingSummary
    return
  fi
  if [ "$SHARDED" = true ]; then
    args_file="build/only-testing-args-$SHARD.txt"
    # 两片不能读取空参数，也不能在单机再并发，避免重复跑全量或混入第二个实验因素。
    test "$PARALLEL_WORKERS" = 1
    grep -q '^\-only-testing:EnglishLearningTests/.' "$args_file"
  fi
  test -f "$args_file"
  if [ "$PARALLEL_WORKERS" = 2 ]; then
    common+=(-parallel-testing-enabled YES -parallel-testing-worker-count 2)
  else
    common+=(-parallel-testing-enabled NO)
  fi
  # macOS 默认 Bash 3.2 没有 mapfile。按行读入数组，避免 shell 重新解释参数中的字符。
  while IFS= read -r arg; do
    if [ -n "$arg" ]; then common+=("$arg"); fi
  done < "$args_file"
  xcodebuild test-without-building "${common[@]}" -resultBundlePath "$PWD/build/XCTest.xcresult"
}

case "$stage" in
  install) install_xcodegen ;;
  versions) record_tools ;;
  generate) xcodegen generate --spec project.yml ;;
  build-for-testing|test-without-building) run_suite ;;
  results)
    # summary 给出通过/失败/跳过数，tests 给出每个方法的真实 ID，二者都来自同一个结果包。
    xcrun xcresulttool get test-results summary --path build/XCTest.xcresult > build/xctest-summary.json
    xcrun xcresulttool get test-results tests --path build/XCTest.xcresult > build/xctest-tests.json
    python3 -I Scripts/xctest_results.py export
    ;;
  *) exit 2 ;;
esac
