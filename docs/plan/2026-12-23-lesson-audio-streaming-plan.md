# english-learning 课文音频加载优化计划

- **基线**：iOS `main` `004eb5f`（tag `v2026.12.22-004eb5f`）；后端参考本盒 `/data/workspace/english-learning`（当前 ref `refs/heads/fix/chat-m4a-upload`）。
- **现状证据（2026-12-22 真机 + 2u nginx 日志）**：用户感知进入课文详情到播放器就绪约 **4–5 秒**；服务端「详情 → media → 音频整文件（0.78–0.96MB）下完」约 **1–2 秒**；nginx 出现 `upstream buffered to temp file` 警告。
- **目标**：进入课文详情到播放器就绪 **≤ 1.5 秒**（二次打开 / 切入听写命中本地缓存目标 **≤ 0.6 秒**）；同时为后续离线缓存（O1/O2）预留清晰接口与文件所有权边界，本次不全量做 O1/O2/O3。
- **验收边界**：仅执行本地静态校验（`validate_scaffold.py`）与 PR 的确定性 `iOS XCTest`（`.github/workflows/ios-tests.yml`），**禁止触发 IPA CI**（不触发 `.github/workflows/ios-ipa.yml`、不打 tag、不归档 IPA）。
- **归档要求（实施时必做）**：实施阶段开始或提交分支前，必须将本计划文件复制到仓库 `docs/plan/` 目录归档，文件名带日期与概要（例如 `docs/plan/2026-12-22-lesson-audio-loading-optimization.md`），随功能分支一并提交。

---

## 一、现状与三项核心核查结论（文件行号证据）

### 核查 1：后端 `GET /api/v1/media/{id}/content` 是否支持 Range？后端与 nginx 需改什么？

- **已核实结论**：**支持单范围 HTTP Range 与 `HEAD`，但存在 nginx 响应落盘缓冲与每次 Range 触发 DB 排他锁两处瓶颈。**
  1. **Range 支持完整**：`/data/workspace/english-learning/backend/src/main/java/dev/englishlearning/media/MediaController.java:53-99` 与 `MediaRange.java:6-41`
     - 支持 `GET` / `HEAD`，返回 `Accept-Ranges: bytes`、`Content-Type`、`Content-Length`、`Cache-Control: private, no-store`、`X-Content-Type-Options: nosniff`。
     - 支持单段 `Range: bytes=start-end` / `bytes=start-` / `bytes=-suffix`，返回 `206 Partial Content` + `Content-Range: bytes start-end/size`，通过 `SeekableByteChannel.position(selected.start())` 以 16 KiB 分块流式写出（行 80–97）。
     - 拒绝多段逗号分隔或多个 `Range` 头（返回 `416` + `Content-Range: bytes */size`，行 65–79）。
     - **协议细节**：不返回 `ETag`/`Last-Modified`，收到 `If-Range` 时主动降级返回 `200` 整文件（行 71–72）。
     - `MediaDtos.Metadata`（`MediaDtos.java:20-21`）已返回 `sizeBytes` 与 `sha256`，iOS 端目前未解码这两个字段（`Features/Lessons/LessonModels.swift:121-126`）。
  2. **nginx 缓冲告警根因**：`/data/workspace/english-learning/frontend/nginx.conf:39-68`
     - `/api/v1/tts/speech`（行 50–56）与 AI 流式端点（行 39–46）均已配置 `proxy_buffering off; proxy_cache off; gzip off;`，而 `/api/v1/media/{id}/content` 落入通用 `location /api/`（行 66–68），默认 `proxy_buffering on` + 小内存缓冲，导致 0.78–0.96MB 音频触发 `upstream buffered to temp file` 并引入额外落盘读盘延迟。
  3. **DB 排他锁争用隐患**：`/data/workspace/english-learning/backend/src/main/java/dev/englishlearning/media/MediaService.java:162-176`
     - `open(userId, id)` 使用读写 `@Transactional`，每次 `GET/HEAD /content` 都调用 `lockUser(userId)` + `requireLesson(..., true)` 加 `users`/`lessons` 行排他锁；若流式播放器发多次 Range 请求或与进度 `PUT /progress` 并发，会放大数据库行锁竞争。

- **未核实项（实施/部署前核对）**：
  - 本盒后端仓库位于分支 `fix/chat-m4a-upload`，**2u 线上当前运行的精确后端 commit 以及宿主机是否存在外层 nginx 代理**未在本盒直接核实；上线 nginx/后端改动前需先在 2u 确认实装配置。

- **后端 + nginx 最小修复方案**：
  1. **P0（nginx，消除 temp file 警告与首包缓冲延迟）**：在 `frontend/nginx.conf` 的 `location /api/` 之前增加专用路由：
     ```nginx
     location ~ ^/api/v1/media/[0-9]+/content$ {
         proxy_http_version 1.1;
         proxy_buffering off;
         proxy_cache off;
         gzip off;
         proxy_pass http://backend:8081;
     }
     ```
     并在 `MediaController.content` 补 `response.setHeader("X-Accel-Buffering", "no");`（防止宿主机外层 nginx 再次缓冲）。
  2. **P1（后端，消除 Range/并发读取的 DB 行锁）**：将 `MediaService.open` 改为 `@Transactional(readOnly = true)`，改为只读校验 `requireAsset(userId, id)` + `requireLesson(userId, row.lessonId(), false)`（与同文件 `metadata()` 行 48–53 及 `internalSource()` 行 182–188 一致；Linux 已打开句柄不受并发删除文件名影响，见行 159 注释）。

---

### 核查 2：iOS 是否整文件下载后才建播放器？能否改为 `AVPlayer` 流式边下边播？

- **已核实结论**：**是，iOS 当前严格等整文件下载落盘后才创建播放器，且下载后还有串行加载与强制零容差 seek，这是“服务端 1–2s、真机感知 4–5s”的主因。**
  1. **整文件阻塞下载**：
     - `Features/Lessons/LessonModel.swift:445-468`：`startAudioLoading()` 先请求 `media(lessonId:)`，再调用 `service.downloadMedia(id:)`。
     - `Features/Lessons/LessonsService.swift:186-189` → `Core/Networking/APIClient.swift:154-186`：使用 `session.download(for: request)`，**必须等 0.78–0.96MB 整文件下载完并 `moveItem` 到临时文件后才返回 `fileURL`**。
     - `Features/Dictation/DictationPlaybackModel.swift:42-55` 重复执行「查 `/media` → 整文件 `downloadMedia` → `audio.prepare`」，从课文进入听写会重新整文件下载同一首音频。
  2. **下载完成后二次耗时**：
     - `Features/Lessons/LessonAudioPlayer.swift:62-136`：
       - `try await asset.load(.duration)`（行 74）与 `try await asset.load(.isPlayable)`（行 75）**串行 await**；
       - `player.replaceCurrentItem(with: item)` 后等待 KVO `.readyToPlay`（行 89）；
       - 即使 `requestedPositionMs == 0`（新开课文），仍强制执行 `seek(to: 0, toleranceBefore: .zero, toleranceAfter: .zero)`（行 91、210–211），直到 seek 回调完成才把 `self.isReady = true`（行 219）。对 MP3 音频，零容差 seek + 精准 duration 探测在真机上易额外消耗 1–2 秒。

- **可行性与最小架构方案**：**可行，推荐采用「公开 `AVAssetResourceLoaderDelegate` + 渐进单流下载写 staging 文件 + 按需 206 Range 兜底 + 跳过 0ms 初始 seek」**。
  - **为何不选 `AVURLAssetHTTPHeaderFieldsKey` / URL 带 token**：项目红线明确禁止私有 HTTP 头选项及 token 进 URL（`Core/Networking/APIClient.swift:150`、`Tests/LessonsTests.swift:268`），且私有头会绕过 `APISession.shared`、`MockURLProtocol`、401 通知与登录代次隔离。
  - **鉴权头与会话隔离**：
    - `AVURLAsset` 使用内部自定义 scheme（如 `elmedia://lesson-media/<mediaId>.<ext>`），URL 不含 token、不直连 DTO 的 `contentUrl`。
    - `AVAssetResourceLoaderDelegate` 内全部 HTTP 请求统一走 `APIClient` 新增的受控流式/Range 传输方法：继续由 `APIRequestBuilder`（`Core/Networking/APIRequestBuilder.swift:17-69`）注入 `Authorization: Bearer <token>`、`httpShouldHandleCookies = false`，复用 `APISession.shared`（支持 `MockURLProtocol` 确定性测试）、检查 `expectedSessionIdentifier`（换账号立即取消）、遇到 401 调用 `AuthenticationEvents.reportIfUnauthorized`（`Core/Networking/AuthenticationEvents.swift:16-33`）。
  - **为什么选“单连接渐进下载 + 按需 Range 兜底”而不是每次透传 Range**：
    - 对 0.78–0.96MB 课文音频，启动 1 个 `GET /api/v1/media/{id}/content` 顺序流式写入本地 `.part` staging 文件，同时响应 `AVAssetResourceLoadingRequest`：
      - `contentInformationRequest`：优先用 `/lessons/{id}/media` 已解码的 `sizeBytes` + `contentType`（或首包响应头）立即填充 `contentLength`、`contentType`（UTI）、`isByteRangeAccessSupported = true`；
      - `dataRequest`：请求区间落在已下载前缀（或距当前写入位置 ≤ 128 KiB）时，直接从 staging 文件吐出字节（每收到 16–32 KiB 推送一次），**首段数据到达即可进入 `readyToPlay`**，避免 `AVPlayer` 连续发 3–5 个小 Range 请求；
      - **按需 Range 兜底**：若用户恢复历史进度在音频后半段，或遇到非 faststart M4A 需先读文件尾 `moov` atom（请求偏移远超当前下载位置），立即通过 `APIClient` 发起单段 `Range: bytes=start-end`（利用后端 206 能力）直接满足该 `loadingRequest`，绝不阻塞等待整文件下完；
      - **下载完成自然落缓存**：顺序流完整收完（校验 `downloadedBytes == expectedSize`）后，原子移入账号隔离缓存目录，零重复流量。
  - **句级定位 / 进度 / 倍速 / 循环 / 听写复用兼容性**：
    - `forwardPlaybackEndTime`、`.AVPlayerItemDidPlayToEndTime`、`setRate(_:)`、`seek(to:)`、`LessonLoopMode`、`LessonAudioRange` 完全工作在 `AVPlayerItem` 层，与 `AVAssetResourceLoaderDelegate` 原生兼容。
    - `LessonAudioPlayer.prepare` 改为并行 `asset.load(.duration, .isPlayable)`，且在 `item.status == .readyToPlay` 后：
      - 当 `requestedPositionMs == 0` 且当前播放位置 `< 50ms` 时，**直接安装 `forwardPlaybackEndTime` 并置 `isReady = true`**（按 `playAfterSeek` 决定是否 `play()`），省去无意义的 `seek(to: 0, tolerance: .zero)`；
      - 当 `requestedPositionMs > 0`（恢复进度、点句或听写重播）时，继续执行 `toleranceBefore: .zero, toleranceAfter: .zero` 精确 seek，保障句界和听写 `[startMs, endMs)` 不串音。
    - 若 VBR MP3 在缓冲过程中 `item.duration` 精修，观察 `item.duration` 同步刷新 `durationMs` 与 `forwardPlaybackEndTime`。
    - **听写复用**：`DictationPlaybackModel.load()` 复用同一 `LessonsService` 媒体解析入口（先查当前账号音频缓存 → 命中零网络秒开；未命中走流式或复用在途下载），彻底消除从课文切听写二次整文件下载。

---

### 核查 3：详情页请求串行链能否并行或列表页预取？

- **已核实当前请求链**：
  1. **严格三级串行**：`LessonModel.swift:153-170` 先 `await load()`（内部 `await saver.flush()` → `GET /api/v1/lessons/{id}`，行 195–197），返回后才 `startAudioLoading()` → `GET /api/v1/lessons/{id}/media`（行 446）→ `GET /api/v1/media/{id}/content`（行 455）。
  2. **入页瞬间非核心请求挤占连接池**（`APISession.shared` 同 host 默认并发 6 连接）：
     - `LessonView.swift:172`：`LessonNavigationModel.load()` 立刻分页拉全量 `GET /api/v1/courses/{courseId}/lessons`；
     - `LessonView.swift:173-184`：若 `courseTitle == "课程"`，拉 `GET /api/v1/courses`；
     - `LessonView.swift:319`：`GET /api/v1/tts/status`（有原音频时完全用不到）；
     - `LessonView.swift:320`：`GET /api/v1/speaking/capabilities`（点句尾 ✦ 展开跟读时才用）；
     - `LessonView.swift:321`：`GET /api/v1/ai/capabilities`（点句尾 ✦ 展开例句时才用）；
     - `LessonView.swift:581` → `LessonGrammarPointsView.swift:38`：正文一渲染立刻触发 `GET /api/v1/lessons/{id}/grammar-points`，与刚启动的音频加载撞车。
  3. **列表页 DTO 核实**：`ContentDtos.java:56-57`、`LessonModels.swift:36-42` 的 `LessonSummary` 不含 `mediaId`/`hasMedia` 字段；`ContentDtos.java:63-64` 的 `Lesson` 也不含内嵌 `media`。

- **最小并行与错峰优化方案**：
  1. **核心链并行（立省 1 个完整 RTT + 解除 `saver.flush()` 阻塞）**：
     - 在 `LessonModel.activate()` 开始时，**立即并行启动 `load()` 与 `startAudioLoading()`**：
       - `GET /api/v1/lessons/{id}/media` 只依赖 `lessonId`，不依赖 `saver.flush()` 也不依赖 `GET /api/v1/lessons/{id}` 响应；
       - `media` 返回后立刻检查缓存或启动流式加载；
       - `load()` 返回 `lesson` 后，再把恢复出的 `positionMs`、`sentenceLoopRange`、`audioSentenceEndMs` 同步给播放器（若播放器尚未 ready，仅更新待定位目标 `requestedPositionMs`；若播放器已先 ready 且恢复位置 `> 0`，则执行一次精确 `seek`）。
       - **安全守卫**：若 `lesson` 加载失败（正文不存在或 404），在页面层面仍展示课文加载失败状态，不暴露孤立播放控件；`deactivate()` 同时取消 `loadTask` 与 `audioTask`。
  2. **低优先级能力接口错峰 + 会话内复用（显著缓解连接池争用）**：
     - `TTS` 能力（`GET /api/v1/tts/status`）：从 `LessonView.swift:319` 的入页无条件 `.task` 改为**仅在确认 `media == nil`（无原音频）或用户主动打开需要 TTS 的入口时查询**（有原音频课文减少 1 次无效入页请求）。
     - `speaking/capabilities` 与 `ai/capabilities`：在 `LessonsService`（绑定当前登录会话）内做轻量内存缓存（如成功后缓存本次会话或 5 分钟 TTL，失败不缓存仍支持显式重试），并且首次进入课文页时**延后到 `lesson` 首屏与音频首包启动之后再异步刷新**，不与音频抢前 2 个连接。
  3. **目录数据复用（不新增后端接口）**：
     - 从 `CourseLessonsView`（`LessonsView.swift:378-384`）进入 `LessonView` 时，列表页已持有该课程的已加载 `LessonSummary` 列表；可在 `LessonsService` 内存中按 `courseId` 缓存已加载完整目录快照（下一次刷新目录时更新），`LessonNavigationModel.load()` 优先命中（未拉满全部页时再在首屏稳定后补拉剩余页），避免每次点进课文都重拉 `GET /api/v1/courses/{courseId}/lessons`。
  4. **列表页预取结论**：
     - **不在列表页预下载课文音频**（避免浪费用户流量，且严格遵守离线缓存 O1/O2“只缓存打开过的”口径）。
     - 仅在用户明确点击进入课文时并发拉 `lesson` + `media` + 流式音频，已在无后端 DTO 变更下消除串行等待。

---

## 二、与离线缓存待办（O1/O2/O3）的交集与接口预留

严格遵循离线计划 O1/O2 口径：**账号隔离、只缓存打开过的、清空只清当前账号**。本次**只做音频就绪优化 + 落本地缓存基础设施接口，不全量实现 O1/O2/O3**（不做正文/词库离线持久化、不做“离线内容”管理 UI / 容量配额面板、不做离线进度同步队列）。

### 1. 音频文件所有权模型（彻底解决 `reset()` 误删与泄漏）

在 `LessonAudioPlayer` 中区分三种音源所有权，避免课文页 `deactivate() -> audio.reset()` 误删听写页或下次进入要复用的缓存文件：

```swift
enum LessonAudioSource {
    /// 播放器独占的临时文件（兼容既有 prepare(fileURL:) 与测试）：reset / deinit 时由播放器删除
    case temporaryFile(URL)
    /// 缓存层拥有的只读本地文件：播放器只读，reset / deinit 绝不删除
    case cachedFile(URL)
    /// 流式边下边播会话：reset / deinit 时取消未完成请求并删除未完成的 .part 临时文件；
    /// 若已完整下载并原子提交给 CacheStore，文件所有权归 CacheStore，播放器不删除
    case streaming(LessonStreamingAudioHandle)
}
```

- 保留既有 `prepare(fileURL:positionMs:playWhenReady:endMs:)` 方法（内部转发到 `.temporaryFile(fileURL)`），保证全部现有单测与外部调用零破坏。

### 2. 为 O1/O2 预留的账号隔离缓存协议

新增协议 `LessonAudioCacheStoring`（及默认磁盘实现 `DiskLessonAudioCacheStore`），由 `AuthSession` / `RootTabView` 按当前登录账号注入 `LessonsService`：

- **账号命名空间**：复用 `TTSReadingPreferences`（`Core/TTS/TTSReadingPreferences.swift:99-126`）与 `LessonHistoryStore` 相同的「`SHA256(origin) / SHA256(username)`」账号命名空间机制（在 `AuthSession` 维护或暴露只读 `accountNamespace: String?`；未映射旧会话或退出登录时返回 `nil`，此时自动退化为仅临时目录、不落永久缓存）。
- **磁盘目录布局**：
  - `Library/Caches/LessonAudio/<originDigest>/<accountDigest>/<mediaId>.<ext>`（设置 `isExcludedFromBackup = true`）。
  - 临时下载中文件放 `FileManager.default.temporaryDirectory/LessonAudioStaging/<UUID>.part`，只有完整下载且校验 `fileSize == expectedSize`（若后端返回 `sizeBytes`）后，才通过原子 `moveItem` 提交到当前账号缓存目录。
  - 未来 O1/O2 若需迁移到 `Application Support/Offline/...` 并叠加 LRU 配额与离线 UI，仅需替换 `LessonAudioCacheStoring` 实现，**播放器、流式加载器、`LessonModel`、`DictationPlaybackModel` 无需改动**。
- **预留方法**：
  - `cachedFileURL(mediaId:expectedSize:contentType:) -> URL?`：命中返回本地只读文件 URL（**跳过 `/content` 下载，零音频网络流量**）；损坏/长度不符自动清理并返回 `nil`。
  - `commitCompletedFile(from:mediaId:expectedSize:contentType:) throws -> URL`：完整下载后原子落盘（**只缓存打开过的**）。
  - `clearCurrentAccount() throws`：仅删除 `<originDigest>/<accountDigest>/` 目录（**清空只清当前账号**，预留给 O2 清空入口调用，本次先配齐单测）。
- **单次在途下载去重（同账号同 `mediaId`）**：
  - 当用户打开课文流式下载未完成时立刻点进听写，`LessonsService` 的媒体协调器按 `mediaId` 复用或各自安全读取，不产生脏写同一目标路径的竞态（每个流式任务写独立 `<UUID>.part`，提交缓存时若目标已存在则安全替换/丢弃重复 staging 文件）。

---

## 三、关键文件修改清单与实施步骤

### 阶段 A：服务端与 nginx（若本轮同步部署 2u，可独立提交到后端仓库）
1. `/data/workspace/english-learning/frontend/nginx.conf`
   - 在 `location /api/` 前增加 `location ~ ^/api/v1/media/[0-9]+/content$`，设置 `proxy_http_version 1.1; proxy_buffering off; proxy_cache off; gzip off;`。
2. `/data/workspace/english-learning/backend/src/main/java/dev/englishlearning/media/MediaController.java`
   - 在 `content(...)` 设置 `response.setHeader("X-Accel-Buffering", "no");`。
3. `/data/workspace/english-learning/backend/src/main/java/dev/englishlearning/media/MediaService.java`
   - 将 `open(long userId, long id)` 改为 `@Transactional(readOnly = true)`，去掉 `lockUser(userId)` 写锁，改为 `requireLesson(userId, row.lessonId(), false)`，避免并发/Range 读取触发数据库行锁争用。

### 阶段 B：iOS 音频流式播放、缓存接口与请求链优化（`/data/workspace/english-learning-ios`）
1. **归档计划文档**
   - 复制本计划到 `docs/plan/2026-12-22-lesson-audio-loading-optimization.md`，随分支提交。
2. **网络层扩展（复用现有鉴权、会话隔离与 401）**
   - `Core/Networking/APIClient.swift`：新增受控媒体流式与单范围 Range 传输方法（如 `streamMedia(path:accept:onHeaders:onChunk:)` 与 `fetchMediaRange(path:range:accept:)`），严格走 `APIRequestBuilder` 注入 Bearer、`checkSession()`、`AuthenticationEvents.reportIfUnauthorized`、`APIResponseValidator.validate`（允许 200/206），不绕过 `APISession.shared` 与 `MockURLProtocol`。
3. **DTO 与账号隔离缓存层**
   - `Features/Lessons/LessonModels.swift`：`LessonMedia` 增加可选解码字段 `sizeBytes: Int64?`、`sha256: String?`（向后兼容旧 mock/测试 JSON，不破坏既有单测）。
   - `Features/Auth/AuthSession.swift`（及 `App/RootTabView.swift`）：将已有的账号命名空间（与 `TTSReadingPreferences` / `LessonHistoryStore` 同源的 `origin + username` 摘要）透出并注入 `LessonsService` 的 `DiskLessonAudioCacheStore`。
   - 新增 `Features/Lessons/LessonAudioCacheStore.swift`：定义 `LessonAudioCacheStoring`、`DiskLessonAudioCacheStore`、`NoOpLessonAudioCacheStore`，实现账号隔离目录、`isExcludedFromBackup`、完整性校验（sizeBytes）与 `clearCurrentAccount()`。
   - 新增 `Features/Lessons/LessonStreamingMediaLoader.swift`：实现 `AVAssetResourceLoaderDelegate` + 单连接渐进写入 staging 文件 + 实时响应 `AVAssetResourceLoadingRequest` + 远端偏移按需 206 Range 兜底 + 完成后原子提交缓存 + 取消/失败自动清理 `.part` 文件。
4. **播放器就绪加速与所有权安全**
   - `Features/Lessons/LessonAudioPlayer.swift`：
     - 引入 `LessonAudioSource`（`.temporaryFile` / `.cachedFile` / `.streaming`），确保 `reset()` 与 `deinit` 仅删临时/未完成 staging 文件，绝不删缓存文件；
     - `prepare` 中并行加载 `asset.load(.duration, .isPlayable)`；
     - `item.status == .readyToPlay` 时，若 `requestedPositionMs == 0` 且当前位置 `< 50ms`，跳过零容差初始 `seek(to: 0)` 直接安装 `forwardPlaybackEndTime` 并置 `isReady = true`；
     - 监听 `item.duration` 变化以兼容 VBR 流式精修时长。
5. **详情页并行链、错峰能力查询与听写复用**
   - `Features/Lessons/LessonsService.swift`：新增媒体音频解析方法 `prepareAudioSource(media:)`（命中缓存返回 `.cachedFile`，否则返回 `.streaming`），并增加会话内 `capabilities` 轻量缓存与目录缓存复用。
   - `Features/Lessons/LessonModel.swift`：`activate()` 并行触发 `load()` 与 `startAudioLoading()`；`load()` 返回后将恢复的 `positionMs`/`sentenceLoopRange`/`audioSentenceEndMs` 同步给播放器（若播放器尚未 ready 更新待定位目标；若已 ready 且恢复位置 > 0 则精确 seek）。
   - `Features/Lessons/LessonView.swift`：将 `reading.refreshCapability()` 改为仅在确认 `media == nil` 时触发；`speaking`/`examples` 能力查询走会话内复用或错峰刷新；核对 `LessonPracticeContent` 内原句播放是否直接复用 `LessonModel.audio`（如独立下载则同步复用缓存入口）。
   - `Features/Dictation/DictationPlaybackModel.swift`：`load()` 改用 `service.prepareAudioSource(media:)` 与 `audio.prepare(source:...)`，实现从课文进入听写命中本地缓存零网络下载。

### 未核实项清单（实施前确认，防假设偏差）
1. **2u 线上运行版本与外层 nginx**：部署阶段 A 前需在 2u 确认当前运行的后端 commit 与是否存在容器外层 nginx 代理。
2. **线上真实音频编码形态**：线上 0.78–0.96MB 音频是 CBR/VBR MP3 还是 M4A（moov 在前或后）尚未在本盒抽样；本方案已通过按需 206 Range 兜底同时覆盖 MP3 与非 faststart M4A。
3. **`LessonPracticeContent` 原句播放代码位置**：只读探测未命中该结构体所在文件名，实施阶段 B 时用一次检索确认其播放实现即可。
4. **真机分段耗时**：Linux 无真机环境，实施后需在真机验证「进页 → media 返回 → 首包到达 → `audio.isReady`」三段耗时 ≤ 1.5s。

---

## 四、确定性验收方案（严禁触发 IPA CI）

### 1. 新增确定性 XCTest（全部使用 `NetworkTestHarness` / `MockURLProtocol` + 本地生成合成音频，不访问真实服务器、不依赖脆弱 sleep）

1. **`Tests/LessonAudioStreamingTests.swift`（新建）**：
   - **鉴权与 401**：验证流式加载器发起的 `GET /api/v1/media/{id}/content` 及按需 `Range: bytes=...` 均携带 `Authorization: Bearer ...`、URL 不含 token、收到 401 正确发布 `.apiUnauthorized`、切换登录代次立即取消并抛 `CancellationError`。
   - **流式首包就绪与边下边播**：通过分块 `MockHTTPResponse` 模拟慢速流（首块放行、后续块挂起），验证在**整文件尚未下完前** `AVAssetResourceLoaderDelegate` 已完成 `contentInformationRequest` 并输出首块字节、`LessonAudioPlayer` 可进入就绪状态。
   - **按需 Range 206 兜底**：验证请求超出已下载前缀的字节偏移时，准确发送单段 `Range: bytes=start-end` 头并正确拼装 `206 Partial Content` 响应，同时兼容服务端降级返回 `200`。
   - **完成后落盘 & 二次命中零网络**：完整传输结束后，验证 staging 文件原子移入当前账号缓存目录；第二次打开同 `mediaId`（含 `DictationPlaybackModel.load()`）时，`/api/v1/media/{id}/content` 请求数为 **0**，且 `audio.isReady == true`。
   - **文件所有权与清理**：
     - 命中 `.cachedFile` 后调用 `audio.reset()` 或释放播放器，缓存文件**仍然存在**；
     - 流式下载中途 `deactivate()` / `reset()`，未完成的 `.part` staging 文件被彻底清理且不会写入缓存目录；
     - `.temporaryFile` 路径 `reset()` 仍删除临时文件（向后兼容）。
2. **`Tests/LessonAudioCacheStoreTests.swift`（新建）**：
   - **账号隔离（O1/O2 口径）**：账号 A 缓存的 `mediaId` 在账号 B（或不同 API origin）下不可见；
   - **只缓存打开过的**：未触发打开/提交的课文无缓存记录；
   - **清空只清当前账号**：调用账号 A 的 `clearCurrentAccount()` 仅删除账号 A 缓存，账号 B 缓存完好；
   - **损坏/截断文件防误命中**：缓存文件字节数与 `expectedSize` 不符时自动清理并回退重新下载。
3. **`Tests/LessonAudioPlayerTests.swift` 与 `Tests/LessonsTests.swift`（补充回归）**：
   - **并行加载链**：验证 `LessonModel.activate()` 同时并发发出 `GET /lessons/{id}` 与 `GET /lessons/{id}/media`（即使 `lesson` 挂起，`media` 请求已发出），且 `lesson` 返回带非零历史进度（如 `positionMs = 1500`）时，播放器准确恢复到目标位置、单句循环与 `endMs` 边界不丢；
   - **0ms 跳过冗余 seek & 既有行为不回退**：验证 `positionMs == 0` 正常就绪、倍速、三态循环、听写单句截断、`updatePlaybackPosition` 零冗余重绘等全部既有测试通过；
   - **TTS 能力按需触发**：有原音频课文进入后不触发 `GET /api/v1/tts/status`；确认 `media == nil`（204/null）后正常查询 TTS 能力。

### 2. CI 与本地校验规则

- **本地 Linux 校验**：
  - `.venv/bin/python -I Scripts/validate_scaffold.py .`
  - `git diff --check`
- **PR 自动化验收**：
  - 仅依赖 `.github/workflows/ios-tests.yml` 执行干净 iPhone Simulator 全量 XCTest，要求非零测试数、零失败、零跳过，并核对 `.xcresult` 与 `xctest-summary.json`。
  - **禁止触发 `.github/workflows/ios-ipa.yml`，不创建/推送 `v*` tag，不执行 IPA 打包。**
- **真机验收（合入/发版后人工确认，不在自动化结果中冒充）**：
  - 在真机上冷启进入含 0.8–1.0MB 音频的课文详情，核对首次就绪耗时 ≤ 1.5 秒、点句/拖动/倍速/单句循环无卡顿或串音；
  - 从课文点「听写」确认秒开且 2u nginx 日志无重复 `/content` 下载、无 `upstream buffered to temp file` 警告；
  - 切换账号登录核对缓存隔离、中途快速进出课文无孤儿临时文件堆积。
