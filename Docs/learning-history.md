# Phase 4.3：学习历史

## 基线与范围

开发前确认 `HEAD` 为 `95a236a70136795d564e0ac620278a7cb9f7129e`，`git merge-base --is-ancestor 95a236a HEAD` 成功，工作区干净；从该基线创建 `feature/learning-history`。本阶段替换 4.1 的学习历史占位页，复用 3.3 的本机历史。

独立复核另确认基线 `RootTabView` 给 hub 传入了未声明的 `dictionaryService`。本 PR 将其改为已有的 `lessonsService.dictionaryService`，修复该未定义引用，同时保留词典服务的登录会话绑定。该问题由静态源码检查确认，尚未通过 Xcode 编译验证。

Web 对照实际位置为 `/data/workspace/english-learning/frontend/src/clients/mobile/pages/HistoryPage.vue`。本阶段仅实现用户指定的最近课文、三个功能入口和空状态；Web 的筛选、删除和每课听写历史按钮不属于本阶段范围。

## 页面与数据

- 从「我的 → 学习历史」进入，复用当前导航栈。页面使用与“我的”、课文目录一致的 `List` / `insetGrouped`，配合 Speaker 的背景、卡片、主文字、主色和排版令牌；长标题允许换行，状态由文字表达。
- 直接观察 `AuthSession` 经根视图传入的 `LessonHistoryStore`。不创建第二份缓存，不额外请求网络。仓库按账号与 API origin 隔离，课文去重，最多保留 100 条，最近打开的排在前面。
- `LearningHistoryPresentation` 仅把当前仓库条目映射为标题、状态和导航参数。有效快照显示「已完成」或「学习中」；进度不存在或版本过期时显示「仅打开过，无进度快照」，与 3.3 和 Web 的未知状态一致。页脚明确说明这是本机打开时的快照。
- 点击课文使用记录的课文 ID、课程 ID 和根视图共享的 `LessonsService` 打开 `LessonView`。历史没有课程名称，沿用首页的「课程」回退标题。课文服务继续共享阅读会话、保存队列和跟读草稿，正文加载成功后按既有逻辑更新原历史行。
- 空状态显示「本机还没有打开记录。打开课文后，会在这里留下继续学习的入口。」及「选择课文」。按钮与首页“查看全部”共用动作，重建课文 Tab 的导航栈并切换到课程列表，避免落在此前保留的课文正文。
- 「各功能记录」无论历史是否为空都显示。聊天记录切换到已有聊天 Tab，保留正在查看的会话和消息状态；我的生词进入 `NotebookView`；学习统计进入 `StatisticsView`。后两项沿用“我的”导航栈，可返回历史页。
- 登出或换账号由原有 `AuthRootView` 的会话身份重建整棵根视图；仓库自身清空或切换条目，旧课文服务的历史代次不能写入新账号。

## 自动检查

新增 8 个 XCTest：

- `LearningHistoryPresentationTests` 的 7 项覆盖最近顺序、标题和课程/课文 ID、完成与学习中状态、无进度及过期进度、空态进入/消失、重开替换、100 条完整组装、切账号及拒绝旧代次写入、笔记本和统计路由。
- `LessonHistoryIntegrationTests` 增加通过真实 `LessonModel` 打开课文、读取页面行、从该行重新加载正文的集成用例，验证确实重新发起正文 GET 且历史不重复。使用 URLProtocol mock，不访问真实 API。
- 更新 `AppNavigationTests`，锁定“我的”学习历史入口使用真实路由。

本机结果：

- `PATH="$PWD/.venv/bin:$PATH" python3 Scripts/validate_scaffold.py .`：工程与 XCTest target 配置、Speaker 颜色配对、Asset Catalog 和图标完整性全部通过。校验脚本要求位置参数，故保留末尾的 `.`；使用仓库现有虚拟环境的 PyYAML。
- `PATH="$PWD/.venv/bin:$PATH" python3 .validation/check_swift_syntax.py .`：282 个 Swift 文件的 Tree-sitter 语法检查通过。该脚本为本机已有验证工具，不随本次变更提交。
- `git diff --check`：通过。

Linux 未安装 Swift、Xcode、XcodeGen，未执行 iOS 类型检查、XCTest、模拟器或 archive。静态检查不能替代这些结果；仓库现有 workflow 不监听 PR，因此创建 PR 本身不会触发 iOS 测试。

## macOS / iPhone 验收步骤（待执行）

1. 账号 A 打开一篇课文，回到「我的 → 学习历史」，确认出现标题和对应快照状态；点击该行能重新打开同一课文，系统返回按钮回到历史页。重开旧记录后应移到最前且只有一条。
2. 分别使用已完成、学习中、无进度及进度版本过期的课文，确认状态与快照一致。标记完成后重新打开正文，再返回历史核对新快照。
3. 使用没有本机历史的账号，确认空态、选择课文按钮和三个功能入口同时存在。让课文 Tab 预先停留在正文，再点「选择课文」，确认回到课程列表。
4. 点击聊天记录，确认进入已有聊天 Tab；点击我的生词和学习统计，确认进入现有页面并能返回历史。
5. A、B 两个账号打开同一课文但使用不同状态，反复切换账号并重启 App，确认只显示当前账号的快照。B 首次登录为空时不能显示 A 的历史。
6. 检查浅色、深色、小屏、辅助大字号和 VoiceOver；标题、状态、功能入口和空态按钮均应可读可操作。
7. 在 macOS 执行 `xcodegen generate`，按 README 使用已安装 iPhone Simulator 运行 `xcodebuild test`，确认全部 XCTest 真实执行且零失败，并保留 `.xcresult`。本次只提交并创建 PR，不合并。
