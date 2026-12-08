# Phase 3.6：课文关联语法入口

基线已确认包含 `e0cdb61`；`feature/lesson-grammar-points` 在开发前快进合入 `origin/main` 的 `59112be`。

## 课文入口

课文的非盲听内容区独立调用 `GET /api/v1/lessons/{lessonId}/grammar-points`，使用现有 `GrammarPointSummary` 解码。请求不阻塞正文、阅读进度或音频。返回非空列表时显示“关联语法点”、各语法点标题和类别，并保留服务端顺序；返回空列表时不显示关联标题或详情入口。失败显示重试，返回课文重新读取，已删除的关联不会继续保留。

`GrammarPointLink` 从现有语法目录提取卡片与导航，复用 Speaker 令牌、`speakerCard()` 和 `GrammarDetailView`。语法目录仍保留首答/重试统计及提交后的刷新；课文列表仅显示类别，不额外读取个人成绩。关联关系只读，不调用关联的 PUT/DELETE；现有详情中的练习仍可使用。

每篇课文持有独立模型，切课由现有 `lessonId` 重建页面，慢响应不会串课。列表与详情均继承 `LessonsService` 绑定的登录会话，换账号后旧入口不能借用新 token。盲听时遵守课文既有图文隐藏规则，不展示关联知识点提示。

## ORDER 与 Web appendWord 复核

对照本机 `/data/workspace/english-learning/frontend/src/views/GrammarView.vue` 的 `appendWord`、`resetOrder`、答案 `v-model` 和 `submit`：

- 点选拼序一致：按点击的选项索引顺序，以一个普通空格拼接；同一索引不能重复点，相同文本的不同词块可以分别选择。
- 显式清空一致：同时清空索引和答案，之后可以重新点选。
- 发现并修复手工编辑后的差异：Web 保留已选索引，原 iOS 的 `updateAnswer` 会清空。现在手工编辑只更新答案，新增 `resetOrder` 专供清空按钮。例：先点 `I`，手工改为 `We`，再点 `go`，修改前 iOS 得到 `go`，修改后与 Web 一样得到 `I go`。再次点选会按已有索引重建文本，不把词块追加到手工文本后面。
- 提交入口一致：词块拼接和手输都使用同一答案字典，经 `submit` 调用 `POST /api/v1/grammar-exercises/{id}/attempts`，请求体仅有 `{answer}`，保留版本与幂等头。答案原文含首尾空白时也原样提交，标准化与评分仍交给后端。

这次只修复确认的编辑/清空差异，不改动拼序算法或评分链路。更新既有 ORDER XCTest，并新增“部分点选 → 手工编辑并提交 → 再点选并提交”的回归用例，同时检查手工删空保留索引、显式清空重置索引，以及手输和词块答案使用相同请求路径。

## 自动化覆盖与执行边界

`Tests/LessonGrammarPointsTests.swift` 新增 7 个 XCTest，使用现有 `NetworkTestHarness`、真实 `LessonsService` 和 `APIClient`，覆盖：

- 有关联显示入口，并通过相同语法点 ID 和子服务加载既有详情模型。
- 无关联隐藏入口，成功空列表不显示错误。
- Web 删除关联后的刷新隐藏旧入口。
- 网络失败移除旧入口，重试成功恢复。
- 挂起请求不阻塞另一课文，重复加载合并，取消后可以重试，课文数据不串页。
- 非法课文 ID 在发送请求前拒绝。
- 换账号后旧课文的关联与详情请求均取消。

请求断言同时检查 GET、准确路径、Bearer 鉴权、无查询参数和无请求体。

本机 Linux 已通过 `python3 Scripts/validate_scaffold.py .` 的全部工程与资源检查。Swift 文件使用现有 `.venv` 中的 Tree-sitter 做语法解析，`git diff --check` 检查补丁格式。这些检查不等于 Swift 类型检查、XCTest 或模拟器验收；本机没有 Swift/Xcode/XcodeGen，未执行 XCTest、Simulator 或 archive。

## macOS / iPhone 待验收

1. 打开已有关联的课文，看到“关联语法点”和标题/类别；点击每张卡片，确认打开对应的既有语法详情，返回后仍回到该课文。
2. 打开没有关联的课文，确认没有关联标题或详情入口；在 Web 删除原关联后返回课文，确认入口消失。
3. 模拟关联查询失败后重试，确认正文和音频正常使用；快速切换课文或账号，确认不会显示另一课文或账号的数据。
4. 检查盲听、大字体、深色、VoiceOver，以及从语法目录进入详情后的成绩刷新。
5. 在 macOS 按仓库既有配置运行全量 XCTest，确认实际执行且零失败，并保留 `.xcresult`；按既有交接流程验证 Release archive。本次只创建 PR，不合并、不触发发布 workflow。
