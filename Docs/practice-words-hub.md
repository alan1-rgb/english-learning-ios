# Phase 4.2：练习 hub 与单词 hub

## 基线与入口位置

开发前执行 `git pull`，基线为 `59112be`，通过 `git merge-base --is-ancestor e0cdb61 HEAD` 确认包含指定提交。功能分支为 `feature/practice-words-hub`。

两个入口放在现有「今日」首页顶部，复用首页的 `NavigationStack`。这是侵入较小的落点：只在 `HomeView` 增加入口、在 `RootTabView` 传入现有依赖，不修改学习 Tab 或其他功能页内部，不新增底部 Tab、后端接口或数据库结构。

首页入口、hub 功能入口和今日计划都使用 `.speakerCard()`；新增 UI 的颜色全部来自 Speaker 的 `Tokens.Colors`，没有硬编码颜色或使用旧的 `textTertiary`。

## 路由与返回

| hub | 入口 | 复用页面 |
| --- | --- | --- |
| 练习 | 阅读 | `LessonsView` → 课程目录 → `LessonView` |
| 练习 | 听力 | `LessonsView` → 课程目录 → `LessonView`，使用现有音频、盲听或听写入口 |
| 练习 | 语法 | `GrammarView` |
| 练习 | 口语 | `SpeakingTasksView` |
| 练习 | 选择课文 | `LessonsView` |
| 练习 | AI 聊天 | `ChatView` |
| 两者 | 词汇配对 | `MatchingView` |
| 练习 | 学习历史 | 独立占位路由；通用学习历史页尚未合入 |
| 单词 | 闪卡 | `StudyView`，选择 `.all` 与 `.flashcard` |
| 单词 | 到期复习 | `StudyView`，选择 `.due` 与 `.flashcard` |
| 单词 | 词书 | `WordbookView` |
| 单词 | 生词（笔记本） | `NotebookView` |
| 单词 | 查词（词典） | `DictionaryLookupView(showsTagBrowsing: true)` |

阅读和听力目前没有独立列表页，也没有让课文自动切换听力模式的初始化参数，因此入口文案明确提示先选课文，不修改用户的盲听偏好。学习历史占位不请求接口，不用聊天历史、口语记录或统计代替通用学习历史。

hub 从首页正常推入，系统返回回到首页。功能入口通过 sheet 打开已有页面：课文、聊天、学习页自带导航栈，直接复用；其他内容页由 sheet 提供一个 `NavigationStack`。这样不嵌套导航栈，也无需拆改旧功能页。

sheet 顶部始终提供「返回练习」或「返回单词」；功能页内的系统返回仍只返回上一级。显式返回与下拉关闭都会保留原 hub。单词 hub 在关闭功能页后刷新今日摘要。

## 今日计划与状态保护

单词 hub 观察根 Tab 已持有的 `TodayModel`，继续读取 `/api/v1/study/queue` 与 `/api/v1/study/due`，展示今日新词使用量、额度、服务端日期、时区和到期数。到期页达到接口上限时沿用 `100+`。加载、重试、空队列和调度关闭均有说明；摘要加载失败不会隐藏任何导航入口。

闪卡与到期复习复用根 Tab 的同一个 `StudyModel`，不会创建第二套正式评分队列。选择模式和范围都经过已有模型的保护：正在请求、待确认评分或已经检查的拼写答案不能被强制清除。若请求的模式或范围暂时无法切换，进入已有练习并显示保留原进度的说明。关闭或重进同范围不会主动提交评分。

## 验证记录

- `PATH="$PWD/.venv/bin:$PATH" python3 Scripts/validate_scaffold.py .`：项目配置、Speaker 颜色配对、资源与图标校验全部通过。系统 Python 缺少 `PyYAML`，使用项目已有虚拟环境，无需修改校验脚本或安装新依赖。
- `git diff --check`：通过。
- 新增 `Tests/HubRouteTests.swift` 的 10 个 XCTest：入口完整性、目的地映射、导航容器归属、所有路由打开与关闭、其他功能保持学习状态、闪卡模式与进度保留、到期接口、待确认评级、已检查的拼写答案，以及今日摘要刷新不覆盖学习队列。
- 当前环境是 Linux，没有 Xcode、iOS SDK 或 Simulator；尚未编译 Swift、执行 XCTest 或完成实际页面点击验收。路由单元测试不能代替 UI 验收，不将其标记为已通过。

## macOS / iPhone 验收步骤（待执行）

1. `xcodegen generate --spec project.yml`，使用可用 iPhone Simulator 执行 `EnglishLearning` scheme 的 XCTest；可用 `-only-testing:EnglishLearningTests/HubRouteTests` 聚焦新测试。
2. 登录后从首页顶部进入练习、单词两个 hub，再用系统返回回到首页；接口失败时确认两个入口仍可用。
3. 按上表逐个打开入口，确认目的页正确，再点「返回练习／返回单词」回到原 hub。重复一次下拉关闭。
4. 阅读／听力／选择课文至少选一篇课文，核对正文内音频、盲听和听写入口可达；使用页面内返回逐级退回目录，再返回 hub。
5. 语法、口语、聊天、词书、笔记本和词典至少进入一次二级页面，核对页面内返回正常且顶部 hub 返回仍可用。检查学习历史显示占位说明。
6. 从单词 hub 打开闪卡、到期复习，确认范围正确；学习一词后返回，今日摘要刷新。存在待确认评分或已检查拼写时，确认入口提示保留原练习，返回后仍能重试或完成提交。
7. 检查浅色、深色与辅助大字号，卡片文案可换行，顶部返回按钮可点击。
