"""从真实的 xcresult 导出小清单，供下一次手动分片和 Linux 汇总使用。"""

from __future__ import annotations

import json
import os
from pathlib import Path
import sys


BUILD = Path("build")


def read_json(name: str) -> dict:
    return json.loads((BUILD / name).read_text(encoding="utf-8"))


def test_cases(nodes: list):
    """结果树包含测试计划、target、类和方法，只取方法节点，不能把子步骤也算成用例。"""
    for node in nodes:
        if node["nodeType"] == "Test Case":
            yield node
        else:
            yield from test_cases(node.get("children", []))


def make_manifest(summary: dict, tree: dict) -> dict:
    # 不把 xcodebuild 退出码当成唯一证据：没运行、失败、跳过或仅部分通过均不合格。
    total = summary["totalTestCount"]
    if total <= 0 or summary["passedTests"] != total or summary["failedTests"] or summary["skippedTests"]:
        raise ValueError("XCTest 未全部通过。")

    ids = []
    durations = {}
    for case in test_cases(tree["testNodes"]):
        # nodeIdentifier 是稳定的 类/方法 ID，不能只用展示名：不同类可能有同名方法。
        identifier = case["nodeIdentifier"].removeprefix("EnglishLearningTests/")
        ids.append(identifier)
        name = identifier.partition("/")[0]
        seconds = case.get("durationInSeconds")
        if seconds is not None:
            durations[name] = durations.get(name, 0.0) + float(seconds)
    if len(ids) != total or len(set(ids)) != total or not all(ids):
        raise ValueError("xcresult 的实际测试 ID 重复或与通过数不符。")
    return {"total": total, "ids": sorted(ids), "durations": durations}


def export_manifest() -> None:
    plan = read_json("xctest-plan.json")
    summary = read_json("xctest-summary.json")
    index = int(os.environ["SHARD"])
    sharded = bool(plan.get("shards"))
    # 记录实际使用的环境，不把用户输入的 runner 标签当成实际 CPU 架构或 Xcode 版本。
    tools = read_json("xctest-tools.json")
    counts = (
        f"XCTest（{plan['scope']}，片 {index}，并发 {plan['parallel_workers']}）："
        f"总计 {summary['totalTestCount']}，通过 {summary['passedTests']}，"
        f"失败 {summary['failedTests']}，跳过 {summary['skippedTests']}。"
    )
    print(counts)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as output:
        output.write(counts + "\n")
    report = make_manifest(summary, read_json("xctest-tests.json"))
    report.update(sha=os.environ["TEST_SHA"], tools=tools, shard=index,
                  unfiltered=plan["scope"] == "full" and not sharded and not plan["only_testing_args"])
    (BUILD / f"manifest-{index}.json").write_text(json.dumps(report), encoding="utf-8")


def verify_shards(plan: dict, reports: list, sha: str) -> None:
    """逐片核对真实 ID；两片总数恰好相同并不能排除一片漏测、另一片重测。"""
    if len(reports) != 2 or len(plan["shards"]) != 2 or plan["head_ref"] != sha:
        raise ValueError("缺少分片或计划提交不匹配。")
    expected = plan["baseline_ids"]
    if not expected or len(set(expected)) != len(expected):
        raise ValueError("全量基线为空或存在重复 ID。")
    actual = []
    for index, report in enumerate(reports, start=1):
        if (report["shard"] != index or report["sha"] != sha
                or report["tools"] != reports[0]["tools"]
                or report["tools"] != plan["baseline_tools"]):
            raise ValueError("分片编号、提交或与全量基线相比的工具链不一致。")
        ids = report["ids"]
        classes = {identifier.partition("/")[0] for identifier in ids}
        if not ids or len(ids) != report["total"] or classes != set(plan["shards"][index - 1]):
            raise ValueError(f"第 {index} 片未按计划执行。")
        actual.extend(ids)
    # 排序后比较列表而非集合，重复出现的 ID 也会导致失败。
    if sorted(actual) != sorted(expected):
        raise ValueError("两片实际测试 ID 与同 SHA 无过滤全量不一致。")
    print(f"两片共 {len(actual)} 个测试 ID，逐项核对一致。")


if __name__ == "__main__":
    if sys.argv[1:] == ["export"]:
        export_manifest()
    elif sys.argv[1:] == ["verify"]:
        # 只下载小清单，不下载两份体积很大的 xcresult；文件缺失会直接报错退出。
        verify_shards(read_json("xctest-plan.json"),
                      [read_json(f"manifest-{index}.json") for index in (1, 2)], os.environ["TEST_SHA"])
    else:
        raise SystemExit("用法：xctest_results.py export|verify")
