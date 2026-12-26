## Context（背景与目标）

`main` 已核对为 `af169b9`。据报告，[iOS XCTest run 51995515716](https://github.com/alan1-rgb/english-learning-ios/actions/runs/51995515716) 手动选择 `full + shards=2`，只见 `execute (1)`。目标是查清该次 `plan` 的实际判定，使有可信基线的请求真正运行两片，并用同提交的真实测试 ID 验收。**本轮只读出计划；获准实施后，将本计划归档到 `docs/plan/2026-12-27-ci-shards-fix-plan.md`，随修复建立面向 `main` 的 PR，不自行合并。**

### 已确认的判定链

- `.github/workflows/ios-tests.yml:40–44,101–168,181–198`：`shards=2` 是请求，不是强制展开。仅显式手动 `full + 2` 会固定 `parallel_workers=1`，从同 SHA 最近 10 条成功的 `ios-tests.yml` 运行中尝试下载 `xctest-baseline/manifest-1.json`。 `execute` 消费 `fromJSON(needs.plan.outputs.matrix)`；`max-parallel: 2` 只限制并发，不会生成第二片。
- `Scripts/select_xctest_targets.py:584–636,1195–1208`：`prepare_shards()` 和 `split_full_suite()` 校验同 SHA、无过滤、工具链、唯一实际 ID 和静态类清单。仅 `plan.shards` 有效才输出 `[1,2]`，否则 `[1]`。查询失败、找不到基线、清单不合格等现在可能只看到同一句回退原因。
- `ios-tests.yml:294–301` 与 `Scripts/xctest_results.py:48–65`：成功的单机无过滤全量可以为下一次提供基线。`main` 合并提交与 PR head 不同；若该 SHA 首次跑全量，单片建基线是预期行为，不是矩阵故障。当前会话未提供可调用的有头 Playwright MCP，未读取远端 `plan` 或产物，不能将此推断写成该 run 的已证实根因。

## 实施步骤（获准后）

1. **先还原历史判定。** 仅用有头 Playwright MCP 打开上述 run，核对实际事件、输入、完整 SHA、attempt、`plan` 查找基线步骤是跳过还是执行、摘要中的基线 run ID 和 `reason`、`xctest-plan.json` 的 `head_ref` / `shards`、实际 jobs 与产物。若看不到原始 `matrix` 输出，标明是按该版代码和计划推导。只统计该次 `plan` 开始前已成功且当时能被检索的同 SHA 候选，不能把本次结束后上传的基线倒算进去。核对 #98 的 `14ee0ab` 与合并后的 `af169b9`，不跨 SHA 借用。若日志、产物或权限不足，列明证据缺口，不换联网通道、不猜测根因。
2. **修复判定不透明及已复现的问题。** 在 `.github/workflows/ios-tests.yml` 区分未请求、无候选、查找或下载失败、文件缺失与成功选取，避免 `set +e` 下复制失败仍报告命中。将候选来源和状态交给 `Scripts/select_xctest_targets.py`；复用 `scan_test_inventory()`、`all_known_test_classes()`、`split_full_suite()` 的原校验，给拒绝原因分类。`render_markdown_summary()`、计划 JSON 和 `write_github_outputs()` 共用同一矩阵判定，显示请求片数、实际矩阵、基线 run、回退原因及下一步。首次无基线明确提示“本次建立单机基线，成功后在相同 SHA 和环境再发起一次 full + 2”。
3. **按证据限定修复范围。** 若为正常冷启动，仅修正诊断和操作说明，不强制拆片。若确有合格基线被漏选或错误拒绝，先用最小样例复现，再修正对应的检索、传递或解析环节；仅在真实 ID 格式证据支持时改 `Scripts/xctest_results.py` 的 `make_manifest()`。若计划已为 `[1,2]`，转查对应 attempt 的 job 输出传递、矩阵展开及取消状态，不改基线规则。保留 PR、增量、custom、smoke 原行为及无过滤回退；不让不可信清单进入分片。新增代码配面向新手的中文注释。

## 验证与交付

1. **离线回归。** 扩展 `Scripts/test_select_xctest_targets.py:570,702`，用本地样例覆盖无基线、查询失败、损坏、错 SHA、已过滤、缺工具链、重复 ID、类清单不符和有效基线。断言 CLI 真实 `--github-output`、计划 JSON、摘要一致；回退 `[1]` 时全量参数为空，成功 `[1,2]` 时两份参数非空、互斥、并集完整。沿用 `verify_shards()` 的缺片、重漏 ID 和工具链不符失败测试。执行 `python3 -I Scripts/validate_scaffold.py .`、`python3 -I -m unittest discover -s Scripts -p 'test_select_xctest_targets.py' -v`、`git diff --check`。选择器单测在 CI 中为 `continue-on-error`，必须单独确认实际结果。
2. **明确建立 PR。** 从最新核对的 `main` 新建 `ci/fix-xctest-shards`，归档指定计划并与修复、回归测试一并提交推送，核对无重复 PR 后创建指向 `main` 的 PR。描述历史判定、变更、验收标准和待实测项。保持 PR head 不变，结果回填 PR 描述，避免为记录结果再改 SHA。
3. **用同 SHA 实测一次双片。** `Scripts/select_xctest_targets.py:56–60` 将工作流及选择器改动强制为全量；优先复用该 PR 成功的无过滤全量，先核实它对手动查找可见、清单 SHA 为实际 PR head、工具链匹配。无可用基线时才在修复分支补一次独立 `ios-tests.yml` 的 `full + shards=1`。随后在同一分支、同一 SHA、相同 runner 和 XcodeGen 来源，以 `scope=full, shards=2, parallel_workers=1` 新发起一次手动运行，不重跑旧提交。禁止触发 `ios-ipa.yml`、推 `v*` 标签、改共享 runner 或自动推广到 PR。
4. **双片验收与防空转。** 确认 `plan` 输出 `[1,2]`，`execute (1)`、`execute (2)` 均真正执行，`Scripts/run_xctest.sh:70–86` 分别读取对应过滤文件；每片非零全通过、零失败零跳过，分别上传 `xctest-results-1/2` 和 `xctest-manifest-1/2`。固定 `test` 必须实际执行 `Scripts/xctest_results.py:69–90`，核对片号、SHA、工具链、分配类和完整 ID 列表，无重漏才算通过。按结束通知或完成后一次查看，不循环轮询；若仍为 `[1]`、权限不足或失败，停止重复触发，保留具体阻塞证据。最后一次性汇总 PR 链接、历史原因及证据、基线与双片 run、每片数量与耗时、汇总结果和未验证项；不以单片绿灯或单次耗时宣称双片成功或稳定提速。

## 本次执行记录（2026-12-26）

- 历史 run 尚未核验：本会话没有有头 Playwright MCP；未改用其他联网方式，未猜测 #51995515716 的根因。
- 已加入基线查找状态分类、run ID 传递、选择器拒绝原因和矩阵诊断；回退仍为单机无过滤全量。
- 已补充 CLI 回退状态一致性回归用例；选择器单测 30 项通过。
- 双片真实 CI 验收待完成：需核验同 SHA 基线并由 GitHub dispatch 执行后检查两片产物和固定 `test`。
