# Phase 1.2a 全局组件迁移记录

## 基线与来源

- 基线 `8f6e88d`（PR #29），包含 1.1 实现提交 `88b83b1`；先执行 fetch、checkout main、pull --ff-only，再建 `refactor/global-components-a`。
- 唯一设计来源：`/data/workspace/figma-read2/speaker-components-20261208.md` 与 `speaker-values-20261208.md`，以及两份记录链接的截图。
- 全仓扫描 `Color\s*\(\s*"`：除 `Tokens.swift` 外无命中。七组 colorset 均保持原样；其中 `TextTertiary` 仍由 Tokens 读取，另外六组已无 Swift 命名颜色直接引用。`project.yml` 仍将 Primary 用作全局 accent、Background 用作启动背景，因此也不能笼统称七组资源全部闲置；本阶段不改配置或 catalog。
- 不修改 `Tokens.swift`、Asset Catalog、业务模型、服务及 `Features/Lessons/`。

## 实施前扫描与改动清单

扫描范围为全部 Swift 文件，使用 `rg -n` 列出 `Button`、`.card`、`TextField`、`SecureField`、`.searchable`；以下按视图归组。行号会随此次迁移变化，因此以文件和入口名称记录。

### Button

迁移：

| 文件 | 入口 | 样式 |
| --- | --- | --- |
| Features/Auth/LoginView.swift | 登录 | 主按钮，铺满可用宽度 |
| Features/Home/HomeView.swift | 开始闪卡学习、到期复习、刷新队列 | 主、次、次 |
| Features/Wordbook/WordbookView.swift | 空状态新建词书 | 主按钮 |
| Features/Chat/ChatCreationView.swift | 创建并进入对话 | 主按钮，铺满可用宽度 |
| Features/Chat/ChatHistoryView.swift | 发送消息 | 主按钮，保留图标及无障碍标签 |
| Features/Matching/MatchingView.swift | 开始练习、结束本局 | 主、次 |
| Features/Dictionary/DictionaryView.swift | 重新查询、重试 | 次按钮 |

其余调用点保留原样：`App/AuthRootView.swift`；`App/RootTabView.swift` 的导航项；`DictationView`、`DictationEntryView`；`SpeakingTaskPatternsView`、`SpeakingTasksView`、`SpeakingTaskDetailView`、`SpeakingTaskHistoryView`；`ChatView`、`ChatImageInputView`、`ChatVoiceInputView`、`ChatHistoryMediaView`、`ChatImagePreviewView` 和聊天历史内重试/朗读/切换输入；`WordbookWordsView` 及词书工具栏/弹窗/优先级按钮；`DictionaryWordDetailView`；`SpellingCardView`、`StudyView`、`StudyPreviousCardView`；`GrammarExerciseView`、`GrammarDetailView`、`GrammarView`；`ExamplesView`；`StatisticsView`；`SettingsView`；配对题块和加载重试。`LessonsView`、`LessonView`、`LessonSpeakingView` 全部排除。

### .card 背景

迁移主要普通卡片：`LoginView`、`HomeView`、`WordbookView`、`GrammarView`、`SpeakingTasksView`、`StatisticsView`、`ChatHistoryView` 的错误提示和场景说明。

保留专用结构：`DictationView`；`SpeakingTaskDetailView`、`SpeakingTaskHistoryView`；`ChatCreationView`、`ChatView` 的系统列表；`ChatVoiceInputView`；`WordbookWordsView`、`DictionaryView`、`DictionaryWordDetailView` 的系统列表；`FlashcardView`、`SpellingCardView`、`StudyView`、`GrammarExerciseView`；`MatchingView` 的题块。`ChatHistoryView` 的消息气泡继续使用 bubble 圆角，输入框改用公共输入样式。`RootTabView` 胶囊单独处理。`Features/Lessons/` 全部排除。

### TextField / SecureField / searchable

| 调用视图 | 处理 |
| --- | --- |
| LoginView：用户名、密码 | 共用输入样式，标签与输入间距 4 |
| DictionaryView：searchable | 替换为带标签的 TextField；保留 query 绑定及 SearchIdentity 任务 |
| ChatHistoryView：多行英文消息 | 共用输入样式，保留焦点、1...5 行限制及 draft 绑定 |
| WordbookView：名称、优先级 | 本阶段不改 |
| WordbookWordsView：查找词条、标签 | 本阶段不改 |
| SpellingCardView：答案、纠错 | 本阶段不改 |
| DictationView、GrammarExerciseView：答案 | 本阶段不改 |

## 实测参数与适配边界

- Tab Bar：沿用五个入口、标签、胶囊、matchedGeometryEffect、减弱动态效果和安全区布局。实测没有精确图标/高度/圆角，保留已有 20 / 56 / 44；未选中为 textPrimary，选中为 primary + surfaceBlue，外层沿用 card。
- Button：圆角 12、水平 padding 20、垂直 padding 12、最小高度 48；次按钮采用已测 Outline（1pt Inside），不推定 Filled 的独立尺寸。尺寸为最小值，允许辅助大字号增高。采用既有 Label Large 排版数值，不新增字号令牌。状态颜色只复用既有语义色；补读没有给出完整状态色映射，不能声称逐态复刻。保留 SwiftUI disabled 语义，不添加猜测的圆形涟漪动画。
- Cards：课程单卡实测圆角 12，与既有 card=16 有差异；本任务明确不改令牌，因此普通卡片继续使用 16。用共用容器统一 surface 与内边距 16（Tokens.Spacing.md）；列表间距沿用 Tokens.Spacing，不把课程卡的 361×96 推广为所有卡片尺寸，不添加无业务对应的锁定/书签/头像。
- Input：以 Email Enabled 的已测几何作为本项目三个入口的统一适配：圆角 12、1pt Center 描边、左右 16、上下 10、最小高 44，标签间距 4。此为应用内复用决定，不声称其他 Figma 输入类型也已测得这些数值。字体采用 Body Text Large（20/24），标签采用 Label Small；多行和 Dynamic Type 自然增高。颜色使用 background、border、textPrimary 与 primary 光标，不发明未读取的状态动效。

## 验收

- `/tmp/global-components-a-validation/bin/python Scripts/validate_scaffold.py .`：全部通过。系统 Python 首次缺少 PyYAML，随后在独立 venv 安装 PyYAML 后运行；未改项目依赖。
- `git diff --check`：通过。
- `git diff --exit-code 8f6e88d -- Core/DesignSystem/Tokens.swift Resources Features/Lessons`：通过，这些路径与基线完全一致。
- 全仓命名颜色复核：仍只有 Tokens.swift 的 TextTertiary。
- XCTest：未执行成功。实际尝试 `xcodebuild test` 返回 `/bin/bash: line 1: xcodebuild: command not found`（退出码 127）；Linux 无法执行依赖 SwiftUI/UIKit 的 iOS 测试。
- 真实浅／深截图：尚未获得；当前没有可用 Xcode Simulator 或已配置的远端 Mac。设计稿截图与静态校验均不能替代真实应用验收。
- 已在 `RootTabView.swift` 提供 DEBUG 下的 `GlobalComponents_Previews`：浅色、深色和辅助大字号，使用实际 CapsuleTabBar、按钮、卡片与输入框，不依赖网络。预览入口只是便于后续复测，不是已运行或已截图的证据。

Mac 复测须先 `xcodegen generate --spec project.yml`，再使用实际可用的 iPhone Simulator UUID 运行：

```bash
xcodebuild test -project EnglishLearning.xcodeproj -scheme EnglishLearning \
  -destination "platform=iOS Simulator,id=$SIM_ID" \
  -parallel-testing-enabled NO \
  -derivedDataPath build/TestDerivedData \
  -resultBundlePath build/XCTest.xcresult
xcrun xcresulttool get test-results summary --path build/XCTest.xcresult
```

确认测试实际执行数量非零、失败为零。随后在真实 App 逐项复测：登录提交中的禁用状态与用户名到密码焦点切换；查词输入/清空/重试；聊天多行、发送禁用与键盘避让；五个 Tab 切换与减弱动态效果；卡片窄屏与辅助大字号。用 `xcrun simctl ui "$SIM_ID" appearance light` / `dark` 切换系统外观，再用 `xcrun simctl io "$SIM_ID" screenshot <路径>` 保存真实页面截图。需要业务数据的页面应使用测试账号，不把模拟图当作实际页面截图。

XCTest 和浅／深截图完成前，本次不能标记为验收全绿，也不能据此合入。
