# Phase 3.1：笔记本

## 入口和接口

基于包含 `fb26939` 的 `main`，分支为 `feature/notebook`。学习 Tab 内容区新增「笔记本」，沿用学习页的 NavigationStack，不新增 Tab。原有「生词本」管理词书来源，与本次个人词条状态筛选分别保留。

接口以本次任务提供的 NotebookController 契约为准；本机没有 Web 仓库，未声称核对 Web 实现。

- `GET /api/v1/me/words`：`filter=favorite|mistaken|paused|mastered`、首屏 `afterId=0`、`limit=50`。后续原样回传 `nextAfterId`，空游标结束；短页或空页有游标仍可继续。相同词 ID 去重，重复/循环游标停止继续加载。
- `GET /api/v1/me/words/counts`：分别展示收藏、错词、暂停、掌握计数。失败显示 `—` 和重试，避免把失败显示为零。
- `PATCH /api/v1/me/words/{wordId}`：取消收藏只带 `favorite:false`，清除错词只带 `mistaken:false`；接受 `204` 空正文。
- `PUT /api/v1/me/words/{wordId}/status`：暂停、掌握、恢复学习分别带 `status=paused|mastered|active` 和当前行的 `expectedVersion`，接收 `wordId/status/version`。

操作菜单只显示对当前词有效的动作；提交期间阻止重复修改。成功后重新读取权威列表和计数；收到版本冲突或其他未确认的写入结果时也刷新。刷新失败会保留可见数据，但阻止继续携带旧版本修改，必须先重试刷新。不同筛选的响应通过请求代次隔离，迟到旧页不能覆盖当前筛选。服务绑定当前登录会话。

## 发音和复用

词行点按直接复用 `DictionaryPronunciationModel`，使用 WordRow 的词典 ID 调用现有 `DictionaryService.pronunciation`。它先请求 `GET /api/v1/words/{id}/pronunciation`（沿用词典口音参数），真人下载、解码或播放失败后，最多回退一次现有服务端 TTS。TTS 使用账号配置的声音，不另建离线语音模式。

闪卡共用 `DictionaryPronunciationControls`，包括已有口音偏好、停止按钮与失败提示。切词、切练习来源、切筛选、离页或进入后台时停止播放。

## 自由练习

「生词闪卡练习」可选择收藏或错词；默认跟随当前可练习的筛选，暂停/掌握列表进入时默认收藏。练习独立按游标取词，不只使用列表上已加载的部分，也不一次性阻塞加载整个笔记本。完成已加载词后继续取下一页；翻页失败保留本轮完成数并允许重试原游标。

练习模型只持有 `GET /me/words` 的读取闭包，不持有 `StudyService`、正式 `StudyModel` 或写入接口。翻面和四档自评只改内存中的队列，不调用 review、spelling 或正式进度 API，不修改 `dueAt/version`：

| 选择 | 本轮行为与间隔提示 |
| --- | --- |
| Again | 当前词立即重新翻回正面，提示「立即重练」 |
| Hard | 插入当前已加载队列最多 3 张之后；提示准确的间隔张数，剩余无其他词时立即重练 |
| Good | 完成本轮该词，提示「本轮不再重复」 |
| Easy | 完成本轮该词，提示「本轮不再重复」 |

Good/Easy 在自由练习中的完成行为相同，因为本轮不计算或保存未来排期。界面明确提示「间隔仅适用于本轮练习」。重开清空本轮结果并重新读取来源；退出不持久化本轮进度。

复用范围：

- `FlashcardView`：正反面、3D 翻转、减弱动态效果、VoiceOver 和长释义布局。新增默认关闭的 `usesPlainSurface` 参数，正式学习保持原来外观，笔记本使用明暗自适应白卡。
- `StudyRating`、`StudyText` 和现有 `StudyCard/StudyWord` 展示数据；WordRow 直接适配，额外详情请求为零。
- 从 `StudyView` 抽出 `StudyRatingButtons`，正式学习和笔记本共用四档按钮及间隔显示；各自传入对应的评分闭包。
- 不复用正式 `StudyModel.rate`：它会调用正式 review 接口，影响排期。不复用 `StudyPreviousCardView`：其内容依赖已保存的正式评分与下次到期时间，不适用于本地自评。

布局参考 `/data/workspace/figma-speakup-parlo/parlo-values-20261208.md` 的大白卡、底部四难度和间隔提示。所有自定义颜色来自 Speaker `Tokens.Colors`，不引入 Parlo 色值。底部四按钮使用两列适配小屏幕与大字体；卡片正文可滚动。

## 验证与交接

`Tests/Notebook*.swift` 新增 22 个 XCTest，使用现有 XCTest/URLProtocol 基建和真实 APIClient，覆盖字段、筛选、计数、游标、五种操作、版本冲突、并发保护、账号隔离，以及练习网络请求只有只读取词、四档自评不改排期。源码与测试由现有 XcodeGen 目录规则自动收录，不修改 `project.yml`。

Linux 执行工程与资源校验 `python3 Scripts/validate_scaffold.py .`、变更 Swift 的 tree-sitter 语法解析和 `git diff --check`。首次校验因缺少 PyYAML 失败，随后在独立临时 Python 虚拟环境安装校验工具并通过；没有增加 App 依赖。

当前机器没有 Swift/Xcode/XcodeGen，因此未执行 Swift 类型检查、XCTest、模拟器或 archive；语法解析通过不代表 iOS 编译或 XCTest 通过。现有 workflow 不监听 PR，本次不触发发布 workflow、不合并 PR。合入方需在 macOS + Xcode 运行全量 XCTest，并验证：

1. 四类筛选与计数、空态、分页和网络失败重试。
2. 暂停、掌握、恢复、取消收藏、清除错词；两设备冲突与刷新失败后的禁用/恢复。
3. 点词真人朗读、真人失败回退 TTS、离页和后台停止。
4. 收藏/错词练习来源、超过 50 词的后续分页、四档按钮和重开；服务端排期及正式学习进度保持不变。
5. 小屏幕、辅助功能大字体、深色、VoiceOver 与减弱动态效果。
