# 英语学习 · iOS

SwiftUI 工程骨架，支持 **iOS 16.0+、iPhone、竖屏**。Bundle ID 为 `com.englishlearning.app`，系统显示名称为「English Learning」。使用 XcodeGen 管理工程配置，不提交生成的 `.xcodeproj`。

当前包含登录页、Keychain 会话持久化、五个 Tab（首页 / 单词 / 聊天 / 课文 / 我的）、今日学习摘要、3D 闪卡与四档评分、拼写判定与纠错练习、生词本与词书管理、课程与课文目录、逐句阅读与音频播放、逐句听写与服务端判分、AI 聊天会话列表、场景新建、历史回看、文本/图片流式回合、跨设备会话同步、微信式语音输入与回复朗读、设计令牌、占位图标和 JSON/SSE 网络层。首页右上角可以进入设置并退出登录，不增加第六个 Tab；词典支持防抖查词、完整词条、词形变化、英美真人发音及 TTS 回落。没有第三方 iOS 依赖。

## 单词模块

「单词」页采用紧凑顶栏和双分段行，已学数、进度条、剩余数与「今日学习」范围菜单同行。学习正面的单词/音标区听音、下半区翻面；背面整卡听音，左上角 ⟲ 翻回。沉浸不翻面，整卡听音。卡片支持左右滑动、边缘 ‹› 切词及 3D 转场，四档评分钮加高。拼写提供居中释义、听发音、字母格与检查按钮，答对确认保存后自动下一词，答错揭示正确拼写与「忘记」评分。生词本、单词详情、词书管理与标签浏览同步采用紧凑布局。规格、状态保护与待执行的真机步骤见 [单词模块布局](Docs/word-module-layout.md)。

功能验收仅使用 `validate_scaffold` 与独立 `iOS XCTest` PR 流程；不触发 IPA 工作流，不以真机验收措辞描述自动化结果。下文早期阶段的打包交接记录不作为当前功能验收指令。

## S9 Kindle 式查词

课文中点词和点句均播放所在句；按住英文 200ms 显示高亮、两端扩选手柄及底部释义卡。卡片提供词条、音标、释义、翻译四页签、美英发音与共享生词本的收藏/掌握状态。查词自动收录，词组精确匹配并沿用有道兜底，整句使用课文译文与详解入口。关闭恢复阅读位置并继续播放。实现边界、测试覆盖及**尚待执行的真机验收**见 [S9 Kindle 式课文查词](Docs/kindle-lookup.md)。

## 当前课文目录与阅读布局

课程目录使用服务端 `lessonCount / completedCount` 和课文 `completed` 展示完成状态；整册完成要求总课数大于零且完成数等于总数。「本机打开过」继续使用账号隔离的本机历史。右上搜索可查课程名与课文名并直接打开课文，两级目录均提供三档分段筛选。

阅读详情隐藏主菜单，使用紧凑播放器、标题旁加载动画、上下分行的双语正文与句尾 ✦ 操作入口。最新行为、回归范围和待执行的真机步骤见 [课文紧凑布局说明](Docs/lesson-compact-layout.md)。本次验收仅使用 `validate_scaffold` 和 PR 的 `iOS XCTest`，不触发 IPA；下文早期阶段记录中的本机完成筛选和 IPA 验证流程不适用于本次修改。

## 目录

```text
App/                         App 入口、会话路由、401 监听、Tab 和胶囊导航栏
Core/
  Config.swift               API origin 配置
  DesignSystem/              Tokens、Dynamic Type 字体修饰器、通用空页
  Networking/                JSON / SSE 客户端、错误模型、401 通知与只读 token 协议
  Storage/                   KeychainTokenStore 与可写会话存储协议
  TTS/                       保守分句、Web 分组队列、流式音频、账号偏好与朗读状态
Features/
  Auth/                      登录页、登录/登出服务和会话状态
  Home/                     今日额度、到期摘要与学习入口
  Study/                    DTO、服务、学习状态、3D 闪卡与评分
  Wordbook/                 词书管理、选书设置、单词分页、搜索加词与移词
  Lessons/                  课程分页、逐句阅读、AVPlayer 与进度保存
  Chat/                     会话列表、场景创建、流式回合、失败重试、回复朗读与媒体回放
  Dictionary/               防抖查词、完整词条、词形展示与真人发音/TTS 回落
  Settings/                 服务端账号设置、时区乐观锁同步、本机朗读/口音偏好与登出
Resources/Assets.xcassets/    七组明暗颜色与占位 AppIcon
Tests/                       导航、网络、Keychain、认证、今日与学习状态测试
Scripts/                     资源生成、静态校验、未签名打包与 SideStore source 工具
.github/workflows/ios-ipa.yml  macOS 未签名 IPA 构建与 tag Release 发布
project.yml                  XcodeGen 配置、Info.plist 属性及共享 Scheme
```

## 在 Mac 上生成和运行

需要 macOS、Xcode 14.3+（含 iOS 16+ SDK，支持 XCTest 异步 expectation）、XcodeGen 2.38.0+。推荐使用当前稳定版 Xcode。

```sh
brew install xcodegen
xcodegen generate --spec project.yml
open EnglishLearning.xcodeproj
```

选择 `EnglishLearning` Scheme 和已安装的 iPhone 模拟器，然后运行。生成过程会写出 `Resources/Info.plist`，其显示名、竖屏设置、Scene 和启动背景都来自 `project.yml`，请直接修改 YAML。真机运行需要在本地指定自己的 Development Team，仓库没有绑定签名团队。

运行全部单元测试（包括网络层的 URLProtocol mock 测试，不访问真实 API）：

```sh
# 先列出当前机器实际安装的模拟器，用输出中的 iPhone ID 替换下一条命令的占位符。
xcodebuild -showdestinations -scheme EnglishLearning -project EnglishLearning.xcodeproj
xcodebuild test \
  -project EnglishLearning.xcodeproj \
  -scheme EnglishLearning \
  -destination 'platform=iOS Simulator,id=<已安装的 iPhone 模拟器 ID>' \
  CODE_SIGNING_ALLOWED=NO
```

测试检查五个 Tab 的顺序和 ID 唯一性，并覆盖 JSON 成功解码、401/500、请求编码、鉴权、错误分类、SSE 多事件和半行拼接、续传参数、取消连接及不自动重试/重连。新增认证测试覆盖真实 Keychain 存取/更新/删除、可访问级别、登录成功/失败/取消、防重复提交、启动恢复、持久化失败、登出 204/离线/错误、401 通知和旧凭据保护。所有网络测试使用 URLProtocol mock，不访问部署环境。

**当前开发环境为 Linux，未执行工程生成、Swift 编译、XCTest 或模拟器验证。现有手动 / tag workflow 会先在干净的 iPhone Simulator 上真实执行 XCTest、汇总结果并上传 `.xcresult`，通过后再执行 Release archive。它不监听 PR，创建 PR 本身不会产生编译结果；合入后由合入方触发 workflow 验证。**

## Tab 与“我的”导航（Phase 4.1）

底部固定为「首页 / 单词 / 聊天 / 课文 / 我的」，聊天居中、“我的”最右。沿用原有胶囊栏、Speaker 令牌、选中动画及 VoiceOver 选中状态。首页最上方的查词框入口推入现有词典页，支持查词和按标签浏览；词典沿用首页导航栈，由系统提供返回按钮和侧滑返回。课文查词采用 S9 的长按选词与底部释义卡，短按统一播放句子。

“我的”按顺序提供六个入口：学习历史（Phase 4.3 本机最近课文与各功能记录入口）、学习统计（StatisticsView）、我的生词（NotebookView）、导入提示（说明在 Web 端导入）、离线内容（说明离线下载尚未开放）、设置（SettingsView）。聚合页只负责导航，不新增后端接口、导入或下载操作；S5 已移除学习页重复统计入口，Notebook 快捷入口改为右上角「生词本」图标，首页设置入口继续可用。

`Tests/EnglishLearningTests.swift` 锁定五 Tab 的身份、标题及顺序，`Tests/AppNavigationTests.swift` 覆盖首页查词路由和“我的”六入口的顺序、唯一性与逐项路由映射。`python3 Scripts/validate_scaffold.py .` 检查工程和资源。当前 Linux 无 Swift/Xcode，单测执行、iOS 编译与实际 push/pop 交互尚需 macOS 验证，静态检查不代表这些验收已通过。

模拟器验收：依次点击五 Tab，确认页面与选中胶囊一致；首页打开词典，查词、浏览标签及词条详情，逐级返回首页；从“我的”逐个打开六入口并返回，确认导入与离线两种说明页没有导入或下载按钮；进入课文点词确认播句，再长按选词确认底部释义卡正常。另检查深色、大字体、VoiceOver 和减弱动态效果。

## 学习历史（Phase 4.3）

从「我的 → 学习历史」查看当前账号在本机最近打开的课文，直接观察 3.3 的 `LessonHistoryStore`，保留去重、最近在前和最多 100 条的规则。列表展示标题与「已完成 / 学习中」快照；无进度或版本不匹配时显示「仅打开过，无进度快照」。点击课文进入原阅读页，使用根页面共享的课文服务和课程 ID；返回后可继续浏览历史。

空历史显示引导文案和「选择课文」，点击回到课文 Tab 的课程列表。各功能记录始终可用：「聊天记录」切换到现有聊天 Tab 并保留会话状态，「我的生词」进入 Notebook，「学习统计」进入 Statistics。页面采用现有 Speaker 分组列表与设计令牌，不新增历史接口。

新增 8 个 XCTest 覆盖列表组装、导航 ID、三类状态、重开更新、100 条顺序、空态切换、换账号隔离、功能路由，以及通过真实阅读模型从历史行重新加载正文。Linux 的工程/资源检查和 282 个 Swift 文件语法检查通过；未执行 iOS 编译、XCTest 或模拟器点击验收。完整语义和人工验收步骤见 [学习历史说明](Docs/learning-history.md)。

## 设置同步（Features/Settings）

首页右上角进入设置，页面分为「账号设置（服务端）」和「本机偏好」。账号时区通过服务端在设备间同步；朗读前瞻及英美发音偏好继续使用原有的本机存储，按 API origin 和登录账号隔离，不上传到设置接口。

- **读取与展示**：每次进入设置页调用 `GET /api/v1/me`，也可下拉或点击「刷新账号设置」。展示 `username / timezone / dailyNewLimit / settingsVersion`；ID 保持字符串、版本保持 `Int64`，不经过浮点数转换。每日新词上限只读，不提供修改入口。
- **生效口径**：`timezone` 是当前有效时区；有 `pendingTimezone` 时显示待生效时区和原始 `timezoneEffectiveAt`，保留 ISO 8601 的 `Z` 或偏移量（`Z` 表示 UTC）。不根据设备时间切换生效状态，也不推算“次日零点”；刷新后以服务端最新返回为准。缺少待生效时间时明确提示刷新确认，不编造时间。
- **选择与提交**：可搜索系统 IANA 时区列表，额外保留服务端返回的当前及待生效时区。选择只修改草稿；点击保存才发送 `PATCH /api/v1/me/settings`，正文严格只有 `{timezone, expectedSettingsVersion}` 两个 camelCase 字段，版本来自最近一次服务端快照。成功后完整采用返回的 `CurrentUserResponse`，不自行增加版本或立刻把选择当作有效时区。选择当前有效时区可以取消尚未生效的变更。
- **冲突与不确定结果**：任意 HTTP 409 都显示「账号设置已被其他设备修改」，自动读取一次 `/me`，重置草稿为服务端值，不自动重放 PATCH。重新读取失败时保留冲突提示并禁止保存；用户手动刷新成功后，需要重新选择并主动提交。保存断网、取消或响应损坏时，同样先刷新确认，避免重复使用旧版本。刷新与保存互斥，快速连点不会并发写入。
- **会话与范围**：设置服务复用首页已注入的 APIClient，并绑定创建时的登录代次；换账号后旧服务不能借用新凭据，也不能接收旧会话的迟到成功响应。新增业务文件位于 `Features/Settings`，首页只做最小接线；不修改 RootTabView、Core、project.yml 或 workflow，不增加第三方 iOS 依赖。

新增 20 个 XCTest，位于 `Tests/SettingsServiceTests.swift`、`SettingsModelTests.swift`，并使用 `SettingsTestSupport.swift` 的独立夹具。测试复用 `NetworkTestHarness` / `MockURLProtocol` 和真实 APIClient，覆盖请求路径、Bearer、严格两字段正文与大版本、完整回执、pending 展示数据、409 自动刷新及失败恢复、并发与取消、账号隔离，以及本机偏好不进入服务端请求。新文件由现有 XcodeGen 目录规则自动纳入 App 和 XCTest target。

**验证交接**：Linux 的工程/资源静态校验与 Swift 语法解析不能证明 Swift 类型检查、XCTest 或 archive 通过。本次不合入或触发 workflow；合入后由合入方运行现有 `.github/workflows/ios-ipa.yml`，确认 `xcodebuild test` 真实执行、测试计数非零且失败为零，保留 `xctest-results` 中的 `.xcresult` 与计数摘要，再确认 Release archive 成功。人工验收覆盖：首次加载/断网重试、时区搜索、待生效展示与取消、两设备冲突及冲突刷新失败、到点后刷新、切换账号、本机偏好隔离、小屏/大字体/深色和 VoiceOver。

## 词典查词（Features/Dictionary）

从首页进入的词典页 提供输入、搜索中、无结果、网络错误与显式重试状态。输入停止 300 毫秒后查询，清空时不请求；输入变化取消旧任务，同时用请求代次阻止迟到结果覆盖新输入。搜索结果展示服务端词头、单一音标、首段简释，并为 `source == "youdao"` 标注「来源：有道词典」。词形还原、有道兜底和结果排序完全以服务端返回为准，不在 iOS 内实现第二套词库逻辑。

- **搜索契约兼容**：任务接口为 `GET /api/v1/words?q=...`；获准只读参考的 `VocabularyController.java` 与 Web `DictionaryView.vue` 当前仍使用必填 `query`。因此同一次 GET 同时发送等值的 `q` 和 `query`，由 `URLQueryItem` 编码，没有二次兜底请求。返回值是直接词条数组，`[]` 仅显示未找到结果，不推测有道是否配置或临时失败。
- **详情与 W1**：每次打开独立请求 `GET /api/v1/words/{id}`，保留字符串大 ID、`word / phonetic / definition / translation / pos / collins / oxford / bnc / frq / exchange / tags / source` 全部字段。中文和英文释义分区、分行展示，字面 `\\n`、`\\r\\n` 仅在展示层转换，DTO 原文不变。`exchange` 按服务端编码显示过去式、过去分词、现在分词、第三人称单数、比较级、最高级、复数、原形及多个变体；未知编码不猜测，完整原文可以展开查看。
- **W2 与回落**：优先 `GET /api/v1/words/{id}/pronunciation?accent=us|uk`，复用 Bearer 鉴权下载临时文件，使用系统 `AVAudioPlayer` 播放；下载、解码、开播或播放途中失败时，单次回落现有 `POST /api/v1/tts/speech`，只发送服务端返回的词头 `{text}`。TTS 失败显示重试提示，下一次点击重新从真人发音开始。主动停止、切换口音、离开详情、切 Tab、进入后台、拔出耳机或系统音频中断均停止播放；中断不触发 TTS，临时文件随播放结束或取消删除。
- **口音设置**：iOS 此前只有按账号保存的朗读前瞻开关，没有口音字段。本次在同一偏好记录增加英美音，默认 `us`，设置页和查词页共享，按 API origin + 登录账号隔离并在重新登录时恢复。旧偏好 JSON 自动兼容，未知口音回退美音且保留原前瞻开关。此偏好属于当前设备，不声称与 Web 或其他设备同步；TTS 合成声音继续遵循现有服务端配置，W2 的口音参数不扩展到 TTS 请求。
- **可复用入口**：`DictionaryLookupView(service:initialQuery:)` 接受外部选中的文本；`DictionaryWordDetailView(wordID:service:)` 接受已知词条 ID；`DictionaryResultRow` 与 `DictionaryWordContent` 是纯展示组件。此页依赖现有登录会话环境。课文和闪卡的长按接入仍待单独确认，本次没有添加对应手势。

`DictionaryServiceTests`、`DictionarySearchTests`、`DictionaryDetailTests`、`DictionaryPresentationTests`、`DictionaryPronunciationTests` 以及 `TTSReadingPreferencesTests` 新增共 32 个 XCTest，覆盖 URL 编码/参数兼容/Bearer、全部字段/null/大 ID、空结果/错误、W1 展示数据、词形解析、可控时钟防抖、迟到响应/取消/重试、W2 两种口音、发音失败回落/重复回调/停止、账号隔离和旧偏好迁移。网络由进程内 `URLProtocol` mock，播放器用可控句柄；新增文件由现有 XcodeGen 目录和 XCTest scheme 自动纳入，不增加第三方 iOS 依赖。

**协议核对边界与验证交接**：获准参考目录当前没有 W2 实现，也没有可确认的 Web 账号口音设置 API；W2 按任务提供的已部署音频接口接入。Linux 已完成工程/资源静态校验与 Swift 语法解析，未执行 Swift 类型检查、XCTest、模拟器或 archive。合入后由合入方手动触发 `.github/workflows/ios-ipa.yml`，确认真实 XCTest 非零执行且零失败、保留 `xctest-results`，并确认 Release archive 成功。真机还需确认已部署搜索参数兼容、词形还原、有道来源、字面换行、英美发音差异、断网/损坏音频回落、切页/后台停止、账号切换和大字体/深色外观。

## 词典按标签浏览（Phase 3.5）

从首页进入的词典页 的「按标签浏览词库」进入标签目录，展示原始标签名与服务端词数；点击标签进入词条列表，点击词条复用 `DictionaryWordDetailView`。原有详情、收藏/加入词书、真人发音与 TTS 回落继续使用既有实现。课文选词弹层保留原有入口，不额外展示共享词库目录。

- `GET /api/v1/word-tags` 解码 `{items:[{tag,wordCount}],message}`。标签不翻译、不改写大小写、不把考试标签或词频推断成职场分类；词数表示已导入的共享词条数。说明优先展示 `message`，缺失时使用相同统计口径的本地说明。一个词可能属于多个标签，因此不累加标签词数来估算词库总量。
- `GET /api/v1/words/browse?tag=<原始标签>&afterId=0&limit=50` 加载首屏，「加载更多」原样回传 `nextAfterId`。游标保留字符串以避免大 ID 精度损失，空页和不足 50 条的页面仍按服务端游标决定是否继续；重叠词条按 ID 去重，重复或循环游标停止翻页。「浏览全部词条」省略 `tag` 参数。
- 初始加载、空目录/空词库、网络错误、显式重试与下拉刷新均有独立反馈。翻页失败保留列表并重试相同游标，刷新失败重试 `afterId=0`；连点不并发翻页，刷新或离页后旧响应不能覆盖新状态。从详情返回保留已加载的词条和游标。请求复用现有会话绑定与鉴权。
- 页面使用 Speaker 颜色/间距/字体令牌、现有列表形态、按钮样式和 `DictionaryResultRow`。词典页没有 Figma 设计依据，本实现不对应特定 Figma 节点。本机没有 Web 仓库，两个新增接口按本任务已核对的后端契约实现。

新增 `Tests/DictionaryTagsTests.swift` 与 `Tests/DictionaryBrowseTests.swift`，覆盖标签/计数/说明、请求参数与鉴权、游标传递及错误重试、空页与去重、并发取消和旧会话，以及浏览词条进入既有详情并加入词书的 mock 网络链路。源码与测试由现有 XcodeGen 目录规则自动收录。

验证命令为 `python3 Scripts/validate_scaffold.py .`（仓库已有 `.venv` 提供 PyYAML）。本机 Linux 未安装 Swift/Xcode，XCTest、iOS 类型检查和模拟器验证仍需在 macOS 上执行，不能用静态检查替代。人工验收：核对标签原文及词数，选择超过 50 词的标签连续翻页，检查浏览全部、详情/加入词书/朗读、断网重试与返回列表；另检查深色、大字体和 VoiceOver。按仓库现行流程，由合入方在合入后手动运行既有 workflow，确认 XCTest 真正执行且零失败并保留 `.xcresult`，再确认 archive 成功。

## AI 例句（Features/Examples）

单词详情页与每条课文句子下均提供「AI 例句」入口，点击后就地展开说明、生成按钮和结果，不新增 Tab。每页共用一次 `GET /api/v1/ai/capabilities` 查询；`configured` 和 `examplesAvailable` 必须同时为 `true` 才能使用入口，否则置灰并展示服务端 `message`。能力查询失败可显式重试，不阻断原文阅读。

- **来源参数**：单词提交 `POST /api/v1/ai/examples {wordId}`；课文提交 `{lessonId,contentVersion,sentenceIndex}`，保持 camelCase、字符串 ID 和零基索引。缺参数、非法 ID、版本不在 1–100 或索引不在 0–199 时不发请求。实际内容、所有权、历史版本及句子是否存在仍由后端校验，不发送客户端拼接的原词或原句。
- **生成与缓存**：仅在明确点击「获取 AI 例句」后 POST，生成中禁用重复点击。展示原始 `status/message`；`ready` 时显示英文例句和中文译文，不假设固定三条。`cached=true` 才显示「已使用缓存，没有重复调用」。HTTP、断网、解码失败以及 `busy/unavailable/not_configured` 都可手动重试，无自动重发 POST。
- **与 Web 的明确差异**：参考 Web 当前允许未配置时请求旧缓存；本任务要求更严格，iOS 在能力 `configured=false` 时不发送例句 POST，即便后端可能有缓存。其余字段、缓存文案、私人缓存说明及「结果仅供学习参考」口径与 Web 对齐。
- **朗读与生命周期**：复用 2.4 `TTSReadingModel` 单句队列，只朗读所选英文，不拼接译文或预读其他例句。TTS 能力失败可重试。课文原音、课文 TTS、跟读、词典发音和例句朗读互斥；离页或进入后台停止声音。例句朗读独立于课文阅读位置。换来源、换版本或退出页面取消旧生成任务，旧结果不会写入新目标。
- **测试与验收**：`ExamplesServiceTests` 和 `ExamplesModelTests` 共 25 个 XCTest，使用真实 APIClient + URLProtocol mock，覆盖能力组合、两种入口请求、参数缺失、缓存标注、业务状态、错误重试、并发去重、取消、账号隔离和单句朗读。新文件由现有 `Features` / `Tests` 目录自动纳入，无第三方 App 依赖，也未修改 RootTabView、Core 或 project.yml。Linux 静态校验不能替代 Swift 类型检查或 XCTest；合入方须触发 `.github/workflows/ios-ipa.yml`，确认 XCTest 实际执行、零失败且包含上述测试，并确认 Release archive 成功。

手动验收建议：分别在单词详情和课文第 1 句展开、生成、再次获取并检查缓存标注；模拟能力关闭与断网后重试；生成中换句、退出再进入；切换原音、跟读与例句朗读，确认不叠音；检查长句、译文、VoiceOver 和大字号显示。

## GitHub Actions 未签名 IPA 分发

### 构建与发布规则

工作流：[`.github/workflows/ios-ipa.yml`](.github/workflows/ios-ipa.yml)。默认使用 `macos-26` runner，在日志中记录 Xcode / XcodeGen 版本，安装 XcodeGen 后从 `project.yml` 生成工程。

- **XCTest 静态双片**：PR 和 IPA 的 XCTest 先从本次检出的 `Tests/` 源码生成 `expected_ids`，按方法数将完整测试类稳定分到最多两片；每片使用一个 worker 和独立 Simulator。执行后会把真实 `.xcresult` ID、SHA、片号及工具链写入 manifest，由 Linux 汇总逐项核对预期 ID 的互斥完整覆盖。零测试、失败、跳过、缺片、错 SHA 或工具链不一致都会失败。
- **分片回退与产物**：静态扫描仅在派发前失败时回退为一次单机、无过滤 `full`，并把原因写进计划；执行阶段不自动补跑。`xctest-plan`、`xctest-results-{1,2}` 和 `xctest-manifest-{1,2}` 保留用于排查。纯文档变更只有在 `scope=smoke` 且 `skip_xctest=true` 时跳过 macOS XCTest。

- **XCTest 静态双片**：PR 和 IPA 的 XCTest 先由 Linux 从本次检出的 `Tests/` 源码生成 `expected_ids`，按方法数将完整测试类稳定分到最多两片；每片只使用一个 worker 和独立 Simulator。执行后会把真实 `.xcresult` ID、SHA、片号及工具链写入 manifest，由 Linux 汇总逐项核对预期 ID 的互斥完整覆盖。零测试、失败、跳过、缺片、错 SHA 或工具链不一致都会失败，不会通过总数相等掩盖漏测。
- **分片回退与产物**：静态扫描仅在派发前失败时回退为一次单机、无过滤 `full`，并把原因写进计划；执行阶段不自动补跑或重派。`xctest-plan`、`xctest-results-{1,2}` 和 `xctest-manifest-{1,2}` 保留用于排查。纯文档变更只有在 `scope=smoke` 且 `skip_xctest=true` 时跳过 macOS XCTest。

- **macOS runner 配置**：三个 macOS workflow（IPA、XCTest、Simulator 截图）的 job 都使用 `inputs.runner || vars.MACOS_RUNNER || 默认值`。可在仓库 Settings → Secrets and variables → Actions → Variables 中设置 `MACOS_RUNNER`，全局切换 runner 池；也可以在支持手动运行的 workflow 中临时选择 `macos-26`、`macos-26-intel`、`macos-15-intel` 或 `macos-15`。优先级是 **手动输入 `inputs.runner` > 仓库变量 `MACOS_RUNNER` > 各 workflow 默认值**；push/PR 触发时没有输入值，会自动回落到仓库变量或默认值。IPA 和截图默认值为 `macos-26`，XCTest 默认值为 `macos-15-intel`。
- **设备与架构说明**：工程的 deployment target 是 iOS 16.0+，因此 iPhone 13 属于支持的真机型号；Simulator 截图手动运行时可将机型填写为 `iPhone 13`（前提是所选 runner 镜像提供该 runtime）。runner 使用 Intel 还是 arm64 不改变真机归档目标：Intel runner 打包出的 IPA 同样是 arm64 真机包，不是 Simulator 包。
- **手动构建**：文件先合入默认分支 `main`，再进入 GitHub → Actions →「未签名 IPA 与 SideStore 分发」→ Run workflow，选择需要构建的分支。分支构建使用 `project.yml` 的 `MARKETING_VERSION`；手动选择 tag 时使用 tag 中的版本。两者都只上传 `unsigned-ipa` artifact，不发布 Release、不生成 source。
- **tag 发布**：推送 `v*` tag 会触发工作流；实际接受的格式是 `vX.Y.Z`，例如 `v0.1.0`。不接受 `v1`、前导零或 `v1.0.0-beta`。tag 必须指向已经包含 workflow 和脚本的提交。tag 数字部分覆盖 `MARKETING_VERSION`，`CURRENT_PROJECT_VERSION` 使用 Actions run number；IPA 内部版本和 source 版本因此保持一致。
- **未签名归档**：使用 `xcodebuild archive`、`generic/platform=iOS` 和 `CODE_SIGNING_ALLOWED=NO`，同时清空签名身份与团队。不使用要求签名配置的 `-exportArchive`，而是把 archive 内的 `.app` 放入 `Payload/`，用 macOS `ditto` 保留执行权限并生成 `unsigned.ipa`。
- **产物**：所有成功构建都上传 artifact，保留 14 天。tag 构建额外生成 `apps.json` 与 `icon.png`，随后在独立发布 job 中将三者附到 GitHub Release。Release 资产不受 artifact 的 14 天保留期限制。
- **权限与凭据**：构建 job 仅有 `contents: read`，发布 job 才有 `contents: write`。发布只使用 GitHub 自动注入的短期 `GITHUB_TOKEN`，不需要任何自定义 Secret；CI 不配置 Apple ID、证书、私钥或 provisioning profile。真正的设备签名由用户在 SideStore 中完成。
- **已有版本保护**：如果对应 tag 已有 Release，发布 job 会失败，不覆盖现有资产。请先检查失败原因和已有 Release / 草稿；不要为了重跑而随意移动 tag 或覆盖已公开的 IPA，通常应修复后发布新版本。

维护者确认手动构建可用后，可以发布版本（以下只是操作示例，本会话不会创建或推送 tag）：

```sh
# 先确保 main 已包含分发 workflow，再为确认要发布的提交创建版本 tag。
git switch main
git pull --ff-only
git tag -a v0.1.0 -m '发布英语学习 iOS 0.1.0'
git push origin v0.1.0
```

### SideStore source 地址

选择 **将 source 作为 GitHub Release 资产发布**，不维护 `gh-pages` 分支。首次成功发布公开、非草稿、非预发布的 Release 后，向 SideStore 添加这个固定地址：

```text
https://github.com/alan1-rgb/english-learning-ios/releases/latest/download/apps.json
```

`apps.json` 的应用名称、`bundleIdentifier`（即 Bundle ID）、营销版本、build number、最低 iOS 版本来自 **IPA 内的 `Info.plist`**，`size` 为实际 IPA 字节数。版本下载地址和图标地址固定到对应 tag，例如：

```text
https://github.com/alan1-rgb/english-learning-ios/releases/download/v0.1.0/unsigned.ipa
https://github.com/alan1-rgb/english-learning-ios/releases/download/v0.1.0/icon.png
```

固定 source 地址随 GitHub 的 Latest Release 更新，但每份 JSON 内的 IPA URL 不使用 `latest`，避免查询 source 与下载 IPA 之间出现跨版本混用。每份 source 只列出该 Release 的一个版本；旧版本仍可从对应 Release 页面手动下载。若仓库还有其他类型的 Release，应确保标记为 Latest 的 Release 同样包含这三份资产。

**尚未发布首个 Release、Release 仍为草稿、仓库转为私有，或 Latest Release 缺少资产时，该公开 source 地址不可用。** SideStore 不会继承浏览器中的 GitHub 登录状态，不要把 GitHub token 放进 source URL。Fork 后请将上面的固定地址替换为自己的 `owner/repo`；生成脚本会自动使用 workflow 所在仓库生成各资产 URL。

## 词书（Features/Wordbook）

从「单词」页进度行范围菜单中的「词书」进入，返回后保留原卡片与未确认评分。词书页只展示学习来源，不混入生词；卡片紧凑显示图标、名称、词数、启用开关、优先级与浏览入口。点名称进入详情查看来源、类型、标签、标识、来源版本及 ID，并可调整启用状态与优先级。浏览页右上问号收纳说明，真实共享词库标签以横滑胶囊呈现；筛选只返回当前词书的匹配词，因此部分共享标签可能无结果。词条采用词/音标同行与短释义，点击进入完整详情。

- **选书设置**：`PUT /api/v1/me/books/{bookId}` 同时提交 camelCase 的 `enabled` 和 `newWordPriority`，接受空正文 204。开关与优先级先本地响应，失败恢复两字段原值并提示。保存与列表刷新互斥，防止旧 GET 覆盖刚保存的设置。优先级限制为 0–1000；允许范围内的参考代码未说明数值的优先方向，界面不自行推断升降序。
- **创建词书**：`POST /api/v1/books` 只发送 `{name}`，名称去首尾空白，长度按 Java UTF-16 的 255 上限校验。201 后保留返回的 BookView 并 GET 刷新；若刷新失败，创建仍视为成功并关闭表单，避免用户误建第二本同名词书。创建本身不会自动启用。
- **单词分页**：`GET /api/v1/books/{bookId}/words` 每页 `limit=50`，仅按服务端 `nextAfterId` 续传 `afterId`；不会按页长或末行 ID 推断结束。重复词条去重、重复或循环游标停止继续加载。标签使用单个区分大小写的原始 token，筛选词条的 tags，不把词书 tags 当成筛选目录；切换标签清空旧行与游标，旧响应不能混入新页。释义复用 W1 的 `StudyText.readable`，字面 `\\n` 转换为换行，中文释义为空时回退英文定义。
- **本页搜索加词**：`GET /api/v1/words` 返回 WordView 数组。**契约兼容差异**：任务指定 `q`，当前允许读取的 `VocabularyController` 要求 `query`；客户端同时发送同值的 `q` 和 `query`，均通过 URLQueryItem 编码。搜索输入变化立即废弃旧结果，迟到响应不覆盖新查询。添加用无正文 PUT，204 后标记已加入、刷新当前词书首屏和词书列表；接口幂等且未返回新增数量，所以词数以 GET 为准，不自行加一。
- **移词语义**：DELETE 204 后即时移除当前行并刷新词书列表，失败保留原行；增删期间废弃在途旧页，防止已移除词条复活。确认框和页面均说明：**移除只改变新词来源，已学词条仍按原排期复习。** 不调用学习卡片删除或排期接口。
- **权限与生命周期**：公共词书可浏览和选用；界面只对 `type=custom` 显示成员编辑入口。BookView 不含所有者字段，这只是 UI 提示，实际编辑权限仍以服务端 owner 校验为准；拒绝时保留状态并显示错误。服务绑定创建时的登录会话，旧页面不能借用新账号凭据。
- **视觉与可访问性**：管理页采用紧凑卡片与独立详情，共用 Speaker 动态颜色和圆角；标签支持横向滚动，普通字号压缩列表摘要，大字号可换行，完整释义留在详情。选择反馈支持减弱动态效果。

`Tests/Wordbook*.swift` 通过现有 URLProtocol mock 与真实 APIClient 检查字段解析、搜索兼容参数、游标、筛选、选书回滚、新建刷新和成员增删状态；不访问真实后端。源码和测试由现有 XcodeGen 目录规则自动收录。外部只读参考限定为后端 `vocabulary/`、Web `StudyView.vue` / `study.ts` 及指定动画参考；这两个 Web 文件不含完整词书管理页面，本文不声称已核对范围外页面。

**验证方式**：运行 `validate_scaffold` 与 `.github/workflows/ios-tests.yml` 的独立 XCTest，保留测试计数和结果包；功能验收不触发 IPA。人工验收应覆盖：空词书与新建、元数据详情、启停和优先级失败回滚、超过 50 词的分页、标签切换及清除、搜索加词及重复添加、移词后列表与词数、已学词仍按原排期复习、深色与大字体。

## 口语任务、自评与完成历史（Features/SpeakingTasks）

从「聊天」页顶部的「口语任务」进入，沿用聊天页的导航栈和登录客户端，不新增 Tab。目录通过 `GET /api/v1/speaking-tasks` 加载完整模板，按 `category` 分组并保留类别和条目的服务端顺序；条目显示 `title`、`scenario` 摘要，以 `taskId` 合并完成次数与最近自评。历史首次加载失败显示「待加载」，不会误报为完成零次。

- **详情与点读**：展示完整 `scenario`、`goal` 和逐条 `patterns`，直接复用 `TTSReadingModel` / `TTSService` 单句播放；切句停止上一句，离页或进入后台停止朗读。TTS 不可用时仍可阅读和完成任务。列表已含完整详情，刷新模板仍调用任务列表接口，不构造不存在的单任务 GET。
- **自评口径**：沿用 Web「本次自评（1 = 需要帮助，5 = 独立流畅完成）」，默认 3，选项仅 1–5，不添加中间等级文案或机器评分。复盘笔记允许空字符串，最多 2000 个 UTF-16 单位；保留空格、换行和原始文本，超长时提示并禁用提交，不静默截断。
- **提交与幂等**：`POST /api/v1/speaking-tasks/{id}/completions` 只发送 `{templateVersion: task.version, selfRating, reflection}`，每次新练习生成 UUID `Idempotency-Key`。请求前锁定编辑与重复点击；成功后以服务端回执立即合并列表和历史，按记录 ID 去重。网络中断、取消、5xx 或损坏的成功响应保留原键与正文，使用「重试保存本次完成记录」确认；明确 4xx 解除待确认。409 清理旧请求并刷新模板，刷新失败仍禁止提交旧版；404 提示模板不可用。
- **历史与统计范围**：`GET /api/v1/me/speaking-task-completions` 当前最多返回最近 100 条，按真实时间倒序展示，同刻以十进制记录 ID 倒序排列；显示完成时的标题快照、本人自评、原始复盘和时间。次数只统计已加载的历史窗口，页面明确提示这一限制，不声称全量累计。历史中的旧版本及已移除任务记录仍可展示；空复盘沿用「未填写复盘笔记」。`targetPatterns` 快照按换行字符串解析，不当作句型数组。
- **状态与会话**：列表、详情和历史共享记录，POST 回执不会被迟到的旧 GET 覆盖；列表与历史页共用在途历史请求，切页取消一个等待者不会漏载。返回列表再进入同任务保留草稿及待确认键；缓存只存在当前模块内存，退出模块、登出或终止 App 后不持久化。所有请求及 TTS 绑定进入模块时的登录会话，不能借用新账号 token。

新增 `Tests/SpeakingTasksServiceTests.swift`、`SpeakingTasksModelTests.swift`、`SpeakingTaskDetailModelTests.swift` 和独立夹具 `SpeakingTasksTestSupport.swift`，通过现有 `NetworkTestHarness` / `MockURLProtocol` 与真实 APIClient 验证请求路径、Bearer、字段与 UUID、DTO/大 ID/可选字段、日期及时区、分组与合并、100 条窗口、不确定提交原键重试、重复点击与取消、UTF-16 边界、版本冲突恢复、历史请求切页与迟到响应、缓存复用及账号隔离。

只读参考后端 `tasks/` 与 Web `SpeakingView.vue`。新增功能源码放在 `Features/SpeakingTasks`，Study 仅添加入口与服务依赖；不改 `RootTabView`、`Core`、`project.yml` 或 workflow，不引入第三方 iOS 库。现有 XcodeGen 的 `Features` / `Tests` 目录规则自动包含新源码和测试。

**验证交接**：本机 Linux 仅执行工程/资源静态检查、Swift 语法解析和补丁格式检查，未运行 Swift 类型检查、XCTest、模拟器或 archive。合入后由合入方手动触发现有「未签名 IPA 与 SideStore 分发」workflow，确认 `xcodebuild test` 真实执行、测试计数非零且失败为零，并保留 `xctest-results` 中的 `XCTest.xcresult` 和测试计数摘要，再确认 Release archive 成功。人工验收覆盖：分组与空态、任务全文/长句点读、TTS 不可用与后台停止、1–5 自评、空白/超长复盘、连点与断网原键重试、版本更新及刷新失败、返回列表统计更新、任务历史/全局历史、深色/大字体/VoiceOver。本次创建 PR，不自行合入或触发 workflow。

## 语法学习与答题记录（Features/Grammar）

从「学习」页左上角「语法」进入，沿用 Study 的导航栈，返回后保留闪卡进度。语法列表按 `category` 分组、显示 `title`，支持空态与下拉刷新；以 `pointId` 合并个人汇总，分别展示首答和重试的正确次数、总次数及整数百分比。分母为零显示「未作答」，汇总缺失显示「暂无统计」；汇总请求失败仍可浏览语法点，并提示已有统计可能未更新。

- **详情和题型**：完整展示讲解、每条例句及译文、易错点和练习。`CHOICE` 提交选项原文；`ORDER` 可按索引点选词块并用空格拼接，也可编辑完整句子；手工编辑保留已选词块，之后再点选会按已有索引重建答案，显式「清空词块与答案」才同时重置两者，与 Web `appendWord` / `resetOrder` 一致；`FILL`、`CORRECT` 使用文本输入。选项按原数组全部展示，重复词块也可各选一次。题目 DTO 不持有标准答案，不在客户端判分。
- **提交和幂等**：`POST /api/v1/grammar-exercises/{id}/attempts` 仅发送 `{answer}`，每次新作答生成 UUID `Idempotency-Key`，并传当前题目的 `X-Exercise-Version`。开始请求前锁定输入和提交，成功后展示服务端 `correct`、`firstAttempt`、参考答案和解析，合并该题历史并重新读取个人汇总。网络、取消或响应解码失败会保留原键、原答案和原版本，用「确认上次提交」重放，避免结果不确定时重复计分；400/404 解除待确认状态。
- **版本冲突**：409 显示「题目已更新」并重新 GET 详情，清除旧草稿和旧回执。刷新失败仍锁住提交，须重试加载成功后才能答新题，不会自动把旧答案提交到新版。
- **历史与统计口径**：每题历史按实际时间倒序、同时间按十进制 ID 倒序，按记录 ID 去重并最多保留 20 条；每条显示作答时间、题目版本、首答或重试、正误、原答案、当时参考答案和解析。首答归属以服务端为准，旧版记录不占新版首答；个人汇总包含所有版本，重试不改写首答成绩，也不影响 FSRS。历史中的参考答案仅来自本人已有的作答记录。
- **课文关联语法（Phase 3.6）**：课文的非盲听内容区独立读取 `GET /api/v1/lessons/{lessonId}/grammar-points`，有关联时显示标题、类别和语法点卡片，点击进入现有 `GrammarDetailView`；无关联不显示标题或详情入口。查询失败提供重试，返回课文重新读取关联。卡片与语法目录共用 `GrammarPointLink` 和 Speaker 令牌，只读关联关系，不提供增删关联功能。详见 [Phase 3.6 验收说明](Docs/lesson-grammar-points.md)。
- **范围与会话**：服务绑定进入页面时的登录会话，旧页面不能使用新账号 token。语法源码放在 `Features/Grammar`，课文入口放在 `Features/Lessons`，测试由现有 `Tests` 目录规则收录；不新增第三方 iOS 库，不修改 RootTabView、project.yml 或 workflow，不增加 Tab。Core 仅扩展 `APIClient` 的 JSON 请求附加头透传，默认空字典使现有请求保持原样。

只读对照范围为后端 `grammar/` 与 Web `GrammarView.vue`；沿用 Web 的答案格式、版本首答、整数百分比和待确认提交规则。新增 XCTest 使用现有 `NetworkTestHarness` / `MockURLProtocol` 与真实 APIClient，覆盖 DTO、请求体和头、分组与汇总、空态与失败、提交与防重、409 恢复、原键重试、历史排序及跨版本数据；不调用真实后端。源码与测试均由现有 XcodeGen 目录规则自动纳入。

**验证交接**：本机 Linux 只能执行工程/资源静态校验、Swift 语法解析及补丁格式检查，不能证明 Swift 类型检查、XCTest 或 archive 通过。合入后由合入方手动触发 `.github/workflows/ios-ipa.yml`，确认真实 `xcodebuild test` 执行、测试计数非零且零失败，保存 `xctest-results` 中的 `.xcresult` 和计数摘要，再确认 Release archive 成功。本次不自行合入或触发 workflow。人工验收覆盖：列表分组和零答题显示、讲解/例句/易错点、四种题型、连点提交、断网确认、409 刷新及刷新失败恢复、超过 20 条和跨版本历史、返回列表汇总更新、切换账号，以及小屏键盘、大字体、深色和 VoiceOver。

## AI 聊天列表、历史与流式回合（2.6 / 2.7，Features/Chat）

对话 Tab 展示当前账号的会话列表，支持选择场景、历史回看、文本发送、语音输入、流式回复、失败重试与 AI 回复朗读。支持相册/拍照选图、上传重试及图文或纯图片发送；历史图片和用户原录音可查看、回放。图片草稿可删除，不提供服务端图片删除入口。

- **发送与状态**：`POST /api/v1/ai/conversations/{id}/turns/stream` 携带原始 `text`、有序的 `imageIds`（没有图片时为 `[]`）、默认 `replyLanguage=english` 和 `Idempotency-Key`；纯文字不提供 `audioId`，语音回合携带转写接口返回的原 `audioId`。服务能力与文本长度控制发送按钮，长度使用后端一致的 UTF-16 单位。界面状态为 `pending / streaming / done / failed`，其中 `done` 对应服务器 `completed`。等待动画采用参考图的暖色双星和柔光，支持减弱动态效果。
- **SSE 契约**：复用 `SSEClient` 的 POST 和 Bearer 支持。`delta` 必须只有字符串 `text`；其中是原始 JSON 分块，增量解析顶层 `reply` 后才呈现和朗读，`suggestion` 不预览。`reset` 必须为空对象，会清空预览解析器和 TTS 队列。`result` 的完整 Detail 是已落库权威结果；`error` 严格读取 `code / message`，映射对应 HTTP 状态。未知事件、畸形 payload 或缺少 result 的 EOF 均失败，不自动重连或自动重发。
- **轮次重试与草稿**：发送失败保留原输入和原键，用户随后修改输入框也不会改变原请求。未确认发送仍重放原 `turns/stream`，拿到正式结果后才转为轮次重试；已保存末轮使用 `POST /{id}/turns/{turnId}/retry/stream`，无正文、无新键。服务端 pending 租约有效时可能只返回 pending，页面保留处理状态并允许刷新或再次检查。上一轮未完成时禁止新增消息，重复点击不创建并发发送。
- **恢复与生命周期**：进入会话和返回前台启动 events 订阅，同时读取 GET 详情；订阅 ready 与 seq 缺口会再次全量对齐，合并时保护本端发送预览。下拉刷新仍可读取历史。GET 不含幂等键，不能根据同文消息猜测本地发送成功，因此未确认请求继续保留并可用原键确认。离页、切 Tab 和后台取消发送 SSE、订阅、退避等待、音频与 TTS，迟到响应按代次丢弃。列表模型在本次登录内缓存会话模型，返回再进入不会丢失草稿、请求键和订阅游标；App 重启后只恢复服务器 GET 历史，不承诺未发送草稿持久化。
- **回复朗读**：点击「朗读回复」可播放已完成回复或正在生成的预览。聊天显式使用队列 `.web` 模式：首组两句或完整长句达到 40 scalar，后续最多两句，只预合成下一组；不采用课文逐句模式。最终正文只追加尚未读入的尾部，若正式正文修正了预览则停止，避免重复或矛盾朗读。停止、reset、失败、新回合及离页都会清空队列。账号级「朗读前瞻一组」复用已有本地设置，默认关闭，每轮取快照。

- **接口与排序**：统一使用 `/api/v1/ai/conversations`。列表 GET 返回裸数组，按接口顺序展示，不按创建时间、标题或格式化日期再次排序；服务端当前按 `updated_at DESC, id ASC` 返回最近最多 100 个会话，没有分页参数。场景和能力的完整路径分别是 `/api/v1/ai/conversations/scenarios`、`/api/v1/ai/conversations/capabilities`。
- **能力门控**：能力未知、检查中、查询失败或 `configured=false` 时禁用新建，并说明原因、提供重新检查。`transcriptionAvailable`、`visionAvailable` 不控制本阶段的场景创建。列表和历史 GET 独立运行，AI 未配置时仍可回看。打开场景选择器会重新检查能力；空场景或场景读取失败时不能创建。
- **创建与重试**：POST 只发送 `{ "scenarioId": "…" }`，明确使用 camelCase，并携带必需的 `Idempotency-Key`。同一场景的失败/取消请求保留原键，关闭并重新打开选择器仍可重试；只有收到成功响应才释放该键。提交期间锁定按钮、场景选择及关闭手势。成功后关闭选择器并进入详情 GET，列表重新向服务器读取；较旧 GET 的迟到响应不能覆盖新列表。键仅保存在本次登录的内存里，不承诺跨 App 重启恢复。
- **历史与气泡**：详情中的每一项 `turns` 同时包含用户输入和 AI 回复，保持接口顺序，完整保留 `pending / completed / failed`，不按 `contextRounds` 截断。用户气泡只显示原文/转写、原录音和已有图片。时间以小字放在气泡内部，采用设备本地时区；DTO 只有轮次 `createdAt`，因此两侧共用该时间，不虚构 AI 回复完成时间。
- **建议与发音**：「表达建议」默认折叠，增量和最终快照不会自动展开，刷新保留用户选择。与 Web 一致，非空 `suggestion` 为最终建议的唯一展示来源，不重复拼接原始发音字段；没有最终建议的历史可回退到一份 `pronunciationFeedback` 和结构化 `pronunciationIssues`。旧字段缺省、null 或空数组均兼容，无建议时不虚构点评。用户气泡的展示模型始终不含发音字段。
- **媒体与会话隔离**：音频按点击下载，复用现有 AVPlayer；同页只播放一段，切录音、离页、切 Tab、进入后台会取消下载并停止播放。已有图片按可见行读取并生成受尺寸限制的缩略图，失败可重试。所有媒体根据附件 ID 构造本站 API 路径，通过 Bearer 下载为临时文件，不直连 DTO 的任意 URL；不新增第三方库。服务绑定创建时的登录代次，旧页面不能在换账号后使用新凭据。

本次外部只读参考限于后端 `conversation/`、Web 聊天页、`shared/domain/ttsPlaybackQueue.ts` 和指定动画参考图。POST SSE 的 `AiStream` 封装不在允许目录内，因此未读取；其事件契约由任务方补充确认，按该契约编写 mock 和解析实现。等待状态参考 `ai-loader-1-67.png`，不声称完成动画逐帧或像素级复刻。

`Tests/ChatServiceTests.swift`、`Tests/ChatListModelTests.swift`、`Tests/ChatHistoryTests.swift` 使用现有 `MockURLProtocol` 和真实 `APIClient` 覆盖列表字段与顺序、空/错误/刷新重试、场景/能力门控、camelCase 与 Bearer、创建幂等及重复点击、配置失效、旧请求取消、历史状态/大 ID/可选发音字段/建议归属、时间解析、媒体鉴权与下载取消、账号隔离和非法路径。`Tests/ChatTestSupport.swift` 只提供夹具和网络构造工具。新源码与测试自动纳入现有 XcodeGen 目录和 XCTest scheme。

新增 `Tests/ChatStreamTests.swift` 覆盖事件严格校验、错误映射、跨块 JSON/Unicode 解析、状态流转、缺失 result、reset、原键重放、retry 无正文、GET pending 恢复、编辑草稿不被旧结果清空、重复发送、取消和建议折叠/单一展示来源；`Tests/ChatReadingModelTests.swift` 用假合成句柄覆盖聊天分组、前瞻、预合成、短尾和清理；`Tests/SSEClientTests.swift` 补充 POST、401 和会话隔离。所有测试均自动纳入现有 XcodeGen scheme，不接真实后端。

本机 Linux 的工程/资源及 Tree-sitter Swift 语法检查不能证明 Swift 类型检查、XCTest 或 archive 通过。合入方需手动触发现有 workflow，确认 XCTest **实际执行、计数非零且零失败**，再确认 Release archive 成功，并保留 `xctest-results`。人工验收需检查：发送前等待动画、逐段回复、断线重试不新增同一消息、pending 刷新恢复、流式和历史朗读、停止/新回合清队列、前瞻开关账号隔离、建议折叠及发音单次展示、后台取消、深色与大字体。

## AI 聊天跨设备同步（Features/Chat）

当前可见会话通过 Bearer 订阅 `GET /api/v1/conversations/{id}/events`，详情继续使用 `GET /api/v1/ai/conversations/{id}`。这两个路径的 `/ai` 差异来自后端实际 Controller；复用现有 `SSEClient` 和登录代次隔离，不新增第三方库、Cookie 鉴权或后台连接。

- **订阅与生命周期**：每个会话模型只持有一条活动订阅，重复激活不会新建连接。使用 `SSEConnection.cancel` 显式关闭生产者，即使消费者正在等待 GET、解析失败或提前退出，也不会留下旧长连接。离页、切会话、切 Tab 和后台取消连接及重连等待，前台恢复携带最后成功应用的 `lastSeq`。不可见的旧页面忽略前台通知；旧连接和旧 GET 的迟到结果不能污染新连接。
- **事件契约**：`ready` 为 `{seq, reset}`；`turn-created / turn-completed / turn-failed` 为 `{seq, turn}`，其中 turn 是完整轮次 DTO；`turn-delta` 为 `{seq, turnId, text}`，text 是已解码的新增回复正文，空字符串清除该轮预览。它与发送 POST 的原始 JSON `delta` 使用不同解析器。seq 保存为 Int64，并校验后端要求的非负安全整数范围。
- **顺序与缺口**：旧序号及重复序号直接丢弃，只有成功全量对齐并应用事件后才推进游标。按任务要求，序号不连续时先 GET 对齐，再处理当前事件。后端 seq 是进程级分配，其他会话活动、发送者排除及丢弃临时 delta 也会产生正常跳号，因此该保守策略可能额外读取详情，不能将跳号等同于服务器丢失持久消息。
- **断线续传**：网络失败、EOF 或损坏事件按 1、2、4、8、16、30 秒退避，后续上限 30 秒；真正应用新事件后重置退避。`ready.reset=false` 的 seq 是服务端水位，不能提前覆盖本端游标，否则会跳过接下来的历史补发。每次 ready 都读取详情。400/401/403/404 停止自动重连，401 仍走现有登录失效通知。
- **64 条窗口**：服务端只缓存最近 64 条轮次生命周期事件，正文 delta 不缓存。是否超窗、通道过期或服务端重启由 `ready.reset=true` 决定，客户端不以 seq 差值推算窗口。reset 后先成功读取详情，再采用新的 ready 水位；全量读取失败保留旧游标重连。
- **防重与竞态**：GET Detail 不含 seq，合并时按 turnId 保留新轮次，并按 `pending → failed → completed` 防止正式状态倒退；同状态重复通知不追加气泡。发送 result 仍复用原本地气泡 ID。每个会话模型的 UUID 同时放入订阅 `clientId` 和发送/重试的 `X-Conversation-Client-Id`；服务器只排除本端正文 delta，生命周期通知仍会送达。本端发送尚未确认时，同文、同附件的新历史仅临时复用展示位置，保留原幂等键，不能当作请求确认。
- **临时预览与重试**：断线重连或 seq 缺口清除远端临时预览，避免把两次尝试或不连续正文拼接起来；本端独立 POST 流继续保留自己的预览。远端重试的空 delta 即使尚无正文也建立临时 pending，不能被旧 failed 缓存覆盖；新同步快照与终态通知负责结束该临时状态。本端已保存轮次 retry 断线时，保留刚发生的错误和预览，不能立即用旧 pending 历史掩盖失败。正在生成的远端文本可能只有重连后的片段，收到终态轮次后由完整落库正文替换。远端事件不会自动朗读，也不写入草稿。跨设备同步受服务端进程内广播能力约束，不承诺跨后端实例的持久事件日志语义。

新增 `Tests/ChatConversationSyncTests.swift`、`Tests/ChatSyncHistoryTests.swift`、`Tests/ChatSyncServiceTests.swift` 与 `ChatSyncTestSupport.swift`。测试使用可控 SSE continuation、可注入等待和现有 URLProtocol，覆盖解析及非法 payload、大 seq、轮次去重与状态前进、正文重置、seq 缺口及 GET 失败后游标保持、ready 后重放、窗口 reset、GET 期间事件缓冲、迟到 GET、退避上限与取消、前后台续传、本端发送与事件竞争、独立路径/Bearer/clientId/请求头、账号隔离及真实 SSEClient 取消。新文件自动纳入现有 XcodeGen 源目录与 XCTest scheme。

只读对齐来源限于后端 `conversation/` 的 `ConversationEventsController`、`ConversationEvents`、`ConversationDtos`、`ConversationService`，以及 Web `shared/api/conversationEvents.ts`、`shared/composables/useConversations.ts`。不读取目录外鉴权实现；Bearer 沿用 iOS 网络层已有约定。

**验证交接**：当前 Linux 没有 Swift、Xcode 或 XcodeGen，只能完成工程/资源及 Swift 语法静态检查，不能宣称 XCTest 或 archive 通过。合入后由合入方手动触发 `.github/workflows/ios-ipa.yml`，确认 `xcodebuild test` 实际执行、非零测试计数且零失败，保留 `xctest-results`，并确认 Release archive 成功。人工验收用同账号的两台设备打开同一会话，覆盖新轮次、逐段预览、失败/重试、来源端不重复、断网恢复、超过重放窗口、切会话/切 Tab/后台恢复及草稿保留。

## AI 聊天图片发送（Features/Chat）

键盘输入区提供「相册」与「拍照」，同一草稿累计最多 5 张。使用 iOS 16 `PhotosPicker` 有序多选和系统相机，不引入第三方 iOS 库；相册选择器只交付明确选择的照片，不申请整个相册权限。相机请求 `.video` 权限，未授权时说明原因并提供设置入口，受限或无相机时单独提示；后台/离页后的迟到授权不自动打开相机。`NSCameraUsageDescription` 配置在 `project.yml`。

- **本地处理与预览**：相册以系统交付文件导入，通过 ImageIO 降采样，拍照使用确认后的 UIImage；最长边限制为 2048 像素，应用方向、透明区域铺白底、重新编码 JPEG，不复制原图 EXIF/定位元数据。处理后的单图限制为 **5 MiB（客户端自设保护值，不是已核实的服务端上限）**。多选按用户顺序加入，累计超限提示且不替换已有图片。发送前可查看缩略图/大图并删除。
- **上传与进度**：选图完成后逐张 `POST /api/v1/ai/conversations/images`；multipart 只有 `file`，固定安全文件名 `image.jpg`、MIME `image/jpeg`，不使用 base64，不发送会话 ID 或幂等键。通过同一 APIClient 的任务 delegate 读取实际发送字节数，100% 代表请求体发送完成，收到合法 `id/url/contentType` 后才显示「已上传」。服务端限制或错误原样经统一错误层显示。删除只移除草稿；接口没有已核实的服务端删除操作，已上传文件不会因此删除。
- **失败与重试**：原 JPEG、本地身份、排列顺序及已成功上传的引用都保留。显式「重试未完成的上传」只重传失败/等待项；成功项不重新上传。单张导入失败不清空其他图片；取消上传或后台暂停不丢选图，迟到的结果不能复活删除项。所有图片上传成功前禁止提交回合。上传接口没有幂等承诺，断线后重试可能产生孤立上传文件，不声称客户端能清理它们。
- **随回合发送**：上传返回规范 UUID，按原顺序放入 `imageIds`，最多 5 个且不允许重复。支持纯图片：显式发送 `text: ""`，不能省略正文或使用 `null`。图文正文保留原始空白并遵守 2000 UTF-16 上限。发送时图片从草稿移交为不可变的回合快照，SSE 失败后在气泡中用原图片 ID/顺序、正文和幂等键重放，不重新上传。正式 failed/pending 结果则沿用服务端轮次 retry。GET 和 result 匹配同时核对正文、音频及有序图片引用；同文但不同图片不能误判为同轮。
- **能力与输入模式**：`configured` 与 `visionAvailable` 均可用时才能新增图片和发送图片回合，能力查询失败或丢失不会丢掉草稿；无图片时纯文字不受视觉能力影响。有图片草稿/正在导入时禁止切入自动发送语音，避免未确认图片被语音顺带发送；可以删除图片后恢复语音输入。
- **气泡与历史**：新回合立即使用保留的本地 JPEG；历史使用服务端 `turns[].images`，按原顺序显示单列或双列网格，点击进入可双指缩放/拖动的大图预览。沿用已有的按附件 ID 构建本站媒体路径和 Bearer 下载，不直连任意 DTO URL。历史下载仍做 1024 像素有界解码，预览不是原始照片无损查看。历史不因新发送的 5 张限制而被截断。正式完成后回合释放本地 JPEG 备份；草稿及失败请求只在本次登录内保留，不承诺 App 重启恢复。

本次只读外部契约来源限于后端 `conversation/`：`ConversationController`、`ConversationDtos.Send/Image/Turn` 与 `ConversationService`。该目录将媒体格式/体积限制与资源下载实现委托给范围外模块，因此未扩展读取、未把未知限制写成已确认约定；现有媒体下载路径继续复用 iOS 项目已实现的服务。不需要修改 workflow 触发方式。

新增 XCTest：`ChatCameraTests`、`ChatImageServiceTests` / `ChatImageUploadProgressTests`、`ChatImageInputModelTests`、`ChatImageHistoryTests`、`ChatImagePayloadTests`。覆盖相机权限与迟到回调、累计上限、multipart 原始字节/Bearer、真实字节进度计算、非法引用与纯图片请求、上传失败和取消的状态、成功项不重传、删除后迟到结果、回合原键重试/正式轮次 retry、图片归属匹配、视觉能力变化及图片降采样。网络全部使用 URLProtocol，不调用真实后端；mock 不制造真实上传进度，进度公式单独调用 delegate 验证。

**验证交接**：Linux 的工程/资源、脚本测试和 Swift 语法检查不等于 Swift 类型检查或 XCTest 通过。合入后由合入方手动触发 `.github/workflows/ios-ipa.yml`，确认 `xcodebuild test` 实际执行、测试计数非零且零失败，保存 `xctest-results`，再确认 Release archive 成功。本次不自行合入或触发 workflow。真机需补验：相册/iCloud/HEIC、5 张及超限提示、相机首次允许/拒绝/设置恢复、选图删除/放大、慢网上传进度、部分失败只重试失败图片、纯图片/图文、断线回合重试不重复上传、历史网格、后台取消、深色与大字体。

## AI 聊天语音输入（Features/Chat）

输入栏话筒切换「按住说话」与键盘。按住约 0.2 秒启动权限检查和 `AVAudioRecorder`，录制 AAC / `.m4a`；权限拒绝显示系统设置入口。录音时停止聊天音频和 TTS，显示真实音量波形、时长、取消及转文字目标，沿用 Tokens 的标准弹簧和 2 秒呼吸动画，支持减弱动态效果。

- **三态手势**：以按下时按钮坐标为基准，按钮上方 40 点进入选择区；横向比例 `<0.4` 为取消、`>0.6` 为转文字，中间含边界保持语音。松手原地上传语音，取消区删除本地文件，文字区仅回填可编辑草稿，不发送回合。小于 1 秒丢弃；120 秒上限按 Web 规则强制结束为语音，即使手指在取消或转文字区。系统触摸取消始终丢弃，不走发送。
- **二进制接口**：`POST /api/v1/ai/conversations/transcription`，multipart 只有 `file`，文件名固定 `recording.m4a`、MIME `audio/mp4`，不做 base64。最多 10 MiB，客户端超时 90 秒。默认 voice 路径由服务端选择 Gemini/ASR 并完成回落；文字模式显式 `?mode=text`，只走 ASR。本接口不支持上传幂等，失败只在用户重试时再次上传，不自行回落或自动重传。
- **结果与来源**：解析大写 `COMPLETED / FAILED / UNAVAILABLE`、`transcript / audioId / audioUrl / pronunciationFeedback / pronunciationIssues`。成功普通语音继续把原正文、UUID `audioId`、空图片列表和默认英文回复提交给现有 SSE 回合。用户气泡标注「语音转写」且不混入点评；AI 建议默认折叠，最终 `suggestion` 存在时不重复展示原点评。DTO 没有 provider/source 字段，客户端不猜测具体提供商，也不把发音建议称为精确评分。`transcriptionAvailable=true` 仅表明默认路由可用，文字模式仍可能返回 `UNAVAILABLE`。
- **草稿与重试**：转文字追加到已有键盘草稿并切回键盘，不创建回合。上传/转写失败保留原文件、操作模式，提供重试/丢弃；成功转写但暂时不能新增回合时缓存转写结果。回合发送失败保留同一个音频 ID、正文、幂等键和本机文件，重试不重复上传；确认服务端 failed/pending 后使用原轮次 retry。GET 不能仅凭同文或附件推断原请求已确认。普通语音发送不会清空键盘草稿。
- **文件与生命周期**：聊天使用不参与备份的 `Application Support/ChatRecordings/<进程UUID>` 独立目录，文件由独占对象管理；下次进程首次准备聊天录音目录时清理旧进程的 UUID 目录，不触碰课文录音或未知文件。松手读取录音器即时长度，避免用上次波形采样误判 1 秒边界。短录音、手势取消、明确丢弃、成功转文字、正式回合完成及本次登录模型释放时删除本地文件；失败/pending 保留。权限期间松手阻止迟到授权启动录音；后台、离页和音频中断保存有效录音待用户重试，不自动发送。异步上传取消后忽略迟到结果。会话列表缓存模型，因此返回会话可继续重试；不承诺 App 被杀后恢复未发送草稿。

对齐依据为允许只读的后端 `conversation/`、`speaking/`，Web `ConversationRecorder.vue` 与 `shared/domain/recordingGesture.ts`；视觉参考 `wechat-337-19311.png`、`wechat-337-19321.png`、`wechat-337-19331.png`、`anim-refs/voice-recorder-1-825.png`。iOS 松手后才上传完整录音，没有发送录音中的片段做实时文字预览；不声称像素级复刻。Web PR #55–#58 的远端核验情况见本次 PR 描述。

新增 `ChatRecordingGestureTests`、`ChatRecordingFileTests`、`ChatVoiceInputModelTests`、`ChatVoiceServiceTests`、`ChatVoiceHistoryTests`，用 mock 录音器、可控 continuation 和 URLProtocol 验证边界、权限迟到、取消/超时、文件删除与失败保留、multipart 原始字节、状态/结果解析、账号隔离、转文字不发送、语音原键重试及正式建议单次展示。测试由现有 XcodeGen scheme 自动纳入。Linux 静态检查不能证明这些 XCTest 或 iOS archive 通过；合入方须触发现有 workflow，检查实际执行的非零 XCTest 计数、零失败及 Release archive 成功，并保留 `.xcresult`。真机补验权限首次授权/拒绝恢复、长按滑动/滑回、录音中来电/后台、120 秒、离线重试、深色/大字体/减弱动态效果。

## 课文逐句跟读（Features/Lessons）

每句正文下方提供「跟读」入口。开启后，先申请麦克风权限，再录制当前句；停止后可回放、重录或「上传并转写」。权限拒绝时提供系统设置入口。`AVAudioRecorder` 生成单声道 AAC / `.m4a`，上传 MIME 为 `audio/mp4`；真实音量驱动波形，时长上限取服务能力与 120 秒的较小值。光晕/时长动画参考 `voice-recorder-1-825.png` 和 `voice-recorder-anim.json` 的 2 秒 ease-in-out，波形使用 Tokens 标准弹簧；开启“减弱动态效果”时停止这些动画。

- **能力门控**：`GET /api/v1/speaking/capabilities` 的 `transcriptionAvailable=false` 或查询失败时禁用跟读入口、显示原因并允许重试；历史数据和已录文件不会因能力查询失败被清空。
- **上传契约**：`POST /api/v1/lessons/{id}/recordings` 使用 multipart，只发送 `file / contentVersion / sentenceIndex / durationMs`。文件为 `recording.m4a`，使用标准 CRLF 和独立 boundary；参考句由后端按版本、索引提取。每份录音生成一个 `Idempotency-Key`，失败重试复用原键，重录成功才替换文件和键。大小限制取服务能力与 10 MiB 的较小值。
- **转写回填**：上传返回 201 `Recording` 后调用 `POST /api/v1/recordings/{id}/transcription`，最多等待 90 秒。接口通常同步返回终态；仅 `PROCESSING` 通过课文录音列表每 1.5 秒轮询，最多 40 次，不重复 POST。失败或超时保留本地文件和已有录音 ID，再次提交只重试尚未完成的阶段。
- **对照口径**：展示录音保存的 `expectedText` 快照、转写全文及「文本不同 / 转写缺少 / 转写多出」。固定说明为「仅比较转写文本与参考句的词序，不是发音评分」，不展示数字分数。后端公开 `WORD_EDIT_DISTANCE_V1`；指定的 Web 页面容器和 `sentencePanel.ts` 未包含高亮算法，后端分词实现也在允许参考范围之外，因此不声称逐项复刻 Web。iOS 本机差异使用逐词编辑距离，忽略大小写和单词间标点，保留词内撇号、统一弯直撇号；任一边超过 512 词只展示全文，防止无界内存分配。
- **历史归属**：`GET /api/v1/lessons/{id}/recordings` 返回最近最多 100 条；面板按 `lessonId + contentVersion + sentenceIndex` 筛选，并可展开每份录音的原句与转写。旧版本相同索引不会混进当前句。历史音频不自动下载；回放按钮播放当前句的本地录音。
- **声音与生命周期**：录音/本地回放开始前停止原音频及 TTS；切句、离页、切 Tab、后台或音频中断时停止录音/回放。迟到的权限、上传、转写响应不能重启录音或覆盖新句；权限弹窗自身造成的短暂 inactive 不取消正在申请的权限。同一登录内复用每篇课文的草稿，返回目录再进入仍可重试。录音保存在不参与备份的 Application Support 子目录，网络失败不删除；重录成功会删除被替换的本地文件。本阶段没有跨重启的草稿索引或离线上传队列，不承诺 App 重启后自动恢复未提交草稿。

`Tests/LessonSpeakingServiceTests.swift` 使用真实 APIClient 与 URLProtocol 核对 multipart、Bearer、幂等键、DTO、边界和会话隔离；`Tests/LessonSpeakingModelTests.swift` 通过 mock 录音器/服务验证状态流转、失败重试和并发迟到响应；`Tests/TranscriptComparisonTests.swift` 覆盖差异计算。测试由 XcodeGen 的 `Tests` 目录自动纳入现有 XCTest scheme，无需新增依赖或修改 workflow 触发方式。

Linux 仅能完成工程/资源与 Swift 语法静态检查；真实 XCTest、Release archive 与系统音频行为需在 macOS/iPhone 验证。合入方手动触发现有 workflow，确认 `.xcresult` 有实际执行且零失败，再确认 archive 成功。人工验收还应覆盖：首次授权/拒绝后设置恢复、录音中来电与后台、最大时长、回放/重录、断网后原文件重试、PROCESSING/UNAVAILABLE、不同版本同索引的历史过滤，以及深色、大字体和减弱动态效果。

## 句子流式 TTS

`Core/TTS` 不引入第三方 iOS 库。`TTSSentenceSplitter` 只输出已经确认的完整句子；`TTSPlaybackQueue` 默认采用 Web 的首组“两句或 40 个 Unicode scalar”、后续最多两句、只预合成下一组的规则。句末标点、连续标点和闭引号需等后续字符或 `final` 才确认；长半句不会因达到 40 字符而被截断。停止后的追加、旧组的完成事件都不能重启队列。

- **Web 对齐依据**：允许读取的 `ttsPlaybackQueue.ts`、`useReadAloud.ts` 和 `ttsSentences.test.mjs`。测试包含该 Web 测试集全部 37 个明确输入/期望，以及每个合法 Unicode scalar 分块位置。未读取未授权的 `ttsSentences.ts`；Swift `String` 不能携带孤立 UTF-16 代理项，因此不复制 Web 的非法代理对拆分方式。网络音频使用字节流，与文本分句无关。
- **课文的最终规则**：有绑定音频时继续使用原播放器和 `startMs` 定位；确认没有媒体时，整篇朗读按服务端课文行逐句入队，一句一组，并预合成下一句。点句可单句 TTS，长按也提供单句朗读入口。课文模式保留原始行索引，播放器实际启动时才更新共用的当前句/高亮状态；不估算组内时间。媒体查询失败时提供原有重试入口，不当作无媒体。
- **与 Web 的接入差异**：当前 Web `readAloud` 的课文仍使用单次请求，Web 两句队列用于聊天。按本任务补充定案，iOS 课文使用明确的单句模式，通用队列的默认模式仍对齐 Web，供后续聊天复用。
- **传输和播放**：`GET /api/v1/tts/status` 只读取 `configured`，false 或查询失败时禁用朗读按钮并提示，正文仍可阅读、定位。`POST /api/v1/tts/speech` 仅发送 `{text}`，沿用 iOS Bearer 会话；文本和凭据不放进 URL。响应校验 HTTP 与 MP3/WAV MIME，按 4 KiB 增量送入系统 `AudioFileStream` / `AudioQueue`，首段可解码音频到达后即可播放。网络总时限 25 秒、每组最多 25 MiB；不保存离线音频。EOF 只关闭输入并排空音频队列，声音真正结束才换句。
- **取消与优先级**：停止、换句、重新整篇朗读、切课文、切 Tab、退后台会取消当前/下一组的下载和声音，旧回调由轮次与组身份共同隔离。原课文音频开播时优先取消 TTS；暂停音频的迟到 tick 不覆盖朗读高亮。
- **账号设置**：设置页“朗读前瞻一组”默认关闭，每轮开始时快照；开启后首组只等下一组开始合成，全文结束也会放行。现有 iOS token-login 不含账号 ID，采用 API origin + 成功登录的精确用户名摘要作为本地偏好键，并用 token 的 SHA-256 摘要绑定启动恢复记录；不存储原 token。退出保留账号选择。首次升级的旧会话若没有账号映射，先用默认关闭，下次重新登录建立映射。不同用户名拼写按不同本地命名空间处理；将来登录接口提供稳定账号 ID 后可迁移。

`Tests/TTSSentenceSplitterTests.swift`、`Tests/TTSPlaybackQueueTests.swift` 覆盖分句和 Web 分组时序；`Tests/TTSServiceTests.swift`、`Tests/TTSReadingModelTests.swift`、`Tests/TTSReadingPreferencesTests.swift` 用 mock 网络/播放器覆盖增量传输、播放闸门、EOF 与播完区分、取消、超时、401、能力状态、逐句预合成、高亮和账号隔离。测试由现有 XcodeGen `Tests` 目录自动纳入 scheme，无需修改 workflow 触发方式。

本地 Linux 只能运行工程/资源与 Swift 语法静态校验，不能证明 Swift 类型检查、系统音频行为或 XCTest 成功。合入方需手动触发现有 workflow，确认真实 XCTest 通过且 Release archive 成功；模拟器/真机还需试听 MP3/WAV 首块播放、网络慢流、最后一句完整播完、切页立即停止和音频/TTS 切换。

## 使用 SideStore 安装与续签

> `unsigned.ipa` 是未签名安装包，不能直接点击安装，也不是 App Store / TestFlight 分发包。安装需要自己的 Apple ID 和 SideStore 在设备端重新签名；它与应用内登录的英语学习账号无关。

### 首次准备

1. 使用 **iOS 16.0+ 的 iPhone**，按 [SideStore 官方安装文档](https://docs.sidestore.io/) 完成 SideStore 本体安装、设备配对文件和其要求的 VPN 配置。首次安装 / 配对通常需要 Mac 或 Windows 电脑；本仓库只提供应用 IPA，不提供 SideStore 本体或配对凭据。
2. 按官方引导在 iPhone 设置中信任相应开发者，并在需要时开启「开发者模式」。不要下载或信任来源不明的企业证书。
3. 建议使用**自己持有的备用 Apple ID（Apple Account）**，在 SideStore 中登录并完成 Apple 要求的验证。不要借用共享账号，也不要把密码、双重认证验证码、配对文件上传到本仓库、GitHub Actions 或 issue。

### 方法一：添加 source

1. 在 SideStore 的 Sources / 来源管理页面添加上述固定 `apps.json` 地址。不同 SideStore 版本的按钮位置可能不同，以当前客户端为准。
2. 刷新来源，找到「English Learning」，查看版本后安装。SideStore 会下载对应 Release 的 `unsigned.ipa`，并用你配置的 Apple ID 签名。
3. 以后刷新来源检查更新；安装新版本与为已安装版本续签是两件不同的事。

### 方法二：手动导入 IPA

1. 在 [GitHub Releases](https://github.com/alan1-rgb/english-learning-ios/releases) 下载 `unsigned.ipa` 到 iPhone 的「文件」App。
2. 如果只是验证手动构建，登录 GitHub 后从对应 Actions run 下载 `unsigned-ipa` artifact ZIP，**先解压外层 artifact ZIP**，找到里面的 `unsigned.ipa`；不要解压 IPA 本身，也不要把 artifact ZIP 当成 IPA 导入。
3. 在 SideStore 的 My Apps / 我的应用页面使用「+」或导入入口选择 `unsigned.ipa`，等待签名安装。若 source 添加失败，也可以使用此方法。

### 7 天续签与常见限制

- 普通免费 Apple ID 的开发签名**通常只有 7 天有效期**，从签名时起计算，而不是从 Release 发布时起计算。应在到期前打开 SideStore，按官方要求启用其 VPN、满足网络条件，在 My Apps 中执行 Refresh / Refresh All，并确认剩余有效期已更新。
- 不要完全依赖后台自动刷新；系统后台限制、网络、VPN 或 Apple 登录验证都可能使刷新失败。签名过期后应用可能无法打开；若 SideStore 自身也过期，可能需要用电脑重新安装 SideStore，再按官方恢复流程处理。不要为排障先删除 English Learning App，以免丢失本地数据。
- 免费账号通常有最多 **3 个活跃侧载 App** 的限制（SideStore 本体也占用名额），还可能遇到 App ID 注册配额。具体限制以 Apple 和 SideStore 当前提示为准；不要把配额错误误判为 IPA 构建失败。
- 源码中的 Bundle ID 为 `com.englishlearning.app`，SideStore 在重新签名时可能调整应用标识或 Keychain 访问权限。尽量使用同一 Apple ID 和同一安装方式更新；更换签名身份或重装后可能需要重新登录英语学习账号。

### 合入后的验收与本地校验

本次交付**不等待、不触发 CI**。合入方需在 workflow 文件进入 `main` 后依次验证：

1. 手动运行 workflow，确认 XcodeGen 生成、真机 Release 归档、未签名打包和 artifact 上传全部成功；解压 artifact，检查 IPA 的 `Payload/EnglishLearning.app`。
2. 对包含此 workflow 的提交推送一个新的 `vX.Y.Z` tag，确认 Release 附带 `unsigned.ipa`、`apps.json`、`icon.png`；确认 source 的版本、Bundle ID、文件大小和下载 URL 与真实 IPA 一致。
3. 在未登录 GitHub 的环境打开固定 source 和版本下载地址，再在 SideStore 上验证添加来源、手动导入、签名安装、启动和 Refresh。Linux 静态校验不能证明这些真机步骤成功。

分发脚本的本地测试只依赖 Python 3 标准库：

```sh
python3 -I -m unittest discover -s Scripts -p 'test_distribution.py' -v
bash -n Scripts/package_unsigned_ipa.sh
git diff --check
```

测试覆盖二进制 / XML plist、版本和 URL 一致性、真实文件大小、非法 tag、模拟器产物、缺失字段、重复主 App、签名资料拒绝和 CLI 不覆盖已有文件。在 macOS 上额外执行使用合成 App 的 `ditto` 打包测试，检查 `Payload` 布局、执行权限、带空格路径和临时目录清理；Linux 会明确跳过该项。**这些测试不编译 Swift，不替代真实 archive、XCTest 或 SideStore 验证。**

## 今日与学习闪卡

首页展示服务器的 `newWordsUsed / dailyNewLimit`、`localDate / timezone` 和 `/study/due` 的到期数量。后端每页上限 100 且没有总数字段，到期列表满页显示 `100+`，避免把分页长度当成准确总数。今日学习与到期复习共用学习 Tab 的模型，同范围返回时保留当前卡与翻面状态。

- **数据契约**：`StudyMapper.QueueRow`、`ReviewService.Queue / Preview / Result`、`StudyRequests.Review` 是学习模型依据；经确认补充读取 `VocabularyController.word` 与 `VocabularyMapper.WordView`，逐卡用 `/words/{id}` 读取音标、释义和词性。后端与 Web 闪卡均无例句字段/区域，因此按确认后的范围不显示例句区。
- **四档评分**：`Again / Hard / Good / Easy`，中文分别为“遗忘 / 费力想起 / 正常回忆 / 轻松回忆”。间隔使用预览的 `due - lastReview`，先按秒四舍五入，再按 Web 阈值换算为“秒后 / 分钟后 / 小时后 / 天后”，不依赖手机当前时间。
- **请求与重试**：`POST /api/v1/reviews` 发送 camelCase 的 `wordId / expectedVersion / rating`，版本取 `preview.version`。每次逻辑评分生成一个 UUID 放入 `Idempotency-Key`；网络失败、5xx 或成功正文损坏时保留原答案和 UUID，只允许“重试原提交”。同一模型未确认前不能刷新丢弃该答案。400 清除无效请求；404/409 撤销旧预览并重新读取，要求重新确认评分。
- **交互与进度**：点按绕 Y 轴 3D 翻面，背面显示评分；异步提交保留整卡，只锁定评分及会丢弃当前答案的操作。成功后滑到下一张并回到正面；进度表示当前已加载任务的完成数/总数。每批耗尽后重读服务端队列，追加后续任务；读取为空才显示完成态，读取失败不假报完成，也不重交已成功评分。
- **调度关闭**：首页保持学习入口并提示“自动调度尚未开启，暂时无法评级。可先选词书、查词或查看计划。”；学习页仍可浏览词详情与翻面，不请求 preview，不允许评级。
- **动画依据**：`flashcard-3d.json` 的 `1:88 ↔ 1:89` 和 `swipe-flipping-cards.json` 的 `21:936 → 21:937` 均为 `EASE_OUT / 300ms`。翻面为 180°，卡片基准 300×400、圆角 16；退出位移按首张参考帧中心差 `(-400.1032, 68.1796)` 与屏宽 390 归一化，倾角 `-19.4845°`。Y 轴、透视 0.45 与新卡右侧滑入是 iOS 适配值，参考文件没有规定透视。开启“减弱动态效果”时立即切换。

新增 mock 网络测试位于 `Tests/StudyModelTests.swift`、`Tests/TodayModelTests.swift`，测试 JSON 夹具位于 `Tests/StudyTestSupport.swift`。覆盖队列/到期范围/详情/预览、翻面、四档评分、camelCase 与 preview 版本、UUID 唯一性和重试复用、重复点击、取消、版本冲突、响应损坏、空队列、续读、摘要失败保留与间隔舍入边界。它们复用真实 APIClient 与 URLProtocol，不访问真实服务。测试执行方式见前文 `xcodebuild test`。

本次 Linux 校验通过工程与资源静态检查及 Swift 语法解析；**未执行 Swift 类型检查、XCTest、模拟器或 archive**。合入方需在 macOS 执行测试，并按现有手动 workflow 验证 Release archive。真机/模拟器需确认小屏幕和大字体布局、点按翻面、评级期间翻看、下一张动画、失败重试、关闭调度与切换账号。待确认评分只保存在当前登录的内存中，退出登录或终止 App 不保留；本阶段未实现 Web 的离线持久化队列或后台任务调度。

## 拼写练习（Features/Study）

单词页顶部提供「闪卡 / 拼写」分段切换，两种模式共用队列、完成数和当前词。同范围刷新与收键盘保留尚未检查的输入；明确切词、切模式或离开页面清除未判定草稿。首次答案冻结后和正式提交待确认时禁止切词、切模式、切范围或刷新，离开也保留冻结答案与幂等请求，返回可以继续确认原成绩。

拼写交互按以下顺序进行：

1. **题面**：居中显示 `translation`，空白译文退回 `definition`；两者皆空时提示切换闪卡。提供「听发音」和字母格输入，检查前不显示单词拼写或音标。ECDICT 字面 `\\n / \\r\\n` 转为真实换行，`\\t` 转为空格；字母格只改变显示方式，原始输入不改写。
2. **首次检查**：点击「检查拼写」后立即冻结首次输入，发送 `POST /api/v1/study/spelling/practice`，正文只有 `{wordId, answer}`，不带正式评分幂等键。只有服务端返回匹配词条的 `correct` 后才揭晓对错与正确拼写；不以本地字符串比较冒充服务端判定。空答案由服务端判错，超过后端 255 个 UTF-16 单元限制的输入不能发送。
3. **首次正确**：自动按 `Good` 正式保存，服务端确认后进入下一词；保存失败留在当前卡，使用原答案和原幂等键重试。
4. **首次错误**：不显示难度选择，正式评级固定为 `Again`。可以反复输入纠错并调用 practice；纠错成功或失败均不改变首次答案、首次判定、完成数和排期。纠错是可选的，不阻止用户直接进入下一词。
5. **正式保存**：「下一词」发送 `POST /api/v1/study/spelling`，正文严格为 `{wordId, expectedVersion, answer, rating}`，版本取 `preview.version`，答案取首次原始输入。每个逻辑提交生成一个 UUID `Idempotency-Key`。服务端确认词条、版本、评级和 `firstCorrect` 后滑到下一张；最后一张后继续读取后续队列，读空才显示完成态。
6. **浏览与回看**：未检查的拼写可以左右切词，清除当前草稿但不计分、不删除跳过卡。队列起点的上一词和范围菜单可打开最近已保存词条的只读回看，显示正式评级与实际复习间隔，不提供重复评分入口。

接口仍沿用 `StudyRequests.Spelling / Practice` 和 `ReviewService.Result / PracticeResult`。iOS 页面采用「正确自动 Good 保存；错误展示正确答案与 Again 评分，可选纠错」，首次答案冻结和正式保存协议保持一致。

**失败恢复与防重**：首次 practice 的网络失败、取消、5xx、响应损坏只允许重判冻结的原答案；400 允许修改输入，404/409 释放失效卡状态并重读队列。正式提交的网络失败、取消、5xx、坏响应保留原正文和 UUID，后续只能「重试原提交」；400 撤销预览并允许重新读取，404/409 清除失效轮次并重读。按钮在请求期间短暂锁定，卡片不替换成全屏加载态。延续 2.1 的内存待确认策略：不新增离线持久化、第三方 iOS 库或系统后台任务，退出登录/终止 App 后不保留未提交成绩。

**移动端呈现**：拼写卡按剩余屏高伸缩，释义居中、长字母格可横向滚动，保留系统输入框的光标与粘贴能力；点击卡外收键盘不清输入。结果同时使用对错色、图标和文字，检查与保存采用大按钮，卡片边缘提供切词。错误评分显示服务端预览间隔，回看显示正式结果 `dueAt - reviewedAt`。切卡使用 3D 转场并支持减弱动态效果。

新增 `Tests/SpellingModelTests.swift` 的 22 个 XCTest 使用 `StudyMockServer → URLProtocol → APIClient → StudyService` 的实际请求链路。覆盖模式/范围/刷新状态、释义清理、首次判定、纠错隔离、三档正确路径和首错 Again 路径、请求正文及幂等键、重复点击、取消与失败重试、业务拒绝恢复、旧会话和队列耗尽。它们与现有闪卡测试共用夹具，不访问真实 API。

当前功能验收只使用 `validate_scaffold` 与独立 XCTest，具体计数和运行链接记录在 PR。真机步骤见 [单词模块布局](Docs/word-module-layout.md)，包括小屏键盘、字母保留、正确自动下一词、错误 Again、断网重试和深色外观；自动化通过不代表已完成真机验证。

## 配对练习（Features/Matching）

从「学习」页正文的「配对练习」进入，沿用 Study 导航栈，不增加 Tab，也不清除闪卡队列或待确认评分。选择 `today / favorite / mistaken / book` 四种来源和 8–12 任意整数数量，默认 `today / 10`；指定词书时复用 `WordbookService` 的 `GET /api/v1/books`，未启用的可访问词书也可用于配对。

- **取题契约**：每局重新 `GET /api/v1/matching/round?source=...&count=...`，仅 `book` 来源传 `bookId`。响应为 `{items: [{id, word, meaning}], requestedCount, availableCount}`；ID 原样保留为字符串，释义直接采用 Matching DTO，不另查词典。服务校验请求范围、正 Long 词书 ID、响应数量一致性与重复 ID。
- **数量不足**：`availableCount` 是本次候选池筛选后实际挑出的数量，上限为请求数量，不是词书总词数。8 个以上但不足请求量时按实际题量开局并提示；少于 8 个时，后端 `items=[]`，页面提示当前数量和至少 8 个的限制，不虚构题目或空局完成态。
- **配对规则**：两列独立洗牌；若整列次序相同则旋转释义列，与 Web 一致，不保证每一行都错开。可先选任意一侧，同侧再点取消或改选。两侧选齐后只按 ID 判定，成功标记并禁用对应卡，失败只累计一次错误，每次尝试后清空选择。匹配后的卡保留位置，长释义可换行滚动。
- **提示与计时**：错配后可以立即继续，不设锁定期。Web 的提示由下一次尝试覆盖；iOS 按本任务增加 **800ms 非阻塞提示**，使用独立提示 ID 防止旧清理任务抹掉新错误。题目就绪即按单调时钟计时，网络等待不计入；每 200ms 更新显示，向下取整为 `mm:ss`，最后一对成功时冻结精确耗时。后台不额外暂停计时；离开页面或切 Tab 清除本局。
- **重开、缓存与账号隔离**：进行中可结束后更换配置，也可直接重新抽词；取题中或进行中禁改配置。重开清除旧卡、选择、时间、错误和提示，必须重新 GET，失败不会回用旧题。沿用现有 `reloadIgnoringLocalCacheData`、无 `URLCache` 的正式 ephemeral session，以及后端 `Cache-Control: no-store, private`；不持久化题目或成绩。服务绑定登录代次，页面按根视图会话重建，模型与请求代次也阻止旧账号或离页后的迟到响应写回。
- **纯本地成绩**：只展示当前局用时与错误次数，不调用任何成绩提交、正式评分或学习排期接口，不承诺历史记录和跨设备同步。离开后重新进入必须重新取题。

只读对齐来源限于 `backend/src/main/java/dev/englishlearning/matching/` 与 `frontend/src/views/MatchingView.vue`。新增 30 个 XCTest 位于 `Tests/MatchingServiceTests.swift`、`MatchingGameTests.swift`、`MatchingModelTests.swift`，共用 `MatchingTestSupport.swift` 和已有 `NetworkTestHarness` / `MockURLProtocol`，不访问真实 API。覆盖四种来源与全部数量、鉴权与缓存策略、词书复用、非法参数和坏响应、大 ID、成功／失败／完成、先选释义／取消／改选、提示清理竞态、计时冻结、题量不足、重开重新请求、网络失败与重试、双击防重、取消、离页后的旧响应、词书请求交错及账号隔离。

源码与测试由现有 `Features` / `Tests` 目录规则自动收录，未修改 `RootTabView`、`Core`、`project.yml` 或 workflow，无第三方 iOS 库。本机 Linux 的 Swift 语法解析和工程／资源静态检查不能证明类型检查、XCTest 或 archive 通过。**合入后由合入方触发现有 workflow，确认 XCTest 真正执行、计数非零且失败为零，保留 `xctest-results` 的 `.xcresult` 与计数摘要，再确认 Release archive 成功；本次不自行合入或触发 workflow。**

人工验收建议：四种来源、空词书与列表重试、8/9/10/11/12 个选项、不足 8 个和缩水局、两侧选择／错配／全部完成、快速重开与断网重试、返回学习页不影响闪卡、切 Tab／换账号不留旧题，以及小屏、大字体、深色外观和 VoiceOver。

## 逐句听写（Features/Dictation）

从课文页顶部的「逐句听写」进入，复用已加载的 `LessonDetail` 和 `version`。入口展示全账号首答次数、首答正确次数和重试次数；进入听写页后按句号选择题目，成功提交前不显示正文、译文或历史答案。界面句号从 1 开始，提交保留正文数组的 0-based 索引，不因时间轴缺失而重排。

- **单句音频**：复用 `LessonsService` 的媒体查询、鉴权下载与临时文件管理，复用 `LessonAudioPlayer` 播放 `[startMs, endMs)`。播放器通过 `AVPlayerItem.forwardPlaybackEndTime` 在句尾停止，不靠进度轮询停播；重播从句首重新定位。字幕缺失、非法或起点超出文件长度时禁用单句播放并说明原因，终点超出时裁剪至文件结尾。确认媒体接口返回空值才使用现有 `TTSReadingModel` / `TTSPlaybackQueue`，一次只提交当前完整句子，不预读下一题。媒体查询或下载失败不能当成无音频回退 TTS。
- **提交契约**：`POST /api/v1/lessons/{id}/dictation-attempts` 仅发送 camelCase 的 `{contentVersion, sentenceIndex, answer}`；版本 1–100、索引 0–199，非空白答案最多 1000 个 UTF-16 单元。答案原样上传，不 trim 或本地规范化。每轮作答生成 UUID `Idempotency-Key`，符合 `[A-Za-z0-9_-]{1,64}`。
- **幂等恢复**：提交期间锁输入、换句与重播，模型同时防重复调用。网络异常、取消、5xx、408、429、成功正文损坏或返回目标不匹配时保留原答案、版本、索引和 UUID，只能「重试提交原答案」。`409 IDEMPOTENCY_CONFLICT` 清空本轮并提示重新输入，下次提交换新 key；其他明确 4xx 保留草稿供修正。成功后必须点「开始重试练习」或换句才能再交，不将请求重发计为新的练习。
- **判分与差异**：`correct / firstAttempt / expectedText / diff` 全部采用服务器结果，不使用本地跟读比较器判分。按原顺序展示 `MATCH / REPLACE / MISSING / EXTRA` 及其 `expected / actual`，一致项也保留；差异有明确文字标签，不能只靠颜色理解。未知类型保留原类型和两侧词语。
- **历史与汇总**：`GET /api/v1/lessons/{id}/dictation-attempts` 按服务端顺序显示最近 100 条跨版本记录的句号、版本、对错、首答／重试和时间。`GET /api/v1/me/listening/summary` 展示全账号 `firstAttempts / firstCorrect / retries`，不从当前课文历史推算。两个 GET 分别处理错误，可显式刷新；提交成功后重新读取，刷新失败不撤销已保存的结果。首答按用户＋课文＋版本＋句子确定，客户端不因历史缺项自行判断首答。
- **生命周期与边界**：换句、提交、离页、切 Tab 或应用失活时停止声音，恢复前台不自动播放；离页释放临时音频并拒绝旧加载回调。服务绑定本次登录代次。待确认提交仅保存在入口模型内存中，返回同一课文入口仍可继续；离开课文并释放模型、退出登录或终止 App 后不保证保留，不新增离线队列或后台任务。

契约只读核对 `backend/.../listening/` 与 `frontend/src/components/LessonListening.vue`：请求、幂等恢复、判分、历史和统计以这些源码为准。指定 Web 组件没有直接调用 TTS；无媒体单句朗读按本任务要求复用 iOS 2.4 实现，不声称已从该 Web 文件验证 TTS 回退行为。

新增 `Tests/DictationServiceTests.swift`、`DictationModelTests.swift`、`DictationDiffTests.swift`、`DictationPlaybackTests.swift` 共 26 个 XCTest，以及独立网络夹具 `DictationTestSupport.swift`。覆盖真实 APIClient 请求参数与鉴权、UUID 格式与新轮次唯一性、原请求重发、409 分流、重复点击与取消、长度边界、服务端 diff 展示数据、跨版本历史／全局汇总解析、刷新失败保留结果、会话切换、单句 TTS、媒体失败不回退、离页停止与时间轴裁剪。

本次 Linux 校验为变更 Swift 文件的 tree-sitter 语法解析、工程目录包含与测试 scheme 检查，以及 `git diff --check`。**当前环境无 Swift/Xcode，未执行类型检查、XCTest 或 archive；语法解析不能代替 iOS 编译。** 新文件由已有 `Features` / `Tests` 目录规则自动包含，不修改 `RootTabView`、`Core`、`project.yml` 或 workflow。合入方需合入后手动运行现有「未签名 IPA 与 SideStore 分发」workflow，确认 XCTest 真正执行且失败数为零，并确认 Release archive 成功；检查 `XCTest.xcresult` 和测试计数，不能仅凭编译测试 target 判定验收通过。

人工验收覆盖：带字幕媒体句尾停止与重播、无媒体 TTS、媒体查询／下载失败重试、缺时间轴与越界字幕、提交前不泄题、正确／错误及四类 diff、同句再练习保持服务端首答口径、断网重试与 409、历史与统计刷新、快速进出页面和后台暂停，以及小屏键盘、大字体、深色外观和 VoiceOver。

## 课程、课文与音频（Features/Lessons）

课文 Tab 展示“我的课程 → 课程目录 → 课文”。课程条目显示名称与说明，没有说明时显示“打开课文目录”；目录显示课文标题、当前版本和更新时间；课文页顶部显示课程名与课文标题，正文按服务器句子顺序逐行展示英文及非空中文译文。沿用现有颜色、字号、深色外观与 Dynamic Type，当前句使用边框和辅助功能选中状态标记，减弱动态效果时不执行滚动动画。

- **分页**：`GET /api/v1/courses`、`GET /api/v1/courses/{id}/lessons` 固定 `limit=50`。首屏不传 `afterId`，之后原样传递 `nextAfterId`，`null` 停止。下拉刷新从第一页替换，触底追加并按 ID 去重；刷新代次保护防止旧追加页迟到污染新列表。首屏、刷新及追加失败都可重试，已有行不会因失败清空。空态不包含本阶段尚未提供的新建/导入入口。
- **恢复与句子定位**：`GET /api/v1/lessons/{id}` 返回的 `progress.contentVersion` 必须等于 `lesson.version`，并且句子索引、毫秒值合法，才恢复索引、位置和完成标记；否则从头开始。时间使用 `[startMs, endMs)`，句间空隙不高亮，重叠时取正文中首个命中句。无时间轴仍可阅读和选择句子，但不推算该句音频时间。点有时间轴的句子会定位并播放，下载/准备过程中点句也会更新待播放目标。
- **媒体与播放**：`GET /api/v1/lessons/{id}/media` 的空正文/204 或 JSON `null` 表示无媒体；底部播放器区域仍常驻，显示“暂无音频，可整篇朗读”、现有整篇 TTS 按钮和前往 Web 上传音频的提示，iOS 不提供上传。查询失败显示重试入口，不能按无媒体回退 TTS，正文继续可读。媒体请求固定使用媒体 ID 构造 `/api/v1/media/{id}/content`，经现有客户端携带 Bearer。采用公开 `URLSession.download(for:)` 下载到临时文件，再由 AVPlayer 播放，**首次播放须等待整个文件下载完成**；不依赖未公开 HTTP header 选项，不将 token 放入 URL，不采用响应中的任意 `contentUrl`。临时文件在退出、重试或释放时删除，不提供持久化离线缓存。
- **控件与生命周期**：播放/暂停、时间展示、拖动定位、上一句/下一句、上一课/下一课、整篇循环和 0.5–2 倍速；音频设置仅在媒体就绪时启用，不影响 TTS 或听写的单句终点。切课沿用课程目录的服务端顺序，先停止旧课声音并保存进度，再重建当前课页面，不叠加导航返回层级。句子操作行复用听原句、指定句听写和跟读入口；原有正文行样式、逐句高亮和自动滚动保持不变。无可用音频或准备失败时禁用播放控件。切 Tab、返回目录或应用失活时暂停并保存，恢复前台不自动播放；退出时释放本播放器激活的系统音频会话，通知被中断的其他音频恢复。本阶段不声明后台播放。
- **进度**：`PUT /api/v1/me/lessons/{id}/progress` 只发送 `contentVersion / sentenceIndex / positionMs / completed` 四个 camelCase 字段。位置变化按 3 秒窗口合并；退出/失活时立即排空待保存快照。相同课文在本次登录内共用串行保存器，重进时先等待此前保存再读取详情，防止旧页面慢请求覆盖新位置。空正文不提交非法索引。失败保持安静、不阻塞播放，后续变化或退出再试；409 使旧版本停止写入，重进读取新版本后恢复保存。未实现持久化离线队列，断网后终止 App 可能丢失尚未确认的进度。
- **会话隔离**：课程服务绑定创建时的登录代次，在读取 token 前后及响应落地前检查，旧页面的延迟保存不会借用新账号凭据。

DTO 只读依据为后端 `content/`；页面结构和可见文案只读参考指定 `CoursesPage.vue`、`LessonPage.vue`、`shared/api/content.ts` 和 `listening.ts`。`LessonPage.vue` 委托外部组件的内部文案不在本次读取范围，播放器使用 iOS 常规“播放 / 暂停 / 播放进度”表述。本阶段不提供 TTS 队列、跟读录音、逐句详解、听写、查词或内容编辑。

测试位于 `Tests/LessonsTests.swift`、`Tests/LessonProgressTests.swift`，覆盖课程/课文游标流转、刷新重置、去重、失败重试、过期响应、取消恢复、课文解析、版本不一致丢弃进度、时间边界/空隙/重叠、无媒体与错误区分、鉴权下载、四字段请求体、节流合并、串行补存、共享保存队列、409 停写与账号隔离。使用现有 URLProtocol mock 和可控 continuation，不访问真实服务器。

Linux 已通过工程与资源静态检查、55 个 Swift 文件的 tree-sitter 语法解析和 `git diff --check`。**未执行 Swift 类型检查、XCTest、模拟器或 archive；语法解析不能证明 iOS 编译通过。** 合入方需在 macOS 执行前文 `xcodebuild test`，合入后手动触发现有 workflow 验证 Release archive。本条不触发 workflow，也不修改其触发方式。

人工验收请覆盖：超过 50 项的两级列表、断网刷新与追加重试、无音频课文、媒体失败重试、带/不带时间轴的正文、播放/暂停/拖动/点句、高亮跨句及间隙、准备期间连续点句、快速切 Tab 与返回重进、正文更新后恢复归零、退出时慢网络保存、切换账号、后台暂停、其他应用音频恢复，以及小屏大字体与深色外观。

## 设计来源与数值

只读参考的 Web 路径：

- `/data/workspace/english-learning/frontend/src/clients/mobile/styles/mobile.css`：浅色主题、按钮圆角、间距、字号。
- `/data/workspace/english-learning/frontend/src/clients/mobile/components/BottomNav.vue`：导航语义、4pt 间距参考。
- 用户指定的 `/data/workspace/english-learning/frontend/src/styles/` 不存在，未据此推测样式，也未扩大到其他目录搜索。

颜色值在 `Core/DesignSystem/Tokens.swift` 中逐项注明来源，并通过 Asset Catalog 的默认/light 与 dark 变体随系统切换。Web 当前仅定义浅色和两级文字；第三级文字及全部深色值为本次 iOS 初始化补充，待后续设计确认。

| 语义 | 浅色 | 深色 | 来源 |
| --- | --- | --- | --- |
| 主色 | `#245C43` | `#9AC8AB` | Web `--primary`；深色补充 |
| 背景 | `#F6F7F2` | `#121A16` | Web `--bg`；深色补充 |
| 卡片 | `#FFFFFF` | `#1C2821` | Web `--surface`；深色补充 |
| 一级文字 | `#202E29` | `#EDF3EE` | Web `--text`；深色补充 |
| 二级文字 | `#637067` | `#B4C2B7` | Web `--muted`；深色补充 |
| 三级文字 | `#68736A` | `#94A598` | iOS 补充 |
| 主色上的文字 | `#FFFFFF` | `#12271B` | Web 按钮白字；深色补充 |

其他令牌：

- 圆角：卡片 `16`、按钮 `12`、气泡 `18`。按任务约定，卡片使用 `16`，与当前 Web `.mobile-card` 的 `18` 有意不同。
- 间距：`4 / 8 / 12 / 16 / 20 / 24 / 32`，其中 `32` 为补充的大区块间距。
- 字号：`12 / 13 / 14 / 16 / 17 / 20 / 28`，对应 Web tag、small、label、body、h3、h2、h1。`designFont` 使用系统字体和 `@ScaledMetric` 支持 Dynamic Type。
- 标准动画：`spring(response: 0.35, dampingFraction: 0.85)`。
- 页面转场：`easeInOut(duration: 0.25)`，当前只定义令牌。
- Tab 选中动画：`easeOut(duration: 0.30)`，使用 `matchedGeometryEffect` 移动选中胶囊；开启系统“减弱动态效果”后禁用滑动。

TabBar 图片参考 `/data/workspace/figma-cache/anim-refs/tab-bar-18-133.png` 与 `tab-bar-133-295.png`。动画参数来自同目录 `interactive-tab-bar.json`：节点 `133:295 → 133:257 → 133:294` 及 `18:133` 中的实例为 `SMART_ANIMATE / EASE_OUT / 0.30000001192092896s`（旧字段 `300ms`），实现按设计精度归一为 `0.30s`。没有用通用 spring 覆盖该交互参数。

导航栏沿用原稿的悬浮胶囊与移动选中背景，适配为五个中文图文入口。`safeAreaInset` 预留底部空间，按钮至少有 44pt 触控区域，VoiceOver 可识别入口名称和选中状态。参考原图未复制进仓库。

## Linux 静态校验

本次环境没有 Xcode、Swift 或 XcodeGen，使用 **Python 3 + PyYAML 6.0.3** 做 YAML 解析与静态约束检查。安装依赖仅用于开发校验，不是 App 运行依赖：

```sh
uv venv .venv
uv pip install --python .venv/bin/python 'PyYAML==6.0.3'
.venv/bin/python -I Scripts/validate_scaffold.py .
git diff --check
```

检查范围：

- YAML 可解析，iOS 最低版本、iPhone 限制、竖屏、Bundle ID、显示名和测试 Scheme 符合约定。
- 源码目录存在，七组 Asset Catalog 颜色均有明暗变体，数值对应 Tokens 中的注释。
- 所有 `Contents.json` 可解析，图标为完整的 1024×1024、不含 alpha 的 RGB PNG。

**限制：PyYAML 不是 XcodeGen 的 schema 校验器，以上通过不等于工程已生成、Swift 已编译或 XCTest 已通过。** 首次在 Mac 上仍需运行工程生成、编译与单元测试。

建议在模拟器检查五个 Tab 切换、快速连续切换、明暗外观、减弱动态效果、VoiceOver、大字号、小屏 iPhone 的底部安全区，以及旋转后仍保持竖屏。Settings 可通过首页右上角入口或 Xcode Preview 检查。

## 资源和配置维护

占位图标由 Python 标准库绘制，采用主色背景和抽象书页，无外部素材或透明通道。Xcode 14+ 根据单个通用 1024px 图标生成设备尺寸。颜色及图标已生成并提交，正常构建不需要 Python。

如需重新生成资源：

```sh
python3 -I Scripts/generate_assets.py Resources/Assets.xcassets
```

该命令会覆盖生成的颜色集和占位图标；替换为正式图标后请勿再次运行。修改主题时同步调整脚本中的 `PALETTE` 和 `Tokens.swift` 的来源注释。

API 地址集中在 `Config.apiBaseURL`，默认使用已部署环境 `https://8080-agq2et255d5pwluuxx7enyot6e.instabox.tech`。该值为 origin，不含 `/api/v1`；业务服务传入 `api/v1/...` 路径，避免重复拼接。仓库不保存密钥、token、签名证书或个人配置。

## 登录与会话

- 登录发送 `POST /api/v1/auth/token-login`，JSON 字段为 `username` 和 `password`。200 响应读取顶层 `token`、`tokenType` 和 `expiresAt`；按后端契约校验 43 位 Base64URL token 与 `Bearer` 类型。用户名去掉首尾空白，密码原样发送。
- token 存入 Keychain（`kSecAttrAccessibleAfterFirstUnlock`）成功后才进入主界面；密码不持久化。令牌有效期 30 天，不自动续期，不预先发起在线校验；启动只读 Keychain，有 token 直接进入主界面。
- 登录 401 显示「用户名或密码不正确」。加载时禁用表单，并在状态层拒绝重复提交；其他错误使用通用文案，不直接显示服务端内部错误正文。
- APIClient/SSEClient 在收到 401 响应头时发布 `.apiUnauthorized`，App 根页面监听并清 Keychain、回登录。通知带进程内的请求凭据及随机会话代次，均不记录日志；旧会话迟到的响应不会清掉新登录。即使同一会话的业务请求因存储暂不可读而没有 Bearer，其 401 仍触发清理。
- 首页右上角进入设置，退出登录调用 `POST /api/v1/auth/token-logout`，携带 Bearer，接受 204 空响应。请求失败或离线也删除本地 token，并提示服务器撤销未确认；再次登录使用新 token。Keychain 删除失败会阻止继续访问主界面，显示可重试的清理入口，不宣称删除成功。
- 正式网络 session 使用 ephemeral 配置、禁用 Cookie/URLCache，不需要 Cookie/CSRF，不把登录响应缓存到磁盘。`InMemoryTokenStore` 仅用于测试和预览。

登录页只读参考 `frontend/src/clients/mobile/pages/LoginPage.vue` 与 `clients/mobile/styles/mobile.css`：最大宽度 440、标题 28、主按钮最小高度 48，沿用主色、背景、卡片和中文品牌文案。卡片圆角继续使用工程的 16pt 令牌；深色颜色沿用 iOS 补充规范。本次仅实现登录，不增加 Web 注册切换入口。

人工验收建议：首次无 token 显示登录、正确密码登录并重启保留会话、错误密码展示精确文案、快速重复提交只发一次请求、业务 401 回登录、设置退出后重启仍未登录；另检查小屏键盘避让、深色模式、Dynamic Type 和 VoiceOver。

网络层的调用示例、错误体约定、SSE 续传/取消规则和测试范围见 [Core/Networking/README.md](Core/Networking/README.md)。两个客户端均只发起一次请求，不自动重试 GET 或重连 SSE；是否再次请求由调用方决定。
