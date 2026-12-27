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

prepare_simulator() {
  # 新建设备只在本机使用；按当前 SDK 选系统，并核对 scheme 真正接受它。
  xcodebuild -runFirstLaunch
  xcrun simctl list --json > build/simulators.json
  SIMULATOR_ID=$(python3 -I - <<'PY'
import json
import sys
from pathlib import Path
import subprocess

inventory = json.loads(Path("build/simulators.json").read_text())

# simctl 用三个版本分量编码兼容范围，例如 iOS 18.5.0 对应 0x120500。
# 从本机清单选择兼容的 runtime 和 iPhone 类型，不依赖某个预设设备已经存在。
def version_number(version):
    parts = [int(part) for part in version.split(".")]
    major, minor, patch = (parts + [0, 0])[:3]
    return (major << 16) | (minor << 8) | patch

# 镜像可能同时安装多代 Xcode 的 runtime，选与当前 Simulator SDK 一致的版本。
sdk = subprocess.check_output([
    "xcrun", "--sdk", "iphonesimulator", "--show-sdk-version",
], text=True).strip()
runtimes = [item for item in inventory["runtimes"]
            if item["isAvailable"] and ".iOS-" in item["identifier"]
            and version_number(item["version"]) == version_number(sdk)]
for runtime in runtimes:
    version = version_number(runtime["version"])
    devices = [item for item in inventory["devicetypes"]
               if item["name"].startswith("iPhone")
               and item["minRuntimeVersion"] <= version <= item["maxRuntimeVersion"]]
    if devices:
        device = devices[-1]
        print(f"创建测试设备：{device['name']} / {runtime['name']}", file=sys.stderr)
        # 新设备没有历史登录信息，避免测试宿主恢复旧账号后访问真实后端。
        device_id = subprocess.check_output([
            "xcrun", "simctl", "create", "CI XCTest iPhone",
            device["identifier"], runtime["identifier"],
        ], text=True).strip()
        print(device_id)
        break
else:
    raise SystemExit("没有兼容的 iOS runtime 和 iPhone 类型，不能执行 XCTest。")
PY
  )
  export SIMULATOR_ID
  xcodebuild -showdestinations -project EnglishLearning.xcodeproj \
    -scheme EnglishLearning | tee build/test-destinations.txt
  python3 -I - <<'PY'
import os
from pathlib import Path
import re

# 只接受刚创建的干净 iPhone 出现在“可用”列表中，排除占位项及不可用设备。
# 将核对过的 UUID 传给测试步骤，不猜测或固定某个设备名、系统版本。
listing = Path("build/test-destinations.txt").read_text()
available = listing.partition("Available destinations for")[2].split("Ineligible destinations", 1)[0]
for line in available.splitlines():
    device = re.search(r"\bid:([0-9A-Fa-f-]{36})\s*,", line)
    if ("platform:iOS Simulator," in line and device
            and device.group(1) == os.environ["SIMULATOR_ID"] and "error:" not in line):
        destination = f"platform=iOS Simulator,id={device.group(1)}"
        print(f"本次 XCTest 目的地：{line.strip()}")
        with open(os.environ["GITHUB_OUTPUT"], "a") as output:
            output.write(f"destination={destination}\n")
        break
else:
    raise SystemExit("当前 scheme 没有可用的 iPhone Simulator，不能跳过 XCTest。")
PY
}

# 枚举与执行共用同一工程、Debug 构建和模拟器；枚举先于过滤，不能自己证明自己。
run_suite() {
  local args_file
  local common=(
    -project EnglishLearning.xcodeproj -scheme EnglishLearning -configuration Debug
    -destination "${TEST_DESTINATION:?缺少已核对的模拟器}" -derivedDataPath "$PWD/build/TestDerivedData"
  )
  case "$stage" in
    build-for-testing)
      xcodebuild build-for-testing "${common[@]}" -showBuildTimingSummary 2>&1 | tee build/xctest-build.log
      return ;;
    enumerate)
      test "$SHARD_COUNT:$SHARD:$PARALLEL_WORKERS" = 2:1:1
      xcodebuild test-without-building "${common[@]}" -parallel-testing-enabled NO \
        -enumerate-tests -test-enumeration-style flat -test-enumeration-format json \
        -test-enumeration-output-path "$PWD/build/xctest-enumeration.json"
      python3 -I Scripts/xctest_results.py enumerate
      return ;;
  esac
  # 与安装前同样的检查，同时返回本片必须使用的参数文件路径。
  args_file=$(python3 -I Scripts/xctest_results.py check-inputs)
  if [ "$PARALLEL_WORKERS" = 2 ]; then
    common+=(-parallel-testing-enabled YES -parallel-testing-worker-count 2)
  else
    common+=(-parallel-testing-enabled NO)
  fi
  # macOS 默认 Bash 3.2 没有 mapfile。按行读入数组，避免 shell 重新解释参数中的字符。
  while IFS= read -r arg; do
    if [ -n "$arg" ]; then common+=("$arg"); fi
  done < "$args_file"
  xcodebuild test-without-building "${common[@]}" -resultBundlePath "$PWD/build/XCTest.xcresult" 2>&1 | tee build/xctest-run.log
}

case "$stage" in
  check-inputs) python3 -I Scripts/xctest_results.py check-inputs ;;
  simulator) prepare_simulator ;;
  install) install_xcodegen ;;
  versions) record_tools ;;
  generate) xcodegen generate --spec project.yml ;;
  build-for-testing|enumerate|test-without-building) run_suite ;;
  results)
    # summary 给出通过/失败/跳过数，tests 给出每个方法的真实 ID，二者都来自同一个结果包。
    xcrun xcresulttool get test-results summary --path build/XCTest.xcresult > build/xctest-summary.json
    xcrun xcresulttool get test-results tests --path build/XCTest.xcresult > build/xctest-tests.json
    python3 -I Scripts/xctest_results.py export
    ;;
  *) exit 2 ;;
esac
