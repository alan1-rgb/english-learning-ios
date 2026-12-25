"""批量驱动 iOS Simulator 截取全页面浅/深色截图，并生成 manifest.json 与 Markdown 汇总。

本脚本运行在 macOS GitHub Runner（或本机 macOS）上，由 `.github/workflows/ios-simulator-screenshot.yml` 调用。
每个页面路由均会先终止前一个 App 进程，再以 `--debug-seed --debug-route <route>` 冷启动，
保证不同页面之间零弹窗、零滚动偏移、零状态残留；若 appearance=both，则在同一进程内
先截浅色图，再热切深色外观截取深色图，既快又稳定。
"""

import argparse
from dataclasses import dataclass
import json
from pathlib import Path
import subprocess
import sys
import time


@dataclass(frozen=True)
class RouteSpec:
    """单条页面截图路由元数据（与 App/DebugSeed/DebugSeedLaunch.swift 保持严格一致）。"""

    number: str
    route_id: str
    title: str


# 有序 35 页完整清单：01 登录页 + 34 个已登录页面/核心状态，覆盖 P1-P11 全部页面。
ROUTES: tuple[RouteSpec, ...] = (
    RouteSpec("01", "login", "登录页（未登录态）"),
    RouteSpec("02", "home", "首页（今日）"),
    RouteSpec("03", "practice-center", "练习中心"),
    RouteSpec("04", "words-center", "单词中心"),
    RouteSpec("05", "dictionary", "查词页（搜索结果态）"),
    RouteSpec("06", "dictionary-tags", "按标签浏览词库"),
    RouteSpec("07", "word-detail", "单词详情页"),
    RouteSpec("08", "chat-list", "AI 对话列表页"),
    RouteSpec("09", "chat-detail", "AI 聊天详情页"),
    RouteSpec("10", "study-flashcard", "单词学习 · 闪卡正面"),
    RouteSpec("11", "study-flashcard-back", "单词学习 · 闪卡背面评分"),
    RouteSpec("12", "study-spelling", "单词学习 · 拼写练习"),
    RouteSpec("13", "notebook", "生词本"),
    RouteSpec("14", "wordbook", "词书管理"),
    RouteSpec("15", "wordbook-words", "词书内单词列表"),
    RouteSpec("16", "speaking-tasks", "口语任务列表"),
    RouteSpec("17", "speaking-task-detail", "口语任务详情与复盘"),
    RouteSpec("18", "lessons", "我的课程"),
    RouteSpec("19", "course-lessons", "课程目录（课文列表）"),
    RouteSpec("20", "lesson-reader", "课文阅读器（阅读模式）"),
    RouteSpec("21", "lesson-listening", "课文阅读器（盲听模式）"),
    RouteSpec("22", "dictation", "逐句听写"),
    RouteSpec("23", "grammar", "语法练习列表"),
    RouteSpec("24", "grammar-detail", "语法详情与单题练习"),
    RouteSpec("25", "matching", "词汇配对（开局网格态）"),
    RouteSpec("26", "me", "我的"),
    RouteSpec("27", "learning-history", "学习历史"),
    RouteSpec("28", "statistics", "学习统计（概览）"),
    RouteSpec("29", "settings", "偏好设置"),
    RouteSpec("30", "chat-creation", "新建聊天"),
    RouteSpec("31", "dictionary-browse", "词库浏览"),
    RouteSpec("32", "notebook-word-detail", "生词详情"),
    RouteSpec("33", "notebook-practice", "生词闪卡"),
    RouteSpec("34", "speaking-task-history", "口语历史"),
    RouteSpec("35", "offline-content", "离线内容"),
)

ROUTE_MAP = {spec.route_id: spec for spec in ROUTES}
VALID_APPEARANCES = ("both", "light", "dark")


def resolve_routes(raw_routes: str) -> list[RouteSpec]:
    """解析并白名单校验用户传入的 routes 参数（支持 `all` 或逗号分隔子集）。"""
    text = raw_routes.strip()
    if not text or text.lower() == "all":
        return list(ROUTES)

    selected: list[RouteSpec] = []
    seen: set[str] = set()
    invalid: list[str] = []
    for token in text.split(","):
        route_id = token.strip()
        if not route_id:
            continue
        spec = ROUTE_MAP.get(route_id)
        if spec is None:
            invalid.append(route_id)
            continue
        if route_id not in seen:
            seen.add(route_id)
            selected.append(spec)

    if invalid:
        allowed = ", ".join(spec.route_id for spec in ROUTES)
        raise SystemExit(f"存在无效的路由名：{', '.join(invalid)}。允许值：all 或 {allowed}")
    if not selected:
        raise SystemExit("未指定任何有效路由，请传入 all 或逗号分隔的路由 ID。")
    return selected


def run_simctl(args: list[str], *, allow_failure: bool = False) -> None:
    """统一执行 xcrun simctl 子命令（不经过 shell 拼接，杜绝命令注入）。"""
    command = ["xcrun", "simctl", *args]
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode != 0 and not allow_failure:
        stderr = result.stderr.strip() or result.stdout.strip()
        raise SystemExit(f"命令执行失败：{' '.join(command)}\n{stderr}")


def capture_one_png(device_id: str, target_path: Path) -> int:
    """截取当前模拟器屏幕并校验文件非空，返回字节数。"""
    run_simctl(["io", device_id, "screenshot", str(target_path)])
    if not target_path.is_file():
        raise SystemExit(f"截图文件未生成：{target_path}")
    size_bytes = target_path.stat().st_size
    if size_bytes <= 0:
        raise SystemExit(f"截图文件为空（0 字节）：{target_path}")
    return size_bytes


def capture_route(
    *,
    device_id: str,
    bundle_id: str,
    spec: RouteSpec,
    appearance: str,
    wait_seconds: float,
    dark_wait_seconds: float,
    output_dir: Path,
) -> list[dict]:
    """针对单个页面路由执行冷启动与浅/深色截图，返回 manifest 条目列表。"""
    # 先尝试终止前一次进程；首次启动时进程未运行会返回非 0，此处允许忽略。
    run_simctl(["terminate", device_id, bundle_id], allow_failure=True)

    initial_appearance = "dark" if appearance == "dark" else "light"
    run_simctl(["ui", device_id, "appearance", initial_appearance])

    # 以调试种子模式启动 App 并直达目标页面，所有网络请求在进程内离线拦截。
    run_simctl(
        [
            "launch",
            device_id,
            bundle_id,
            "--debug-seed",
            "--debug-route",
            spec.route_id,
        ]
    )
    time.sleep(wait_seconds)

    captured: list[dict] = []

    def record(mode: str) -> None:
        filename = f"{spec.number}-{spec.route_id}-{mode}.png"
        target_path = output_dir / filename
        size_bytes = capture_one_png(device_id, target_path)
        print(f"已截图：{filename} ({size_bytes} bytes) - {spec.title} [{mode}]", flush=True)
        captured.append(
            {
                "number": spec.number,
                "route": spec.route_id,
                "title": spec.title,
                "appearance": mode,
                "filename": filename,
                "bytes": size_bytes,
            }
        )

    record(initial_appearance)

    if appearance == "both":
        # 种子模式隔离了 AppDisplayPreferences（preferredColorScheme == nil），
        # 热切系统深色外观会立即触发整棵窗口重绘，无需重启 App，节省一半耗时。
        run_simctl(["ui", device_id, "appearance", "dark"])
        time.sleep(dark_wait_seconds)
        record("dark")

    return captured


def write_summary(
    summary_path: Path,
    *,
    device_name: str,
    runtime_name: str,
    commit_sha: str,
    appearance: str,
    routes: list[RouteSpec],
    entries: list[dict],
) -> None:
    """生成 GitHub Actions Step Summary 的 Markdown 汇总表。"""
    by_route: dict[str, dict[str, str]] = {}
    for item in entries:
        by_route.setdefault(item["route"], {})[item["appearance"]] = item["filename"]

    lines = [
        "## iOS Simulator 全页面截图",
        "",
        f"- 设备：{device_name} / {runtime_name}",
        f"- 提交：`{commit_sha}`",
        f"- 外观：`{appearance}`",
        f"- 覆盖页面：{len(routes)} 页，共生成 {len(entries)} 张 PNG（离线 `#if DEBUG` 种子模式）",
        "",
        "| 序号 | 路由 | 页面名称 | 浅色截图 | 深色截图 |",
        "|---|---|---|---|---|",
    ]
    for spec in routes:
        files = by_route.get(spec.route_id, {})
        light_cell = f"`{files['light']}`" if "light" in files else "—"
        dark_cell = f"`{files['dark']}`" if "dark" in files else "—"
        lines.append(f"| {spec.number} | `{spec.route_id}` | {spec.title} | {light_cell} | {dark_cell} |")
    lines.append("")

    with summary_path.open("a", encoding="utf-8") as handle:
        handle.write("\n".join(lines))


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="批量驱动 iOS Simulator 截取全页面截图")
    parser.add_argument("--device-id", required=True, help="已启动的模拟器 UDID")
    parser.add_argument("--bundle-id", default="com.englishlearning.app", help="App Bundle Identifier")
    parser.add_argument("--device-name", default="", help="机型名称（用于 manifest 与汇总）")
    parser.add_argument("--runtime-name", default="", help="iOS Runtime 名称（用于 manifest 与汇总）")
    parser.add_argument("--commit-sha", default="", help="当前构建对应的 Git Commit SHA")
    parser.add_argument("--appearance", choices=VALID_APPEARANCES, default="both", help="浅色/深色/双外观")
    parser.add_argument("--routes", default="all", help="all 或逗号分隔的路由 ID 列表")
    parser.add_argument("--wait-seconds", type=float, default=3.0, help="每页启动后等待渲染秒数（1-60）")
    parser.add_argument("--dark-wait-seconds", type=float, default=1.5, help="热切深色外观后等待秒数")
    parser.add_argument("--output-dir", type=Path, default=Path("build/screenshots"), help="截图与 manifest 输出目录")
    parser.add_argument("--summary-path", type=Path, default=None, help="可选 GITHUB_STEP_SUMMARY 路径")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    if not (1.0 <= args.wait_seconds <= 60.0):
        raise SystemExit(f"wait-seconds 必须在 1-60 之间，收到：{args.wait_seconds}")
    if not (0.5 <= args.dark_wait_seconds <= 30.0):
        raise SystemExit(f"dark-wait-seconds 必须在 0.5-30 之间，收到：{args.dark_wait_seconds}")

    routes = resolve_routes(args.routes)
    args.output_dir.mkdir(parents=True, exist_ok=True)

    all_entries: list[dict] = []
    for spec in routes:
        entries = capture_route(
            device_id=args.device_id,
            bundle_id=args.bundle_id,
            spec=spec,
            appearance=args.appearance,
            wait_seconds=args.wait_seconds,
            dark_wait_seconds=args.dark_wait_seconds,
            output_dir=args.output_dir,
        )
        all_entries.extend(entries)

    # 最后一次截图完成后终止 App，保持模拟器状态干净。
    run_simctl(["terminate", args.device_id, args.bundle_id], allow_failure=True)

    manifest = {
        "deviceName": args.device_name,
        "runtimeName": args.runtime_name,
        "commitSha": args.commit_sha,
        "appearance": args.appearance,
        "routeCount": len(routes),
        "screenshotCount": len(all_entries),
        "screenshots": all_entries,
    }
    manifest_path = args.output_dir / "manifest.json"
    manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"已写入清单：{manifest_path}（共 {len(all_entries)} 张截图）", flush=True)

    if args.summary_path is not None:
        write_summary(
            args.summary_path,
            device_name=args.device_name,
            runtime_name=args.runtime_name,
            commit_sha=args.commit_sha,
            appearance=args.appearance,
            routes=routes,
            entries=all_entries,
        )

    return 0


if __name__ == "__main__":
    sys.exit(main())
