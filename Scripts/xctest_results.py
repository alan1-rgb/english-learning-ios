"""核对派发计划、Xcode 无过滤枚举和真实 xcresult，任何一步不一致都停止。"""

from __future__ import annotations

from collections import Counter
import json
import os
from pathlib import Path
import re
import subprocess
import sys

BUILD = Path("build")
PREFIX = "-only-testing:EnglishLearningTests/"
TOOL_FIELDS = ("runner", "arch", "image", "image_version", "xcode", "sdk", "xcodegen", "source")


def read_json(name: str) -> dict:
    """只读取当前工作流下载或本机生成的小型 JSON，不查找历史运行。"""
    return json.loads((BUILD / name).read_text(encoding="utf-8"))


def normalize_id(raw: str) -> str:
    """只去掉已知 target 和尾部空括号；不能截取最后两段，否则会混入其他 target。"""
    # 本仓库也有一个类恰好叫 EnglishLearningTests。两段时首段是类名，只有三段才含 target。
    identifier = raw.removesuffix("()")
    if identifier.count("/") == 2:
        identifier = identifier.removeprefix("EnglishLearningTests/")
    if not re.fullmatch(r"[A-Za-z_]\w*/test\w*", identifier, re.ASCII):
        raise ValueError(f"无法识别 XCTest 测试 ID：{raw!r}")
    return identifier


def compare_ids(label: str, actual: list, expected: list) -> None:
    """先计数再比较，防止 set 去重掩盖重复执行。诊断只展示少量不同项。"""
    counts = Counter(actual)
    duplicates = sorted(key for key, count in counts.items() if count > 1)
    if not actual or duplicates or sorted(actual) != sorted(expected):
        missing = sorted(set(expected) - set(actual))[:5]
        extra = sorted(set(actual) - set(expected))[:5]
        raise ValueError(f"{label} 清单为空或不一致：缺失 {missing}，多余 {extra}，重复 {duplicates[:5]}。")


def project_ids(ids: list, classes: list) -> list:
    """枚举的是整个 scheme；增量执行只需要其中选中类的所有方法。"""
    selected = set(classes)
    return [item for item in ids if item.partition('/')[0] in selected]


def validate_plan(plan: dict, sha: str) -> None:
    """执行机和汇总机都校验计划本身，不能只相信 job 输出或只检查测试总数。"""
    scope, count = plan["scope"], plan["shard_count"]
    if not sha or plan["sha"] != sha or plan["parallel_workers"] not in ("1", "2"):
        raise ValueError("计划 SHA 或 worker 数不正确。")
    if (scope not in ("smoke", "full", "incremental", "custom") or count not in (0, 1, 2)
            or plan["matrix"] != list(range(1, count + 1)) or plan["skip_xctest"] is not (scope == "smoke")
            or (count == 0) != (scope == "smoke") or plan["requested_shards"] not in (1, 2)
            or (count == 2 and (plan["parallel_workers"] != "1" or plan["requested_shards"] != 2 or scope == "custom"))):
        raise ValueError("计划范围、跳过标志、片数或矩阵不正确。")

    args, selected = plan["only_testing_args"], plan["selected_test_classes"]
    # 缺失分片不能伪装成单机计划；只有类数不足或派发前明确记录的全量回退例外。
    if scope == "smoke" and (plan["mode"] != "auto" or not plan["changed_files"] or not plan["ignored_files"]):
        raise ValueError("跳过计划缺少可忽略的变更记录。")
    if (scope in ("full", "incremental") and plan["requested_shards"] == 2
            and plan["test_class_count"] >= 2 and count != 2):
        if not (scope == "full" and count == 1 and plan.get("fallback_reason")):
            raise ValueError("片数与请求和可执行类数不一致。")
    if scope in ("full", "smoke") and (args or selected):
        raise ValueError("全量或跳过计划不应保留增量过滤。")
    if count == 0 or (count == 1 and scope == "full"):
        # 单机无过滤是静态扫描不可靠时的保底，不能再依赖那份可疑的静态清单。
        if plan["shards"] or plan["expected_shards"] or plan["expected_ids"]:
            raise ValueError("无过滤计划不能混入分片预期。")
        return

    all_ids = plan["all_expected_ids"]
    if not all_ids or len(set(all_ids)) != len(all_ids) or any(normalize_id(i) != i for i in all_ids):
        raise ValueError("全库静态 ID 为空、重复或格式错误。")
    all_classes = sorted({item.partition('/')[0] for item in all_ids})
    classes = all_classes if scope == "full" else sorted(selected)
    if (len(plan["shards"]) != count or len(plan["expected_shards"]) != count
            or sorted(sum(plan["shards"], [])) != classes or len(classes) != len(set(classes))
            or not set(classes) <= set(all_classes)):
        raise ValueError("各片必须按整类互斥覆盖选定范围。")
    expected = project_ids(all_ids, classes)
    if scope == "incremental" and args != [PREFIX + name for name in classes]:
        raise ValueError("增量计划的参数与选定类不一致。")
    if scope == "custom":
        # 自定义条目可能是整类，也可能只选一个方法；不能按类名无条件展开。
        specs = [arg.removeprefix(PREFIX) for arg in args]
        if (any(not arg.startswith(PREFIX) for arg in args) or len(specs) != len(set(specs))
                or {spec.partition('/')[0] for spec in specs} != set(classes)
                or any(spec not in classes and spec not in all_ids for spec in specs)):
            raise ValueError("自定义过滤包含未知测试或非法参数。")
        expected = [item for item in expected if item in specs or item.partition('/')[0] in specs]
    compare_ids("计划范围", plan["expected_ids"], expected)
    for index, names in enumerate(plan["shards"]):
        compare_ids(f"第 {index + 1} 片计划", plan["expected_shards"][index], project_ids(expected, names))


def check_inputs(plan: dict, env: dict, head: str) -> Path:
    """先与实际检出比对，再逐字节比较参数（包括末尾换行，Bash read 依赖它）。"""
    validate_plan(plan, head)
    shard, count = int(env["SHARD"]), plan["shard_count"]
    if (env["TEST_SHA"] != head or env["SHARD_COUNT"] != str(count) or shard not in plan["matrix"]
            or env["PARALLEL_WORKERS"] != plan["parallel_workers"]):
        raise ValueError("检出 SHA、片号、片数或 worker 与计划不一致。")
    if count == 2:
        path = BUILD / f"only-testing-args-{shard}.txt"
        args = [PREFIX + name for name in plan["shards"][shard - 1]]
    else:
        path = BUILD / "only-testing-args.txt"
        args = plan["only_testing_args"]
    if path.read_bytes() != ''.join(arg + '\n' for arg in args).encode('utf-8'):
        raise ValueError(f"{path} 与计划过滤参数不一致。")
    return path


def enumeration_ids(data: dict, plan: dict) -> list:
    """读取 flat JSON 的唯一测试计划；拒绝错误、空结果和未知布局，不从日志猜 ID。"""
    if not isinstance(data, dict) or data.get("errors") != []:
        raise ValueError("Xcode 枚举失败或缺少 errors 数组，请检查 xctest-enumeration.json。")
    values = data.get("values")
    if not isinstance(values, list) or len(values) != 1 or not isinstance(values[0], dict):
        raise ValueError("Xcode 枚举必须返回唯一的测试计划。")

    # Xcode 16.4 的 flat 表示不按类嵌套，并不表示返回字符串数组。
    # 每个启用的方法都是一个对象，identifier 形如 EnglishLearningTests/类名/test方法()。
    suite = values[0]
    if suite.get("disabledTests") != []:
        # 本工程要求全库可执行；不能把被禁用的方法加进清单来凑齐数量，也不能悄悄忽略。
        raise ValueError("Xcode 枚举包含禁用测试或缺少 disabledTests 数组。")
    enabled = suite.get("enabledTests")
    if not isinstance(enabled, list) or not all(
            isinstance(item, dict) and isinstance(item.get("identifier"), str) for item in enabled):
        raise ValueError("Xcode flat 枚举缺少 enabledTests 数组或其中的 identifier 字符串。")
    ids = sorted(normalize_id(item["identifier"]) for item in enabled)
    compare_ids("Xcode 全库枚举", ids, plan["all_expected_ids"])
    compare_ids("Xcode 选中范围", project_ids(ids, sum(plan["shards"], [])), plan["expected_ids"])
    return ids


def test_cases(nodes: list):
    """只递归收集 xcresult 中的测试方法节点，不把 suite 算成用例。"""
    for node in nodes:
        if node.get("nodeType") == "Test Case":
            yield node
        else:
            yield from test_cases(node.get("children", []))


def make_manifest(summary: dict, tree: dict) -> dict:
    """summary 和方法树必须来自同一结果包；即使命令成功也不接受零测试或跳过。"""
    total = summary["totalTestCount"]
    if total <= 0 or summary["passedTests"] != total or summary["failedTests"] != 0 or summary["skippedTests"] != 0:
        raise ValueError("XCTest 未全部通过，或没有实际执行测试。")
    ids = []
    durations = {}
    for case in test_cases(tree["testNodes"]):
        identifier = normalize_id(case["nodeIdentifier"])
        ids.append(identifier)
        class_name = identifier.partition("/")[0]
        seconds = case.get("durationInSeconds")
        if seconds is not None:
            durations[class_name] = durations.get(class_name, 0.0) + float(seconds)
    if len(ids) != total or len(set(ids)) != total:
        raise ValueError("xcresult 的实际测试 ID 重复或与通过数不符。")
    return {"total": total, "ids": sorted(ids), "durations": durations}


def verify_shards(plan: dict, reports: list, sha: str) -> None:
    """逐片核对，不能让两个片交换测试后仅凭总数或并集相同通过。"""
    validate_plan(plan, sha)
    count = plan["shard_count"]
    if len(reports) != count:
        raise ValueError("实际报告数量与计划不符。")
    actual = []
    for index, report in enumerate(reports, start=1):
        ids, tools = report["ids"], report["tools"]
        if (report["shard"] != index or report["sha"] != sha or report["total"] != len(ids)
                or any(not tools.get(key) for key in TOOL_FIELDS) or tools != reports[0]["tools"]):
            raise ValueError(f"第 {index} 片的片号、SHA、测试数或工具链不正确。")
        if count == 2 and index == 1:
            compare_ids("片 1 无过滤枚举证据", report.get("enumerated_ids", []), plan["all_expected_ids"])
        # 唯一没有静态预期的执行方式是单机无过滤 full，仍要求报告非空且没有重复。
        expected = plan["expected_shards"][index - 1] if plan["expected_shards"] else ids
        compare_ids(f"第 {index} 片真实测试", ids, expected)
        actual.extend(ids)
    if count == 2:
        compare_ids("双片并集", actual, plan["expected_ids"])
    print(f"{count} 片共 {len(actual)} 个真实测试 ID，核验通过。")


def verify_outputs(plan: dict, env: dict) -> None:
    """输出缺失直接报错。只有显式 smoke 才能接受 execute 被跳过。"""
    validate_plan(plan, env["TEST_SHA"])
    if (env["PLAN_RESULT"] != "success" or env["EXECUTE_RESULT"] != ("skipped" if plan["skip_xctest"] else "success")
            or env["PLAN_SCOPE"] != plan["scope"] or env["PLAN_SKIP"] != json.dumps(plan["skip_xctest"])
            or env["SHARD_COUNT"] != str(plan["shard_count"]) or json.loads(env["PLAN_MATRIX"]) != plan["matrix"]
            or env["PARALLEL_WORKERS"] != plan["parallel_workers"]):
        raise ValueError("上游状态或矩阵输出与计划不一致。")


def export_manifest() -> None:
    """从真实 xcresult 生成带 SHA、片号和实际工具链的小报告。"""
    plan = read_json("xctest-plan.json")
    summary = read_json("xctest-summary.json")
    report = make_manifest(summary, read_json("xctest-tests.json"))
    report.update(sha=os.environ["TEST_SHA"], tools=read_json("xctest-tools.json"), shard=int(os.environ["SHARD"]))
    index = report["shard"]
    if plan["shard_count"] == 2 and index == 1:
        # 必须附上真实枚举，而非把静态预期抄到报告里冒充运行证据。
        report["enumerated_ids"] = enumeration_ids(read_json("xctest-enumeration.json"), plan)
    (BUILD / f"manifest-{index}.json").write_text(json.dumps(report, ensure_ascii=False, sort_keys=True), encoding="utf-8")
    text = (f"XCTest（{plan['scope']}，片 {index}）：总计 {summary['totalTestCount']}，"
            f"通过 {summary['passedTests']}，失败 {summary['failedTests']}，跳过 {summary['skippedTests']}。")
    print(text)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as output:
        output.write(text + "\n")


if __name__ == "__main__":
    if sys.argv[1:] == ["check-inputs"]:
        head = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
        # Shell 使用命令替换读取这个路径；成功时 stdout 不可夹杂诊断信息。
        print(check_inputs(read_json("xctest-plan.json"), os.environ, head))
    elif sys.argv[1:] == ["enumerate"]:
        enumeration_ids(read_json("xctest-enumeration.json"), read_json("xctest-plan.json"))
    elif sys.argv[1:] == ["export"]:
        export_manifest()
    elif sys.argv[1:] == ["verify"]:
        plan = read_json("xctest-plan.json")
        verify_outputs(plan, os.environ)
        reports = [read_json(path.name) for path in sorted(BUILD.glob("manifest-*.json"))]
        verify_shards(plan, reports, os.environ["TEST_SHA"])
    else:
        raise SystemExit("用法：xctest_results.py check-inputs|enumerate|export|verify")
