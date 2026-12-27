"""从 xcresult 导出真实测试清单，并严格验收静态分片结果。"""

from __future__ import annotations

import json
import os
from pathlib import Path
import sys

BUILD = Path("build")


def read_json(name: str) -> dict:
    """读取本次流水线在 build 目录生成的小型 JSON 证据。"""
    return json.loads((BUILD / name).read_text(encoding="utf-8"))


def test_cases(nodes: list):
    """只递归收集 xcresult 中的测试方法节点，不把 suite 算成用例。"""
    for node in nodes:
        if node.get("nodeType") == "Test Case":
            yield node
        else:
            yield from test_cases(node.get("children", []))


def make_manifest(summary: dict, tree: dict) -> dict:
    """拒绝零测试、失败、跳过和重复 ID，防止编译成功被误当作测试成功。"""
    total = summary["totalTestCount"]
    if total <= 0 or summary["passedTests"] != total or summary["failedTests"] or summary["skippedTests"]:
        raise ValueError("XCTest 未全部通过，或没有实际执行测试。")
    ids = []
    durations = {}
    for case in test_cases(tree["testNodes"]):
        identifier = case["nodeIdentifier"]
        if identifier.startswith("EnglishLearningTests/"):
            identifier = identifier[len("EnglishLearningTests/"):]
        if identifier.endswith("()"):
            identifier = identifier[:-2]
        if "/" not in identifier:
            raise ValueError(f"无法识别 XCTest 测试 ID：{identifier!r}")
        ids.append(identifier)
        class_name = identifier.partition("/")[0]
        seconds = case.get("durationInSeconds")
        if seconds is not None:
            durations[class_name] = durations.get(class_name, 0.0) + float(seconds)
    if len(ids) != total or len(set(ids)) != total:
        raise ValueError("xcresult 的实际测试 ID 重复或与通过数不符。")
    return {"total": total, "ids": sorted(ids), "durations": durations}


def verify_single(plan: dict, report: dict) -> None:
    """逐个比较单机过滤测试的类/方法 ID，不能用总数代替覆盖证明。"""
    expected = plan.get("expected_ids", [])
    actual = report.get("ids", [])
    if (not expected or not actual or len(actual) != len(set(actual))
            or report.get("total") != len(actual) or sorted(actual) != sorted(expected)):
        raise ValueError("单机 XCTest 实际 ID 与预期清单不符。")


def verify_shards(plan: dict, reports: list, sha: str) -> None:
    """逐片比较 ID、SHA、片号和工具链，再核对互斥完整并集，防止漏跑或重复跑。"""
    expected_shards = plan.get("expected_shards", [])
    expected_ids = plan.get("expected_ids", [])
    if (plan.get("sha") != sha or not expected_ids
            or len(reports) != len(expected_shards) or not expected_shards):
        raise ValueError("分片数量、静态清单或计划 SHA 不正确。")
    if len(expected_ids) != len(set(expected_ids)):
        raise ValueError("静态计划的预期测试 ID 重复。")
    reference_tools = reports[0].get("tools") if reports else None
    actual = []
    for index, (report, expected) in enumerate(zip(reports, expected_shards), start=1):
        ids = report.get("ids", [])
        if (report.get("shard") != index or report.get("sha") != sha
                or not reference_tools or report.get("tools") != reference_tools
                or report.get("total") != len(ids) or not ids
                or len(ids) != len(set(ids)) or sorted(ids) != sorted(expected)):
            raise ValueError(f"第 {index} 片报告不匹配：测试 ID、SHA、片号或工具链有误。")
        actual.extend(ids)
    if len(actual) != len(set(actual)) or sorted(actual) != sorted(expected_ids):
        raise ValueError("各片实际 ID 不是预期清单的互斥完整覆盖。")
    print(f"分片共 {len(actual)} 个真实测试 ID，逐项核验通过。")


def export_manifest() -> None:
    """从真实 xcresult 生成带 SHA、片号和实际工具链的小报告。"""
    plan = read_json("xctest-plan.json")
    summary = read_json("xctest-summary.json")
    report = make_manifest(summary, read_json("xctest-tests.json"))
    report.update(sha=os.environ["TEST_SHA"], tools=read_json("xctest-tools.json"), shard=int(os.environ["SHARD"]))
    index = report["shard"]
    (BUILD / f"manifest-{index}.json").write_text(json.dumps(report, ensure_ascii=False, sort_keys=True), encoding="utf-8")
    text = (f"XCTest（{plan['scope']}，片 {index}）：总计 {summary['totalTestCount']}，"
            f"通过 {summary['passedTests']}，失败 {summary['failedTests']}，跳过 {summary['skippedTests']}。")
    print(text)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as output:
        output.write(text + "\n")


if __name__ == "__main__":
    if sys.argv[1:] == ["export"]:
        export_manifest()
    elif sys.argv[1:] == ["verify"]:
        plan = read_json("xctest-plan.json")
        reports = [read_json(path.name) for path in sorted(BUILD.glob("manifest-*.json"))]
        if plan.get("shard_count", len(reports)) == 1:
            if len(reports) != 1:
                raise ValueError("单片计划缺少唯一结果清单。")
            report = reports[0]
            if report.get("sha") != os.environ["TEST_SHA"]:
                raise ValueError("单片结果清单的 SHA 与计划不一致。")
            verify_single(plan, report)
            print(f"单片共 {len(report['ids'])} 个真实测试 ID，逐项核验通过。")
        else:
            verify_shards(plan, reports, os.environ["TEST_SHA"])
    else:
        raise SystemExit("用法：xctest_results.py export|verify")
