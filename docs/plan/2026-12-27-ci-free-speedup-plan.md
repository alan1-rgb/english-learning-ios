# iOS XCTest 免费提速计划

## Context（背景与目标）

**归档日期：2026-12-27｜调研基线：PR #96，`481a6b9...3830713`，2026-12-26 UTC。**

**概要：先缩短每台机器都要做的工程准备，再根据实测决定是否将全量拆到两台免费 macOS runner。暂不缓存整份 DerivedData，不建空的 SPM 缓存，不放宽共享代码的全量保护。** 目标是缩短从提交到结果的时间，不增加费用、不漏测。

本次只读调研，获准后仅将本计划归档至 `docs/plan/2026-12-27-ci-free-speedup-plan.md`。下文是后续独立实施建议，不代表已改 CI 或已取得提速。**不修改或触发 `ios-ipa.yml`，不推 `v*` tag，不改共享 `MACOS_RUNNER`，不触发任何工作流。**

## 一、38 分钟花在哪里

[PR #96 的 run 51977547251](https://github.com/alan1-rgb/english-learning-ios/actions/runs/51977547251) 成功，总耗时 **44:16**。按 [Jobs API](https://api.github.com/repos/alan1-rgb/english-learning-ios/actions/runs/51977547251/jobs) 的时间戳拆分如下，单位为分:秒：

| 区间 | 耗时 | 可优化部分 |
|---|---:|---|
| Ubuntu `plan` | 0:22 | 已很短，保留校验及范围选择 |
| `plan` 结束 → `test` 开始 | 5:06 | 调度间隔，不能全部归为测试耗时；多机取最晚完成的一台 |
| `test`：生成 XCTest 工程 | 10:55 | 包含 `brew install xcodegen`、`xcodebuild -version`、`xcodegen generate`，尚无三者独立计时 |
| `test`：创建模拟器 | 2:52 | 包括 `-runFirstLaunch`、枚举、创建设备 |
| `test`：执行 XCTest | 24:08 | `xcodebuild test` **含编译、启动和运行**，并非纯用例时间 |
| `test`：其余开销 | 0:45 | 检出、产物、结果检查及步骤间隔等 |

后四项合计 **38:40**（`macos-15-intel`，距 45 分钟超时仅 6:20）；另有 8 秒工作流首尾开销。该次工程生成步骤有 Homebrew 不再为该 Intel 配置构建 bottles 的警告，但不能据此把 10:55 全算作源码安装。

对照 #90–#95 每个 PR 最后成功提交的 6 次同标签运行，`test` 为 **23:09–26:22，中位数 24:06**；工程生成 **6:12–8:08**，模拟器创建 **0:10–0:15**。因此 #96 是慢样本，工程准备则持续昂贵。样本不含失败、取消或手动运行，不据此推算长期分位数。可复核的 run：[90](https://github.com/alan1-rgb/english-learning-ios/actions/runs/51670778499) · [91](https://github.com/alan1-rgb/english-learning-ios/actions/runs/51721463376) · [92](https://github.com/alan1-rgb/english-learning-ios/actions/runs/51773435502) · [93](https://github.com/alan1-rgb/english-learning-ios/actions/runs/51802911661) · [94](https://github.com/alan1-rgb/english-learning-ios/actions/runs/51922294718) · [95](https://github.com/alan1-rgb/english-learning-ios/actions/runs/51958475532)。

## 二、已经生效的机制

- `.github/workflows/ios-tests.yml:5–145`：仅面向 `main` 的 PR 和手动运行，没有 `push: main` 或定时全量；新提交取消同 PR 旧运行。#77 已将范围计算放在 Ubuntu `plan`，#87 已让纯文档及白名单工具变更 `smoke + skip_xctest=true`，不是再跑一条模拟器测试。保留现有静态校验、选择器单测及 `xctest-plan`。
- #84 已支持 `inputs.runner || vars.MACOS_RUNNER || 'macos-15-intel'`。手动入口默认 `full`，另有 `incremental`、`custom`；`parallel_workers=2` 是**一台机器两个模拟器**，不是两台 runner。IPA 与截图工作流也读同一个仓库变量；前者只接受手动或 `v*` 标签，后者仅手动。实验只用 XCTest 自己的输入。
- `project.yml:21–87`：唯一 scheme `EnglishLearning`，一个 `EnglishLearningTests` target 依赖应用。源码粗计 157 个直接 `XCTestCase` 类声明、约 1,315 个 `func test…` 声明，不作为实跑计数。`Tests/LessonsTests.swift` 一文件三类，不能按文件名分片。没有声明 Swift packages，也没有受版本控制的 `Package.resolved`。
- [仓库公开](https://api.github.com/repos/alan1-rgb/english-learning-ios)，[标准托管 runner 免费](https://docs.github.com/en/billing/concepts/product-billing/github-actions)。[GitHub Free 上限](https://docs.github.com/en/actions/reference/limits)为总并发 20、其中 macOS 最多 5，不是预留容量。只用[标准标签](https://docs.github.com/en/actions/reference/runners/github-hosted-runners)，不选 larger runner、不提高存储额度；可见性或计费政策改变先停用多机再核价。

## 三、建议实施顺序（另行授权）

### 1. 先减少固定开销，建立可比基线

1. 在 `ios-tests.yml:159–255` 分别计时工具安装、工程生成、模拟器准备、编译、真实测试及收尾。用 `xcodebuild -showBuildTimingSummary` 与 `xcresulttool` 补充构建和用例耗时；若无法区分，在同机、同 destination、同 DerivedData 下用 [Apple 的 `build-for-testing` 后接 `test-without-building`](https://developer.apple.com/library/archive/technotes/tn2339/_index.html) 做计时实验，必须运行后者并检查真实结果。记录 SHA、runner、架构、镜像、Xcode build、SDK、XcodeGen 版本、scope、并发度和用例数。
2. 优先试用 [XcodeGen 上游固定版本的预编译包](https://github.com/yonaskolb/XcodeGen/releases/tag/2.49.1) 替代每轮 `brew install`。实施前核对版本兼容性、架构和资源目录，版本及经核验的 SHA-256 固定在仓库，下载后先校验再运行，校验失败中止。验证生成工程、scheme 和测试清单一致。保留原安装路径作显式回滚。若安装确为主因，收益同时覆盖全量和增量；不能承诺省下完整 10:55。
3. 用 #84 已有输入对照 `macos-15-intel` 和 `macos-15`（arm64），先固定 `parallel_workers=1`。优先比较同一 Xcode/SDK，版本不同时分组；计入排队和首次启动，不能只比较 CPU 时间。若 arm64 排队抵消优势，保留原默认。单机双 worker 可作为独立对照，不与多机叠加。

### 2. 全量按类试两片，先算收益再上线

**收益上界**：每片独立构建时，墙钟约为 `plan + max(各片调度间隔 + 准备 + 编译启动 + 片内测试 + 收尾) + 汇总`。按 #96 固定环境不变，即使把 24:08 全当作可均分用例，单片仍需 `14:32 + 12:04 = 26:36`，不是 19:20；实际还要重复编译、等待最慢一片。若优化后的单机总墙钟为 `T`，可均分的纯用例时间为 `E`，两片理想节省最多 `E/2`。若 `E < 40% × T`，连 20% 提速目标都难达到，停止多机实施。暂不跨机搬运构建目录，也不扩到 3–5 片。

- **范围与开关**：第一阶段仅手动 `full` 可选 `shards=2`，默认 `1`；PR、增量、custom 和 smoke 先保持原行为。两片各一个干净 Simulator、`parallel_workers=1`，使用相同 SHA、标签及工具链。手动运行也要固定到触发时的 `github.sha`，而非可移动分支。用 `plan` 输出[动态矩阵](https://docs.github.com/en/actions/how-tos/write-workflows/choose-what-workflows-do/run-job-variations)，`max-parallel: 2`，`fail-fast: false` 便于保留两片诊断。
- **生成清单**：在 `Scripts/select_xctest_targets.py:526–579,805–873` 复用 `scan_test_inventory()` 和 `all_known_test_classes()`。现有 `full` 的 `selected_test_classes` 和参数均为空，表示不加过滤；仅两片模式另建完整类清单及分片参数文件，不改变原 `full` 语义。按已验证的历史类耗时从长到短放入当前较轻的片，同权按类名排序；缺少历史时按方法数估重。每片必须非空、互斥、并集完整，按 `-only-testing:EnglishLearningTests/<类名>` 传参；计划生成前发现清单不可信就回到原生无过滤全量，运行中缺参数则失败。
- **防止假绿**：静态正则不保证发现全部测试。试验时将各片 `.xcresult` 导出的实际测试 ID 与同 SHA 无过滤全量逐项对比；常态化前须能在当前 Xcode 上从同一构建独立枚举未过滤测试 ID 并核对，否则仅保留手动实验。不能只对总数。每片沿用 `ios-tests.yml:257–301` 的非零、全通过、零失败、零跳过检查，使用[唯一产物名](https://github.com/actions/upload-artifact) `xctest-results-<片号>`，保留现有单机产物约定。汇总只下载小清单和摘要。
- **保留必过检查**：启用矩阵时将执行 job 与 Linux 汇总 job 分开，由后者保留 `test` 名称，显式依赖 `plan` 和执行 job，失败时也检查依赖结果。只有 `plan` 成功且明确为 `smoke + skip_xctest` 才允许跳过执行；其他情况缺片、失败、取消、重复或漏 ID、工具链不一致均不得通过。保留原 PR 自动取消机制。

### 3. 缓存按实测取舍

- **SPM：现在不做。** XcodeGen 的安装成本不是 App 的 SwiftPM 依赖解析。未来引入依赖并提交锁文件后，再缓存明确指定的 `SourcePackages` 路径，键包含平台、架构、Xcode build 和 `Package.resolved` 摘要。
- **DerivedData：暂不全量缓存 `build/TestDerivedData`。** 新 checkout 时间戳、重新生成工程、镜像及 SDK 漂移都可能导致重新编译；恢复、压缩、上传可能比节省的时间更长。当前没有 `main` push 预热，PR 缓存通常只可在同一合并引用复用，不能假定跨 PR 命中。[默认每仓 10 GB，超过 7 天未访问会清理](https://docs.github.com/en/actions/reference/workflows-and-actions/dependency-caching)。
- 若计时确认编译为主要瓶颈，再做单机冷/热对照：优先仅试可重建的模块缓存，明确路径；键隔离镜像、架构、Xcode build、SDK、Debug、XcodeGen、`project.yml` 摘要和版本代次，精确键追加 SHA，同兼容前缀恢复。仅一个写入者，不存模拟器、凭据、`.xcresult` 或整个 `build/`。记录大小、命中、恢复、保存和重编时间；净收益不足或结果与干净构建不同即撤销，不为预热新增工作流。

### 4. 减少真正多余的全量，不削弱现有保护

- `Scripts/select_xctest_targets.py:41–60,892–1055` 先处理强制路径，再判断模块并集是否达到 65%。[PR #96](https://github.com/alan1-rgb/english-learning-ios/pull/96/files) 修改 `Core/Networking/APIClient.swift` 和 `Core/Storage/LessonHistoryStore.swift`，任一就强制 `full`。后者被 Auth、Home、Me、Hubs 和导航等共同使用。#90–#95 也全部触及 `Core/DesignSystem`，其中 #91–#95 还涉及 `App/`。**提高 65% 阈值对这七个 PR 都无效。**
- 先利用 `xctest-plan.json` 的 `reason`、`force_full_triggers` 和 `matched_modules`，按 PR 去重统计最近一批已完成运行，区分共享代码、未知路径、diff 异常及比例升级。优先补齐有明确归属的新模块与 support 映射，修复可复现的 diff 异常。独立的共享改动先合并，随后纯 Feature PR 才能走增量；不要拆开必须一起生效的改动。
- 如需减少反复推送的完整运行，优先把多个修正合为一次推送。若统计证实草稿阶段浪费显著，再单独评估草稿只跑静态检查、`ready_for_review` 必须补跑的策略；未验证分支保护前不启用。保留 Core/App/资源、工程与 CI、未知路径、空或失败 diff 的全量保护和发版前手动无过滤全量。不新增 `push: main`、定时任务或工作流级路径跳过。

## 四、验证、晋升与回滚

1. **本次归档**：获准后仅新增指定 Markdown，核对日期、概要、引用及 `git status --short`，不改工作流、不提交推送。调查依据是本地源码、Git 差异与有头 Playwright MCP 读取的公开页面和已结束运行；未下载运行产物，未实跑 XCTest。
2. **后续离线**：在 `Scripts/test_select_xctest_targets.py` 补齐多类文件、分片互斥完整、权重缺失、空片、漏片、重复 ID、失败传播、#96 双触发和纯文档跳过测试。执行 `python3 -I Scripts/validate_scaffold.py .` 与 `python3 -I -m unittest discover -s Scripts -p 'test_select_xctest_targets.py' -v`，静态检查工作流及 `test` 检查名。
3. **后续在线需另行授权**：仅验收 `ios-tests.yml`。优先复用已完成样本；同 SHA 每次只改一个因素，先一组对照，无收益就停；有收益再补至至少 3 组成对样本。待运行结束后一次性汇总，不循环轮询。记录提交到结果、排队、最慢片、macOS 总机时、用例集合、失败和重试；关注 `LessonSentenceSheetsTests`、`ChatAudioDurationTests`、`MainThreadWatchdogTests` 等时序敏感用例。
4. **决策门槛（目标，不是实测）**：工程准备优化要求结果完全一致、端到端中位数净省至少 3 分钟；两片相对已优化单机再快至少 20%、最慢样本不恶化、无新增抖动、测试 ID 零差异才考虑推广至 PR 全量。缓存需含传输后中位数净省至少 2 分钟。任一不满足，保留单机无过滤全量、原 runner 和原安装路径，独立关闭对应实验；不以减少覆盖率换速度。
