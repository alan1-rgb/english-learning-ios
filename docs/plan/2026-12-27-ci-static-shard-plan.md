# XCTest 静态清单双片计划

## Context（背景与交付）

**归档日期：2026-12-27｜基线：`main` · `7eaab81`（#100）**

现有双片只用于手动 `full`，且先要同 SHA 的无过滤全量产物。新提交缺少基线，第一次仍要跑单机。改为**从本次检出的源码生成静态方法清单，按类分到两台 macOS runner**。PR 保留增量选测，在选定范围内默认双片；IPA 只拆全量测试，验收通过后归档一次。无需先跑全量、查历史 artifact 或再触发工作流。

本次获准后**仅新增 `docs/plan/2026-12-27-ci-static-shard-plan.md`**，核对内容、空白与 `git status --short`。下文是后续实施计划，取代旧提速计划的分片部分，不是执行授权。不修改 CI、产品或测试，不提交、推送、触发 Actions、创建 tag 或发布。依据本地源码制定，未实跑 XCTest，不承诺提速比例。

## 一、先定范围，再定片数

| 入口 | 范围和执行方式 |
|---|---|
| PR 纯文档或剩余白名单工具 | Linux 静态检查必须通过；只有 `smoke + skip_xctest=true` 才跳过 macOS，实际 0 片。 |
| PR 增量 | 仅分 `selected_test_classes`。至少两类默认 2 片；仅一类只开 1 片，保留过滤，不凑数。 |
| PR 全量 | `mode=auto` 最终为 `scope=full` 也默认 2 片。保留 Core、App、资源、工程与 CI、未知路径、异常或空 diff、选中比例 ≥65% 等全量保护。 |
| 独立 XCTest 手动入口 | 保留默认单机无过滤 `full` 作为对照，显式 `full + shards=2` 改走静态双片。手动 `incremental`、`custom` 保持单机及原过滤语义。 |
| IPA 手动或 `v*` tag | 固定 `full`，默认 2 片；不读 PR diff、不允许 smoke。仅测试并行，归档、打包和发布均不进入矩阵。 |

**双片是两个 job，各 1 个 worker、1 台干净模拟器**，禁止叠加单机双 worker。保留 `max-parallel: 2`、`fail-fast: false` 和有限超时；不增加 `push: main`、定时任务、跨机 DerivedData 或第三个全量测试 job。

## 二、共用一份静态计划

1. **范围与分片解耦。** 在 `Scripts/select_xctest_targets.py` 保留 `build_test_plan()` 的选测规则，改造 `prepare_shards()`、`split_full_suite()` 和 `write_github_outputs()`。用 `--shards 1|2` 替代 `--shard-baseline`，根据最终 `scope` 和请求片数决定矩阵，不再要求 `mode=full`。`full` 原有空选中列表意为无过滤，分片时必须从整个 inventory 展开，不能当作零用例。`smoke` 必须能证明所有变更路径均可忽略，不能仅凭存在一个文档文件且未选中类就跳过。
2. **按当前源码生成，不手填常量。** `project.yml:65–89` 的 Debug scheme 只有 `EnglishLearningTests`。本地粗计 `Tests/` 153 个 Swift 文件，141 个含直接测试类，157 个类、1,315 个方法声明；只作回归线索，不是运行证据。复用 `strip_swift_comments()`、`scan_test_inventory()` 和 `all_known_test_classes()`，补充字符串屏蔽、类体边界与无参 `test…` 实例方法识别，支持属性、`async throws`、`#if DEBUG` 和一文件多类（如 `LessonsTests.swift`）。保留辅助文件，不把注释、字符串、局部函数当测试。去重前查重；声明归属不明、发现不支持的测试形式、类无方法或清单为空时，不得生成部分过滤集。
3. **确定性分配。** 按静态方法数降序、类名升序，将整类放入累计方法数较少的片，平局选片 1。两片的类和方法 ID 都必须非空、互斥、并集等于本次范围。`xctest-plan.json` 记录实际检出的 SHA、范围及原因、请求与实际片数、全库和范围预期 ID、各片类名/ID/估重及回退原因。输出显式 `shard_count` 与矩阵，替代比较 JSON 文本 `'[1,2]'`。实际片数为 1、2 时矩阵分别为 `[1]`、`[1,2]`；smoke 记 0，执行 job 在矩阵展开前由 `if` 跳过。汇总必须核对片数、矩阵和计划相符，不能因输出缺失而跳过验证。沿用 `only-testing-args-{1,2}.txt`，每行一个 `-only-testing:EnglishLearningTests/<类名>`；单机沿用原参数文件。摘要区分估重与真实耗时。
4. **回退有界。** 仅在派发前，静态清单无法可靠生成时，明确记录原因，PR 和 IPA 都改为一次单机、无过滤 `full`，清空增量过滤并更新全部输出。不能把脚本异常、门禁失败或损坏产物当作正常回退。派发后缺片、过滤错误、零测试或结果不一致直接失败，不重试、不再补跑全量。

## 三、阻止空跑、漏跑和重复跑

- **执行前检查。** `Scripts/run_xctest.sh` 复用已校验的 XcodeGen、`record_tools()`、`run_suite()` 和分步计时。下载计划后、安装工具前，核对 `git rev-parse HEAD`、计划 SHA、片号、worker 及整个参数文件与该片预期逐行一致，不再只 `grep` 命中一行。禁止空文件、错误 target、额外参数或退读全量参数。只有明确的单机无过滤全量允许空过滤。共用模拟器准备逻辑，保留 IPA 的 SDK/runtime 匹配及 `-showdestinations` 可用 UUID 检查。
- **防止静态扫描自己证明自己。** 先在目标 Xcode 上验证 `test-without-building -enumerate-tests` 的可用性和 JSON 格式。双片时由片 1 在 `build-for-testing` 后，使用同一构建、同一 destination、不带过滤参数枚举一次，不执行第三套测试；核对全库 ID，再按所选类投影核对范围。枚举不参与分配，不是历史基线，更不能代替真实测试。枚举缺失、解析失败或不一致即阻断；未验证兼容的工具链先用显式单机全量，不静默放行。两片各自都必须真正运行带本片参数的 `test-without-building`。
- **用结果逐项验收。** 扩展 `Scripts/xctest_results.py` 的 `make_manifest()`、`export_manifest()`、`verify_shards()`。用真实样本统一静态、枚举、`.xcresult` 的 `类/方法` 标识，只规范已确认的 target 前缀及末尾 `()` 等格式差异，拒绝歧义和归一化碰撞。要求命令成功、结果包可读、`total = passed > 0`、失败和跳过均为 0、实际 ID 唯一且数量相符。单机增量按所选类校验；手动 `custom` 按 `parse_custom_only_testing()` 的原始过滤粒度校验，指定 `类/方法` 不扩为整类，未知方法报错，不擅自改跑全量。单机无过滤不依赖疑似失真的清单。
- **汇总只读小产物。** 同一次运行独立保存 `xctest-plan`、`xctest-manifest-1/2` 和 `xctest-results-1/2`，失败仍尽量留存日志及 `.xcresult`，单机沿用 `xctest-results`。校验恰好两份对应片号的报告、片 1 枚举证据、相同 SHA 和两片实际工具链（runner、架构、镜像、Xcode、SDK、XcodeGen）。以 `expected_ids` 和各片预期取代 `baseline_ids/tools`；逐片对比排序后的实际 ID 列表，再核对互斥和并集，输出缺失、多余、重复样例。相同总数不能抵消错片或漏测。

## 四、接入两个入口

### PR：`.github/workflows/ios-tests.yml`

- 保留 `plan → execute → test` 和新提交取消旧 PR 运行。移除历史 `gh run list/download`、基线专用权限 `actions: read` 和旧提示。Linux `plan` 继续静态校验，先修复选择器单测中可能存在的旧断言，再移除 `continue-on-error: true`，同步更新 `Scripts/test_select_xctest_targets.py:138–150` 反向守卫。将已参与 XCTest 的 `ios-ipa.yml` 从 `IGNORED_FILES` 移至 `FORCE_FULL_FILES`；它的 PR 只跑独立 XCTest，不会触发 IPA。
- 所有 job 统一使用 `github.event.pull_request.head.sha || github.sha`，包括当前误用 `github.sha` 的汇总检出及 `TEST_SHA`。增量双片也上传清单，不再受 `scope == 'full'` 限制。保留固定检查名 `test`、`needs: [plan, execute]` 和 `always()`：计划必须成功，仅明确 smoke 且执行为 skipped 可放行；其余必须执行成功且通过相应核验，取消、缺输出和异常跳过不能变绿。

### IPA：`.github/workflows/ios-ipa.yml`

- 拆为 Linux `plan`（先校验版本、生成强制全量计划）→ macOS `execute`（默认双片）→ Linux `verify`（检查上游与全量覆盖）→ 单个 macOS `build` → 原 `release`。与 PR 复用脚本，不用 `workflow_dispatch` 串联两条工作流。全部检出固定 `github.sha`，不改共享 `MACOS_RUNNER`，保留 PR `macos-15-intel`、IPA `macos-26` 的各自兜底及手动选择。
- `build` 仅在 `verify` 成功后启动。保留 macOS 上的 `test_distribution.py`（含 `ditto`）、重新准备工程、一次真机 Release archive、一次打包和 `unsigned-ipa` 上传；删除旧 job 内串行全量 XCTest，不共享模拟器构建目录。计入额外一次 macOS 排队和工程生成成本。
- 保留 `workflow_dispatch` 和 `push: v*`、严格 `vX.Y.Z` 校验、同 ref 串行且不取消、版本号和 run number、未签名配置。手动选择 tag 也只上传 artifact；仅 tag push 生成 SideStore 资产并发布，只有 `release` 具备 `contents: write`。任何测试或汇总失败均不得归档或发布。

## 五、验证、上线和停止条件

1. **本次只归档。** 核对指定路径此前不存在、标题日期和基线正确、无尾随空白，`git status --short` 只有该文档。无需为归档运行 CI。
2. **后续先离线。** 在 `Scripts/test_select_xctest_targets.py` 覆盖纯文档 0 片、`ChatAudioDurationTests` 单类 1 片、Lessons 增量 2 片、Core 与 IPA 全量 2 片、无历史产物、单机回退、确定性及多类/条件编译。注入空参数、两片都跑全量、等数量换 ID、缺片、重复、跳过、错 SHA/工具链、枚举遗漏及上游失败，断言门禁拒绝。检查两个工作流依赖、固定检查名、发布条件和权限。同步 `README.md` 入口、产物与回滚说明；新增代码配中文注释解释防误跑原因。

   ```bash
   python3 -I Scripts/validate_scaffold.py .
   python3 -I -m unittest discover -s Scripts -p 'test_select_xctest_targets.py' -v
   python3 -I -m unittest discover -s Scripts -p 'test_distribution.py' -v
   bash -n Scripts/run_xctest.sh
   actionlint .github/workflows/ios-tests.yml .github/workflows/ios-ipa.yml
   git diff --check
   ```

3. **另行授权后在线验证。** 先以一组同 SHA、同工具链的单机无过滤与静态双片验证枚举和真实 ID 零差异，这是上线验收而非每个 SHA 的前置条件。随后用真实 PR 验证默认矩阵及 `test`，优先复用已有运行。IPA 另获授权后只手动选分支，确认测试先于唯一 archive、产物正确且无 Release；tag 路径做静态检查，不为验证推 tag。
4. **防空转与回滚。** 不循环轮询、不自动重派，不为采样造空提交。观察完成通知后一次汇总，按 PR 增量、PR 全量、IPA 分开记录排队、准备、编译、枚举、最慢片、汇总、归档、端到端耗时和 macOS 总机时；方法数均分不等于耗时减半。首组覆盖不一致、抖动或无收益就停止追加实验，先定位原因。为 PR、IPA 分别预留独立片数开关（默认 2，显式 1 回滚），PR 恢复原单机选测，IPA 恢复单机无过滤全量；不关闭结果门禁、不借回滚绕过失败。
