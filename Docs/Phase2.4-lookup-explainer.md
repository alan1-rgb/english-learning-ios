# Phase 2.4：课文查词与内嵌讲解

## 基线与实施前复核

- 开始时本地 `main` 与远端 `main` 均为 `fb26939a8e584c510c7d4f558e43d4e85cf61c86`，包含 Phase 2.1、2.2、2.3，工作区干净。在 `feature/lesson-lookup-explainer` 分支实施。
- `LessonView.swift`、`LessonSentenceList.swift` 原先没有详解入口。
- `Features/Dictionary/DictionaryView.swift:18` 已有 `DictionaryLookupView`，初始化器为 `init(service:initialQuery:)`，其中 `initialQuery` 默认为空。本次 sheet 直接复用该视图。
- `DictionaryWordDetailView.swift` 原先只有释义、发音和 AI 例句，没有收藏到生词本或加入词书按钮，需要补齐。

## 交互与样式

英文正文按单词提供系统链接交互，点按及长按都在课文内打开词典 sheet。系统文字排版保留英文、小字译文的同段落换行；标点、空白、译文及辅助功能“播放此句”仍调用 `selectSentence`。单词动作不会同时播放原句。词典沿用已有搜索、词形还原、词条详情与发音功能。

课文收藏实际写入后端个人 `favorite` 标记；现有生词本页新增“生词收藏”区，通过 `GET /api/v1/me/words?filter=favorite&limit=50` 读回，并按 `nextAfterId` 分页。保留原有词书管理，收藏列表也复用词典行和词条详情。

句子展开操作面板增加“详解”；讲解仅在本句下方展开，不创建独立详情页面。语法详情原来的 `contentSection` 抽为 `LearningContentSection`，两处共用加粗小标题、可选择正文和 Speaker 间距。颜色与字号均使用现有令牌；词典和讲解没有对应 Figma 核对依据，不声称复刻任何 Figma 节点。

## Web 接口与流式契约

对照本机 Web 的 `frontend/src/clients/mobile/pages/ExplanationPage.vue`、`components/AiGrammarExplanation.vue`、`shared/api/aiStream.ts`、`aiStreamValidation.ts` 和 `grammarStreamPreview.ts`：

- 请求为 `POST /api/v1/ai/grammar-explanations/stream`，`Accept: text/event-stream`，正文包含 `exerciseId: null`、`exerciseVersion: null`、字符串 `lessonId`、数字 `contentVersion` 和零基 `sentenceIndex`。不上传客户端原句，后端按来源读取。
- iOS 复用绑定当前登录的 Bearer 客户端；Web 的 Cookie/CSRF 不复制到原生客户端。详解连接将 30 秒默认超时放宽至 120 秒，兼容首段约 30 秒才返回的等待。
- `delta` 的 `text` 为部分 JSON，只提取已知字段的可读文字；`reset` 清除原始累计数据与预览解析器；`result` 为正式 DTO；`error` 保留业务说明。没有正式 `result` 就断流视为失败，重试由用户触发。
- 结果包含 `status`、`message`、`explanation`、`cached`。`ready` 的讲解展示“句法结构（structure）／关键语法点（grammarPoints）／易错点（pitfalls）”，并核对最终结构与完整 delta 的内容。`busy`、`unavailable`、`not_configured` 显示服务端说明并允许重试。
- 显示“AI 生成，仅供参考”、首段等待提示和未校验预览提示。切句操作面板、语言、版本、盲听、离页或进入后台时取消生成。只有这一套讲解模型与展示组件。

查词交互参照 `clients/mobile/components/LessonReader.vue` 与 `LessonDictionary.vue`。Web 当前短点击词播句、按住后松开查词；iOS 按本次需求将点词和长按词统一为查词，句内其他文字及操作面板保留播放入口。课文收藏使用 `PUT /api/v1/lessons/{lessonId}/words/{wordId}`，正文为 `contentVersion`、`sentenceIndex`，保留所点句子的来源。

## 人工验收

1. 打开课文，在双语和英文模式分别点按、长按单词；确认词典 sheet 的初始查询对应所点单词，单词中的撇号/连字符不被拆散，标点不进入查询。
2. 从结果进入详情，收藏到生词本；回到生词本核对成员。失败时应保留重试入口，成功后才显示已收藏。
3. 点句内标点、空白、译文或使用“听原句”，确认播放及进度保存仍正常；当前句保持整行浅蓝底。检查三档语言、盲听、大字、例句、听写和跟读。
4. 展开操作面板后点击“详解”，确认本句下方立即出现讲解区及“AI 生成，仅供参考”；等待首段内容期间持续显示生成中提示。
5. 检查生成结果的分节形态、复制文字、收起、失败重试；生成期间切换句子、正文版本、盲听、返回目录或切换账号，确认旧请求不会继续更新当前讲解。
6. 在小屏幕、大字体、深色模式与 VoiceOver 下检查文字换行、逐词查词和操作可达性。

## 验证记录

`python3 Scripts/validate_scaffold.py .` 的工程配置、Speaker 颜色、资源和图标检查全绿；全部 234 个 Swift 文件通过 Tree-sitter 语法检查，`git diff --check` 通过。新增 28 个 XCTest：查词入口 5 个、讲解模型 6 个、讲解服务与解析 7 个、词典收藏 7 个、收藏读回与分页 3 个。

当前 Linux 环境没有 Swift、Xcode 或 XcodeGen，未执行 Swift 类型检查、XCTest、模拟器／真机交互或真实后端 AI 请求。上述静态检查不代表 iOS 编译或运行验收通过；macOS 上仍须实际执行 XCTest 和以上人工验收。按仓库现有 PR 阶段约定，本次不触发 workflow、不合入。
