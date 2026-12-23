# English Learning iOS CI XCTest 增量化计划

## Context

- **代码基线**：`main` 分支 `004eb5f`（已包含 PR #75 听写卡死与闪卡滑动修复）。
- **现状痛点**：`.github/workflows/ios-tests.yml` 在每次 `pull_request`（目标 `main`）时都以 `macos-15-intel` + `-parallel-testing-enabled NO` 运行全量 `xcodebuild test`（123 个含测试文件、140 个 `XCTestCase` 类、约 1218 项用例），单轮约 18 分钟（且按 macOS runner 10× 计费），成为日常开发验证的最大时间瓶颈。
- **目标**：
  1. PR 默认只跑与本次 diff 相关的增量 XCTest 套件（通过 `-only-testing` 精确指定），高风险/共享层/未映射变更自动回退全量防漏测；
  2. 全量测试改为 `workflow_dispatch` 手动触发（默认 `full`），明确 `main` push 是否兜底的取舍；
  3. 给出 `parallel-testing` 开启可行性、已知抖动测试根因与分阶段验证策略；
  4. 将增量判定逻辑收敛为仓内 Python 脚本并配套 `unittest` 回归测试（含零孤儿测试守卫）；
  5. **严格禁止触发 IPA CI**（不触碰 `.github/workflows/ios-ipa.yml`、不推 `v*` tag、不手动触发 IPA workflow）。
- **实施归档约定**：开始实施时，先从最新 `main` 切出功能分支（如 `ci/incremental-xctest`），并将本计划文件复制到 `docs/plan/2026-12-23-ci-incremental-xctest-plan.md`（保留顶部日期与概要，沿用现有 `docs/plan/2026-12-22-dictation-hang-flashcard-swipe-plan.md` 归档规范）随实施分支一并提交。

---

## 关键仓库实查结论（设计依据）

1. **工程与测试形态**（`project.yml`、`Tests/`）：
   - 全仓仅 1 个单元测试 target：`EnglishLearningTests`，对应 Scheme `EnglishLearning`；
   - `Tests/` 共 135 个 `.swift` 文件：11 个辅助文件（`MockURLProtocol.swift` + 10 个 `*TestSupport.swift`）和 123 个含 `XCTestCase` 的文件，合计 **140 个 `XCTestCase` 类**；
   - **关键陷阱**：至少 12 个测试文件包含多个 `XCTestCase` 类，且部分文件名与类名不一致（例如 `Tests/LessonsTests.swift` 内为 `LessonsPaginationTests`、`LessonContractTests`、`LessonTimelineTests`，不存在 `LessonsTests` 类；`Tests/DictionaryDetailTests.swift` 含 4 个类；`Tests/LessonProgressTests.swift` 含 `LessonProgressSaverTests` + `LessonModelTests`；`Tests/TodayModelTests.swift` 含 `TodayModelTests` + `StudyIntervalTests`）。
   - **结论**：`-only-testing:EnglishLearningTests/<ClassName>` **绝对不能按文件名硬拼**，必须由脚本解析映射到的 `Tests/*.swift` 文件，自动提取全部 `class <Name>: XCTestCase` 声明展开为类名。
2. **非直观跨模块归属**：
   - `Tests/StudyEntryMigrationTests.swift` 实际挂载聊天页验证口语任务入口（属于 `Chat` + `SpeakingTasks`，而非 `Study`）；
   - `Tests/TodayModelTests.swift` 同时含 `StudyIntervalTests`（覆盖 `Study` 复习间隔）；
   - `Tests/DictionaryDetailTests.swift` 内含 `DictionaryNotebookStateTests`（覆盖 `Notebook`）；
   - `Tests/PracticeDictationSessionTests.swift` 覆盖 `Hubs` + `Dictation` + `Lessons`；
   - `Tests/UILayoutAndContrastRegressionTests.swift` 覆盖 `Auth` / `Home` / `Study` / `Lessons` / `Matching` / `Dictionary` / `Core/DesignSystem`；
   - `Tests/LessonHistoryTests.swift` 覆盖 `Core/Storage/LessonHistoryStore.swift`，`Tests/LessonHistoryIntegrationTests.swift` 覆盖 `Lessons` 与历史仓库接线。
3. **现有脚本与测试规范**：
   - 脚本全部位于大写 `Scripts/` 目录（`Scripts/validate_scaffold.py`、`Scripts/test_distribution.py` 等），仅用 Python 3 标准库 + `unittest`（`python3 -I -m unittest discover -s Scripts ...`）。
4. **现有 workflow 隔离状态**：
   - `.github/workflows/ios-ipa.yml` 仅在 `workflow_dispatch` 与 `push.tags: ['v*']` 触发，不监听 PR 或 `main` push；
   - `.github/workflows/ios-simulator-screenshot.yml` 仅 `workflow_dispatch` 触发；
   - `.github/workflows/ios-tests.yml` 当前 `concurrency.group` 为 `ios-tests-${{ github.event.pull_request.number }}`，手动 dispatch 时 `pull_request.number` 为空会导致不同分支手动跑互相取消，需顺带修正。

---

## 设计方案

### 1. 变更文件 → 测试套件映射规则与安全回退

#### 1.1 四级判定优先级（Fail-Safe 原则：宁可多跑全量，绝不漏测）

判定按文件逐一分类，最后聚合整次 diff：

1. **Level 1：强制全量回退（任一变更命中即 `scope = full`）**
   - `Core/**`（`Audio` / `Config.swift` / `DesignSystem` / `Diagnostics` / `Networking` / `Storage` / `TTS`，共享底座）
   - `App/**`（根 Tab、全局导航壳层、启动入口与 `DebugSeed` 全量路由契约）
   - `Resources/**`（Asset Catalog、颜色与图标资源）
   - `project.yml`（XcodeGen 唯一工程源）
   - `.github/workflows/ios-tests.yml`（测试工作流自身变更）
   - `Scripts/validate_scaffold.py`、`Scripts/select_xctest_targets.py`（校验与增量判定脚本自身变更）
   - `Tests/MockURLProtocol.swift`（全局网络测试夹具）
   - **任何未命中下方已知规则的新增/未知路径**（包括未来新增但尚未登记到映射表的 `Features/<NewModule>/**` 或未知 `*TestSupport.swift`）
   - **异常保护**：`git diff` 失败、无法找到 base commit、或非手动模式变更列表为空时，均安全回退 `full`

2. **Level 2：忽略列表（纯文档与非 XCTest 工具）**
   - `Docs/**`、`docs/**`、`Documentation/**`、`README.md`、`.gitignore`
   - `.github/workflows/ios-ipa.yml`、`.github/workflows/ios-simulator-screenshot.yml`
   - `Scripts/capture_simulator_screenshots.py`、`Scripts/generate_assets.py`、`Scripts/generate_sidestore_source.py`、`Scripts/package_unsigned_ipa.sh`、`Scripts/test_distribution.py`、`Scripts/test_select_xctest_targets.py`（注意：`test_select_xctest_targets.py` 会在前置 Python 单测步骤直接执行，不触发 18 分钟 XCTest 全量）
   - 若整个 PR **全部**变更均落入忽略列表，进入 `scope = smoke`：仅跑 `EnglishLearningTests`（1 个用例），既验证工程可编译、满足 `xcresulttool` 的 `total > 0` 门禁，又将执行时间压缩至编译耗时 + 1 秒。

3. **Level 3：`Features/<Module>/**` 模块映射表（直接测试 + 跨模块联动测试）**

   | 变更模块 | 直接测试文件（`Tests/`） | 跨模块联动测试（防隐式回归） |
   |---|---|---|
   | `Features/Auth` | `AuthSessionTests.swift` | `AuthenticationEventsTests.swift`, `UILayoutAndContrastRegressionTests.swift` |
   | `Features/Chat` | 全部 `Chat*.swift`（25 个含测试文件） | `StudyEntryMigrationTests.swift` |
   | `Features/Dictation` | `DictationDiffTests.swift`, `DictationModelTests.swift`, `DictationPlaybackTests.swift`, `DictationPresentationTests.swift`, `DictationServiceTests.swift` | `PracticeDictationSessionTests.swift`, `LessonReaderRoutingTests.swift` |
   | `Features/Dictionary` | `DictionaryBrowseTests.swift`, `DictionaryCollectionTests.swift`, `DictionaryDetailTests.swift`, `DictionaryPronunciationTests.swift`, `DictionarySearchTests.swift`, `DictionaryServiceTests.swift`, `DictionaryTagsTests.swift` | `LessonLookupTests.swift`, `LessonLookupCardTests.swift`, `LessonLookupViewportTests.swift`, `NotebookModelTests.swift`, `UILayoutAndContrastRegressionTests.swift` |
   | `Features/Examples` | `ExamplesModelTests.swift`, `ExamplesServiceTests.swift` | `LessonSentenceSheetsTests.swift` |
   | `Features/Grammar` | `GrammarDetailModelTests.swift`, `GrammarListModelTests.swift`, `GrammarModelsTests.swift`, `GrammarPresentationTests.swift`, `GrammarServiceTests.swift` | `LessonGrammarPointsTests.swift` |
   | `Features/Home` | `HomeLessonModelTests.swift`, `HomeQuickEntryNavigationTests.swift`, `HomeRoutingTests.swift`, `TodayModelTests.swift` | `RootTabNavigationContainerTests.swift`, `UILayoutAndContrastRegressionTests.swift` |
   | `Features/Hubs` | `HubRouteTests.swift`, `PracticeDictationSessionTests.swift` | `HomeQuickEntryNavigationTests.swift`, `HomeRoutingTests.swift`, `RootTabNavigationContainerTests.swift` |
   | `Features/Lessons` | 全部 `Lesson*.swift`（21 个）+ `LessonsTests.swift` + `TranscriptComparisonTests.swift` | `PracticeDictationSessionTests.swift`, `HomeLessonModelTests.swift`, `UILayoutAndContrastRegressionTests.swift` |
   | `Features/Matching` | `MatchingGameTests.swift`, `MatchingModelTests.swift`, `MatchingPresentationTests.swift`, `MatchingServiceTests.swift` | `UILayoutAndContrastRegressionTests.swift` |
   | `Features/Me` | `MeOverviewModelTests.swift`, `LearningHistoryPresentationTests.swift` | `RootTabNavigationContainerTests.swift` |
   | `Features/Notebook` | `NotebookModelTests.swift`, `NotebookPracticeModelTests.swift`, `NotebookPresentationTests.swift`, `NotebookServiceTests.swift` | `DictionaryDetailTests.swift` |
   | `Features/Settings` | `SettingsModelTests.swift`, `SettingsServiceTests.swift` | `AppDisplayPreferencesTests.swift` |
   | `Features/SpeakingTasks` | `SpeakingTaskDetailModelTests.swift`, `SpeakingTasksModelTests.swift`, `SpeakingTasksPresentationTests.swift`, `SpeakingTasksServiceTests.swift` | `StudyEntryMigrationTests.swift` |
   | `Features/Statistics` | `StatisticsModelTests.swift`, `StatisticsServiceTests.swift` | `MeOverviewModelTests.swift` |
   | `Features/Study` | `SpellingModelTests.swift`, `StudyGestureTests.swift`, `StudyModelTests.swift`, `StudyPageLayoutTests.swift` | `TodayModelTests.swift`, `UILayoutAndContrastRegressionTests.swift` |
   | `Features/Wordbook` | `WordbookFavoritesTests.swift`, `WordbookListModelTests.swift`, `WordbookPresentationTests.swift`, `WordbookServiceTests.swift`, `WordbookWordsModelTests.swift` | `StudyModelTests.swift` |

4. **Level 4：`Tests/**` 直接变更与聚合收敛**
   - 修改含 `XCTestCase` 的 `Tests/<Foo>.swift`：直接提取并运行该文件内的所有 `XCTestCase` 类（包括新添加的测试文件）；
   - 修改模块专属 Support 文件（如 `ChatTestSupport.swift`、`ChatSyncTestSupport.swift`、`ChatVoiceTestSupport.swift`、`DictationTestSupport.swift`、`GrammarTestSupport.swift`、`MatchingTestSupport.swift`、`NotebookTestSupport.swift`、`SettingsTestSupport.swift`、`SpeakingTasksTestSupport.swift`、`StatisticsTestSupport.swift`、`StudyTestSupport.swift`）：展开为对应模块的完整测试集合；
   - 重命名文件（`git diff --name-status -M`）：源路径与目标路径**双边参与判定**；
   - 删除 `Tests/*.swift`（文件已不存在）：若仅删除测试文件且无其他映射，回退 `full` 防误删核心用例后漏检；
   - **大比例升级全量阈值**：当聚合后的去重 `XCTestCase` 类数 `>= 65%` 总类数（约 ≥ 91 个类）时，自动升级为 `scope = full`（避免超长命令行与收益倒挂）。

---

### 2. 手动全量入口与 `main` push 兜底取舍

#### 2.1 `workflow_dispatch` 手动入口设计（`.github/workflows/ios-tests.yml`）
```yaml
on:
  pull_request:
    branches: [main]
  workflow_dispatch:
    inputs:
      scope:
        description: '测试范围：full（全量，默认）/ incremental（按与 main 差异增量）/ custom（指定测试类）'
        required: false
        default: full
        type: choice
        options:
          - full
          - incremental
          - custom
      only_testing:
        description: '仅 scope=custom 时生效：逗号分隔的测试类名（如 LessonAudioPlayerTests,StudyGestureTests）'
        required: false
        default: ''
        type: string
      parallel_workers:
        description: '并发模拟器数：1（串行，默认稳定）/ 2（实验性并行测试，用于评估加速与抖动）'
        required: false
        default: '1'
        type: choice
        options:
          - '1'
          - '2'
```
- **Concurrency 同步修复**：
  ```yaml
  concurrency:
    group: ios-tests-${{ github.event.pull_request.number || github.ref_name }}
    cancel-in-progress: ${{ github.event_name == 'pull_request' }}
  ```
  PR 推送新 commit 自动取消旧增量跑；手动 `workflow_dispatch` 之间按分支隔离且不互相取消。
- **`checkout` 必须设置 `fetch-depth: 0`**，保证 PR 三点差异 `git diff --name-status -M <base_sha>...<head_sha>` 和手动增量 `origin/main...HEAD` 均可靠获取完整变更列表。

#### 2.2 `main` push 是否开启全量兜底——取舍结论

| 方案 | 优点 | 缺点 | 适用场景 |
|---|---|---|---|
| **A. 不监听 `push: main`（推荐）** | 每次合入不额外烧 18 分钟（180 macOS 计费分钟）；纯文档/小 PR 零浪费；与「PR 增量 + 全量改手动」目标完全一致 | 若两个并行 PR 未 rebase 就先后合入，极端跨模块语义冲突要等到下次手动全量才暴露 | 单人/小团队按顺序合入 PR（本仓库现状） |
| B. `push: main` 每次自动全量 | 合入后即刻发现跨 PR 合并冲突 | 把 PR 阶段省下的 18 分钟全部转嫁到合入后，macOS 配额消耗不变 | 多人高频并行合入且配额充裕的团队 |
| C. 低频定时兜底（如每周一次，仅当 `main` 有新提交） | 成本为方案 B 的 1/10～1/20，同时具备周期性全量防线 | 反馈延迟最多 7 天 | 未来迭代频次进一步提高后可按需开启 |

**推荐结论**：**现阶段采用方案 A（不加 `push: branches: [main]`）**。靠两层机制兜底：
1. 强全量回退规则（`Core/**`、`App/**`、`project.yml`、`Resources/**`、CI/脚本、未映射路径在 PR 阶段即强制全量）+ 跨模块联动映射表；
2. 发版/合大版本（打 `v*` tag 触发 IPA 之前）前，手动跑一次 `workflow_dispatch`（默认 `scope=full`）做全量验收。
如后续发现有跨 PR 隐性回归，再按方案 C 补一条每周低频定时全量，无需改成每次 `push: main` 全量。

---

### 3. `parallel-testing` 开启可行性与抖动风险评估

#### 3.1 技术机理与仓库实查
- **进程级隔离天然成立**：`xcodebuild -parallel-testing-enabled YES` 通过克隆多台独立 Simulator 进程、按 `XCTestCase` 类粒度分发执行。实查 `Tests/` 中的进程内共享状态（`MockURLProtocol`、`UserDefaults.standard`、`NotificationCenter.default`、`Keychain`、`AVAudioSession`、`UIWindow`）在不同 worker 之间**彼此进程隔离**，不会互相串数据。
- **真正的高风险来源是 `macos-15-intel` 资源争抢导致的时序抖动**：
  1. `macos-15-intel` 托管机仅 3–4 核 Intel CPU，同时启动 2–3 台克隆 iOS Simulator 会带来：
     - **固定克隆启动开销**（约 +1～2 分钟），对仅需跑 1–3 分钟的**增量 PR 反而负优化**；
     - **CPU 饱和引发超时抖动**：
       - `Tests/LessonSentenceSheetsTests.swift`（82、89、135、142、471–475 行）：挂载真实 `UIWindow` + `UIHostingController`，存在 `timeout: 3` 和 4s RunLoop 轮询（历史上 commit `4675185` 就曾因冷启动挤占 3s 预算而修过抖动）；
       - `Tests/ChatAudioDurationTests.swift`（54、102、122、138–154 行）：写临时 WAV 并调用 `AVURLAsset`/`AVAudioPlayer`，存在 `timeout: 2` / `timeout: 5` expectation，多模拟器竞争 CoreAudio/CPU 时易超时；
       - 其他 10 个挂载真实 `UIWindow` 的布局/容器回归测试（如 `RootTabNavigationContainerTests`、`UILayoutAndContrastRegressionTests`）及依赖真实主线程计时器的 `MainThreadWatchdogTests`。

#### 3.2 推荐策略（稳健分阶段）
1. **本次落地默认值**：增量与全量均保持 `-parallel-testing-enabled NO`（即 `parallel_workers=1`）。增量模式已把常见单模块 PR 耗时从 ~18 分钟降到 ~5–6 分钟，零抖动引入。
2. **保留实验开关用于实测**：通过 `workflow_dispatch` 的 `parallel_workers=2` 选项（传 `-parallel-testing-enabled YES -parallel-testing-worker-count 2`），实施合并后在真实 CI 上针对 `scope=full` 跑 3–5 轮对比实验：
   - **晋升门槛**：连续 5 次 `full` 零抖动（重点核查 `LessonSentenceSheetsTests`、`ChatAudioDurationTests`、`MainThreadWatchdogTests`、`RootTabNavigationContainerTests`）且总耗时净缩短 ≥ 25%，才考虑仅对 `full` 模式默认改为 `2`；增量模式始终保持 `NO`。
   - **替代加速建议（针对手动 `full`）**：此前 commit `4a246b7` 将 runner 从 `macos-15` (arm64) 改为 `macos-15-intel` 主要是避免高频 PR 排队。全量改为低频手动触发后，如后续仍觉全量 18 分钟偏慢，优先评估将手动全量切回 `macos-15` (arm64) 单模拟器串行——其单核性能远高于 Intel，往往比在 Intel 上强开 `parallel-testing` 更快且无多模拟器争抢抖动。

---

### 4. 增量判定脚本位置、实现结构与单测

#### 4.1 关键文件清单
- **新增** `Scripts/select_xctest_targets.py`：纯 Python 3 标准库实现，负责：
  - 扫描 `Tests/*.swift` 解析真实 `XCTestCase` 子类名；
  - 维护 `FORCE_FULL_PREFIXES` / `FORCE_FULL_FILES`、`IGNORED_PREFIXES` / `IGNORED_FILES`、`FEATURE_MODULE_MAP`、`TEST_SUPPORT_MAP`；
  - 读取 git 三点 diff（含重命名双边路径）或 `--changed-files-file`（便于离线测试），产出 `build/xctest-plan.json`、`build/only-testing-args.txt`（每行一个 `-only-testing:EnglishLearningTests/<ClassName>`）和 `$GITHUB_OUTPUT` 键值（`scope`、`test_class_count`、`reason`、`args_file`）；
  - 输出 Markdown 摘要供写入 `$GITHUB_STEP_SUMMARY`（明确列出本次 scope、命中原因、变更文件数、选中测试类清单或全量回退触发文件）。
- **新增** `Scripts/test_select_xctest_targets.py`：`unittest` 单元测试套件，涵盖：
  - **仓库一致性守卫**（防未来新增模块/测试文件漏配）：
    1. 校验 `FEATURE_MODULE_MAP` / `TEST_SUPPORT_MAP` 中引用的所有测试文件均存在于真实 `Tests/`；
    2. 校验真实 `Features/` 下每一个子目录都已在 `FEATURE_MODULE_MAP` 登记；
    3. 校验真实 `Tests/` 下每一个含 `XCTestCase` 的文件都至少归属到映射表或 Core/App 全量范围（零孤儿测试文件）；
  - **映射与回退行为单测**：
    - 仅改 `Features/Lessons/` → 展开为 Lessons 直接+联动类（验证多类文件如 `LessonsTests.swift` 展开为 `LessonsPaginationTests`/`LessonContractTests`/`LessonTimelineTests`），且排除无关模块；
    - 跨模块联动校验（`Examples`→`LessonSentenceSheetsTests`、`Chat`→`StudyEntryMigrationTests`、`Notebook`→`DictionaryNotebookStateTests`、`Study`→`StudyIntervalTests`）；
    - `Core/**`、`App/**`、`Resources/**`、`project.yml`、`.github/workflows/ios-tests.yml`、`Scripts/select_xctest_targets.py`、`Tests/MockURLProtocol.swift`、未知路径 → 均回退 `full`；
    - 混合变更（`Lessons` + `Core` → `full`；`Lessons` + `Docs` → 仅 `Lessons`；`Lessons` + `Dictation` → 去重并集）；
    - 纯文档变更 → `smoke`（`EnglishLearningTests`）；
    - 仅改单个测试文件 / 仅改模块 `*TestSupport.swift` / 文件重命名跨模块 / `git diff` 异常 → 符合预期与兜底；
    - 手动 `full`、手动 `custom`（合法与非法类名校验）、大比例选中自动升 `full`。
- **修改** `.github/workflows/ios-tests.yml`：
  - 扩展 `workflow_dispatch.inputs`（`scope`、`only_testing`、`parallel_workers`）；
  - 修正 `concurrency`；
  - `checkout` 增加 `fetch-depth: 0`；
  - 在「校验工程与资源」步骤追加运行 `python3 -I -m unittest discover -s Scripts -p 'test_select_xctest_targets.py' -v`；
  - 新增「计算本次 XCTest 范围」步骤调用 `Scripts/select_xctest_targets.py` 并写入 `$GITHUB_STEP_SUMMARY`；
  - 「执行 XCTest」步骤从 `build/only-testing-args.txt` 安全加载 `-only-testing` 参数数组，并根据 `parallel_workers` 控制 `-parallel-testing-enabled`；
  - 「汇总测试计数」步骤同时展示当前 `scope`（`full` / `incremental` / `smoke` / `custom`）和用例统计，继续严守 `total > 0 && passed == total && failed == 0 && skipped == 0`。
- **新增（实施时归档）** `docs/plan/2026-12-23-ci-incremental-xctest-plan.md`：复制本计划归档并随实施 PR 提交。

---

## 验证与验收方案

**红线约束**：全过程禁止修改 `.github/workflows/ios-ipa.yml`、禁止推送 `v*` tag、禁止触发 IPA CI。

### 1. 本地离线验证（Linux 即可完成）
1. 现有工程校验回归：
   - `python3 -I Scripts/validate_scaffold.py .`（需 PyYAML 环境或 venv）
2. 增量脚本全量单测（含仓库零孤儿守卫）：
   - `python3 -I -m unittest discover -s Scripts -p 'test_select_xctest_targets.py' -v`
3. CLI 场景干跑验证（使用 `--changed-files-file` 模拟不同 diff）：
   - 仅 `Features/Lessons/LessonModel.swift` → 输出 `scope=incremental`，仅包含 Lessons 相关 ~30 个测试类，不含 `Chat*`/`Wordbook*`；
   - 仅 `Core/Networking/APIClient.swift` → 输出 `scope=full`，reason 指出命中 `Core/Networking/APIClient.swift`；
   - `--mode full`（即使只传 `Docs/notebook.md`）→ 输出 `scope=full`；
   - 仅 `docs/plan/2026-12-23-ci-incremental-xctest-plan.md` → 输出 `scope=smoke`（仅 `EnglishLearningTests`）。

### 2. GitHub Actions 在线端到端验收（不触碰 IPA CI）
1. **验收项 1（改 Core / workflow 回退全量）**：
   - 实施 PR 包含 `.github/workflows/ios-tests.yml` 和 `Scripts/select_xctest_targets.py`，PR 触发的 `ios-tests.yml` 应自动命中全量回退，Step Summary 显示 `scope=full`，`xcresulttool` 统计约 1218 项且全绿。
2. **验收项 2（改 Lessons 仅跑相关套件）**：
   - 实施 PR 合入 `main` 后（或用独立验证分支针对 `main` 建临时测试 PR，仅改动 `Features/Lessons/` 下 1 行注释），核查 `ios-tests.yml`：
     - Step Summary 显示 `scope=incremental` 及 Lessons 相关测试类列表；
     - `xcresulttool` 用例总数显著小于全量（约 200–300 项，而非 ~1218 项），总耗时大幅下降且全绿。
3. **验收项 3（改 Core 自动全量）**：
   - 同理用模拟 `Core/` 变更（或 CLI + 单测已验证基础上再抽检），确认触发 `scope=full` 跑满 ~1218 项。
4. **验收项 4（手动 `full` 全量）**：
   - 在 GitHub Actions 对目标分支手动运行 `ios-tests.yml`（`scope=full`，`parallel_workers=1`），核实忽略 diff 执行全量 ~1218 项且全绿。
5. **验收项 5（IPA CI 零触发确认）**：
   - 核对 Actions 列表确认 `未签名 IPA 与 SideStore 分发`（`ios-ipa.yml`）在整个实施与验证期间无任何新增 run。
