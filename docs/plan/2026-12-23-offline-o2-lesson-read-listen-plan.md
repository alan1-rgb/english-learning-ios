# English Learning iOS 离线能力 O2（课文离线读听）实施计划

## 1. 背景、基线与范围

- **代码基线**：`main` 分支 `92ed474`（已合入 O1 PR #78 `feat/offline-o1-cache-foundation`）。
- **分支名**：`feat/offline-o2-lesson-read-listen`。
- **方案定位**：以 hp agy 版为主体架构，吸收 tj 契约表，聚焦 **O2 课文离线读听**。
- **核心范围**：
  1. **只缓存主动打开过的课文正文 + 音频写穿（write-through）**：仅在用户主动打开课文（`LessonModel`）及进入课文听写/跟读原句拉取音频时触发写穿；**首页“继续学习”卡片预览（`HomeLessonModel`）不算主动打开，绝不写穿**。
  2. **`OfflineAudioCacheAdapter` 收敛双目录**：统一收敛 PR #76（`fix/lesson-audio-streaming`）的 `Library/Caches/LessonAudio/<originDigest>/<accountDigest>/` 与 O1 的 `Application Support/OfflineCache/v1/<originDigest>/<accountDigest>/`，确保 O1 `OfflineCacheStore` 为唯一音频缓存真相源（新写入全部落盘 O1、读时自动迁移旧目录健康文件并清理旧文件、清空当前账号时双目录同步归零）。
  3. **断网回落只限网络错误**：仅在传输层网络异常（如断网、超时、连接中断等 `APIError.network` / 非取消 `URLError`）时回落本账号缓存；**HTTP `401`/`403`/`404`（及全部 HTTP 响应错误、业务错误、解码错误与取消）绝不回落**。
  4. **`clearGeneration` 防清空后在途写回**：发起课文正文或音频网络请求前同步捕获 `(generation, clearGeneration)` 双代次快照令牌；任何中途清空当前账号或切换账号/登出都会原子拒绝在途写回，磁盘保持 0 B 干净状态。
  5. **播放器文件所有权 `ownedTemporary` / `borrowedCached` 三处调用方全覆盖**：在 `LessonAudioPlayer` 中显式建模文件所有权与释放回调，全覆盖 `LessonModel`、`DictationPlaybackModel`、`LessonSpeakingReferenceModel` 三处课文音频调用方（同时保留 `ChatHistoryModel` 等既有调用点默认 `.ownedTemporary` 向后兼容）。
  6. **LRU 容量上限 + `pin` 保护播放中 + 坏文件自愈**：在 `OfflineCacheStore` 中补齐容量配额与确定性 LRU 自动淘汰，同时保护持久化 `pinned` 条目与运行期播放中租约（引用计数 `OfflineCachePinLease`），并在 0 字节、截断、JSON 损坏、ID 不匹配或 `AVURLAsset` 解码失败时自动自愈清理坏文件并按需重下。
  7. **明确不做**：不做生词本/词书/句子笔记离线，不引入离线作答队列，不启用 `URLCache`（保持 `APISession.shared.configuration.urlCache == nil`）。
- **CI 与验收红线**：
  - 本地运行 `Scripts/validate_scaffold.py .` 与 `git diff --check`。
  - 通过 PR 触发 `.github/workflows/ios-tests.yml` 执行确定性全量 XCTest（0 failed / 0 skipped）。
  - **禁止触发 IPA CI**（不打 `v*` tag，不触发 `.github/workflows/ios-ipa.yml`）。

---

## 2. O1 实际接口与 PR #76 接口核查结论

### 2.1 O1（`main 92ed474`）已具备契约与待补齐点

| 模块 | 文件与现状 | O2 复用与增量增强 |
| --- | --- | --- |
| 清单与路径策略 | `Core/Storage/OfflineCacheManifest.swift`：支持 `lessonText` / `lessonMedia` 分类、`OfflineCacheEntry`、`OfflineCacheManifest(schemaVersion=1)`、`OfflineCachePathPolicy`（SHA-256 摘要、路径穿越与软链防护、`Application Support/OfflineCache/`）。 | 在 `OfflineCacheEntry` 向后兼容增加可选 `mediaId: String?` 与 `mimeType: String?`（`decodeIfPresent`，保持 `schemaVersion = 1`）；在 `OfflineCachePathPolicy` 补充旧 `Library/Caches/LessonAudio/` 根目录与 MIME/扩展名映射工具。 |
| 缓存引擎 | `Core/Storage/OfflineCacheStore.swift`：已实现账号隔离、双重代次守卫、`saveLesson` / `loadLesson` / `storeAudio` / `audioFileURL` / `pin` / `unpin` / `clearCurrentAccount`。 | 补充：`OfflineCacheWriteToken`（快照双代次）、`OfflineCachePinLease`（运行期播放中引用计数保护）、`maxCapacityBytes` LRU 自动淘汰（跳过持久化 `pinned` 与运行期活跃 pin）、命中刷新 `lastAccessedAt`、坏文件自愈清理、`storeAudio(from:)` 后台读盘、清空同步清理遗留 `Library/Caches/LessonAudio/<origin>/<account>`。 |
| 离线内容页 | `Features/Me/OfflineContentPresentation.swift` / `OfflineContentView.swift`：直连 `OfflineCacheStore` 展示真实磁盘统计与单账号清空。 | 更新空态说明文案，准确描述 O2 已支持打开过的课文正文与音频自动缓存（保留“不包含最近浏览历史”声明）。 |

### 2.2 PR #76（`origin/fix/lesson-audio-streaming`）接口核查

| 维度 | PR #76 设计 | O2 收敛策略 |
| --- | --- | --- |
| 目录布局 | `Library/Caches/LessonAudio/<originDigest>/<accountDigest>/<mediaId>.<ext>` | 统一由 `OfflineAudioCacheAdapter` 收敛到 O1 `Application Support/OfflineCache/v1/<originDigest>/<accountDigest>/blobs/<SHA256(key)>.<ext>`，彻底消灭双目录分裂。 |
| 缓存校验 | `cachedFileURL(mediaId:expectedSize:contentType:)` 校验非空与 `expectedSize`，损坏即删。 | `OfflineAudioCacheAdapter` 完整吸收该校验逻辑，叠加 `mediaId` 一致性校验、旧目录读时迁移与播放器解码失败自愈闭环。 |
| 播放器所有权 | `LessonAudioPlayer` 区分临时文件与共享缓存，不删缓存文件。 | 在 `LessonAudioPlayer` 落地 `LessonAudioFileOwnership`（`.ownedTemporary` / `.borrowedCached`）与 `LessonAudioPreparedFile`（含一次性 `onRelease` 释放播放期 pin 租约），三处课文调用方全覆盖。 |

---

## 3. O2 契约表与核心设计

### 3.1 O1/O2 存储契约表

| 契约方法 | 逻辑键 / 分类 | 代次与并发守卫 | 行为要点 |
| --- | --- | --- | --- |
| `saveLesson(_:lessonId:title:contentVersion:pinned:generation:clearGeneration:)` | `lesson:<lessonId>` / `.lessonText` | 校验 `generation` + `clearGeneration` | 原子写盘 JSON，更新 manifest，触发 LRU 配额裁剪 |
| `loadLesson(_:lessonId:generation:)` | `lesson:<lessonId>` / `.lessonText` | 校验 `generation` | 命中更新 `lastAccessedAt`；文件损坏/0 字节/解码失败自动自愈清理 |
| `storeAudio(from:lessonId:fileExtension:title:contentVersion:pinned:mediaId:mimeType:generation:clearGeneration:)` | `lesson-media:<lessonId>` / `.lessonMedia` | 校验 `generation` + `clearGeneration` | 后台读盘、校验非空、原子落盘（不删调用方临时文件）、触发 LRU 配额裁剪 |
| `audioFileURL(lessonId:generation:)` | `lesson-media:<lessonId>` / `.lessonMedia` | 校验 `generation` | 返回受控只读 URL，命中刷新 `lastAccessedAt` |
| `pin(lessonId:...)` / `unpin(lessonId:...)` | `lesson:` + `lesson-media:` | 校验 `generation` + `clearGeneration` | 持久化固定/取消固定；LRU 淘汰严格跳过 `pinned == true` |
| `acquirePlaybackPin(lessonId:)` | `lesson:` + `lesson-media:` | 内存引用计数 `OfflineCachePinLease` | 播放期间保护对应课文正文与音频不被 LRU 淘汰；播放器 `reset()`/`deinit` 自动释放 |
| `clearCurrentAccount()` | 当前账号目录 + 旧音频缓存目录 | 同步递增 `clearGeneration` | 仅删当前账号两处目录并归零，阻断所有在途写回，不影响其他账号与其他 origin |

### 3.2 断网回落矩阵（`OfflineFallbackPolicy`）

| 错误类型 | 是否允许回落离线缓存 | 说明 |
| --- | --- | --- |
| `APIError.network(URLError(.notConnectedToInternet / .timedOut / .cannotConnectToHost / .networkConnectionLost / ...))` | **允许** | 仅传输层网络失败回落本账号缓存 |
| `APIError.http(statusCode: 401 / 403 / 404 / 5xx)` | **禁止** | 鉴权过期、无权限、资源已删或服务端报错绝不伪装离线成功 |
| `APIError.business(...)` / `decoding` / `encoding` / `invalidRequest` / `invalidResponse` | **禁止** | 业务拒绝或协议错误不回落 |
| `CancellationError` / `URLError(.cancelled)` | **禁止** | 离页或切换账号取消直接结束 |

### 3.3 业务链路与调用方覆盖

1. **`LessonsService`**：
   - 保留只读 `lesson(id:)` 不写穿 → **`HomeLessonModel`（首页继续学习预览）天然不触发任何写穿**。
   - 新增 `openLesson(id:)`：发起前捕获 `OfflineCacheWriteToken`，联网成功写穿，仅网络错误回落，损坏或 `id` 失配自愈清理。
   - 新增 `resolveLessonMedia(...)` & `prepareLessonAudio(for:...)` & `invalidateCachedLessonAudio(...)`：联网优先命中 O1 缓存（含旧目录按需迁移），未命中则下载后写穿 O1（被 `clearGeneration` 拦截则以 `.ownedTemporary` 临时播放不落缓存），仅网络错误时回落本地离线音频元数据与文件，命中缓存全部以 `.borrowedCached` + 播放期 pin 租约交付播放器。
2. **三处播放器调用方全覆盖**：
   - `Features/Lessons/LessonModel.swift`：打开课文走 `openLesson`，音频走 `resolveLessonMedia`，支持离线快照提示与坏音频缓存自愈重试（最多 1 次）。
   - `Features/Dictation/DictationPlaybackModel.swift`：音频走 `resolveLessonMedia`，命中缓存零 `/content` 流量，离页安全释放租约不删缓存，支持坏音频缓存自愈重试。
   - `Features/Lessons/LessonSpeakingReferenceModel.swift`：首次查询走 `resolveLessonMedia`，重试下载复用已知 `media` 走 `prepareLessonAudio`，离页释放租约不删缓存，支持坏音频缓存自愈重试。
3. **根容器依赖接线**：
   - `App/RootTabView.swift` 与 `App/DebugSeed/DebugRouteHostView.swift` 将 `offlineCache` 传入 `LessonsService`。

---

## 4. 文件改动清单

### 新增文件
1. `Core/Storage/OfflineAudioCacheAdapter.swift`
2. `Tests/OfflineLessonReadListenTests.swift`
3. `docs/plan/2026-12-23-offline-o2-lesson-read-listen-plan.md`

### 修改文件
1. `Core/Networking/APIError.swift`
2. `Core/Storage/OfflineCacheManifest.swift`
3. `Core/Storage/OfflineCacheStore.swift`
4. `Features/Lessons/LessonModels.swift`
5. `Features/Lessons/LessonAudioPlayer.swift`
6. `Features/Lessons/LessonsService.swift`
7. `Features/Lessons/LessonModel.swift`
8. `Features/Lessons/LessonView.swift`
9. `Features/Dictation/DictationPlaybackModel.swift`
10. `Features/Lessons/LessonSpeakingReferenceModel.swift`
11. `Features/Me/OfflineContentPresentation.swift`
12. `App/RootTabView.swift`
13. `App/DebugSeed/DebugRouteHostView.swift`

---

## 5. 确定性 XCTest 验收项（禁止 IPA CI）

1. `Tests/OfflineLessonReadListenTests.swift`：
   - 主动打开课文正文 + 音频写穿与断网完整读听回落；
   - 首页继续学习预览（`HomeLessonModel`）绝不写穿正文或音频；
   - `OfflineFallbackPolicy` 与真实链路验证：仅网络错误回落，401/403/404/500/业务错误/取消绝不回落；
   - `clearGeneration` 防清空后在途写回（正文与音频双覆盖）；
   - `OfflineAudioCacheAdapter` 收敛 PR #76 `Library/Caches/LessonAudio` 与 O1 `Application Support/OfflineCache`（读时迁移删除旧文件、新写仅进 O1、清空双目录归零且隔离其他账号/origin）；
   - 播放器所有权 `ownedTemporary` / `borrowedCached` 全覆盖 `LessonModel`、`DictationPlaybackModel`、`LessonSpeakingReferenceModel` 三处调用方；
   - LRU 容量上限自动淘汰 + 持久化 `pin` 与播放中活跃 pin 保护 + 释放后可淘汰；
   - 坏文件自愈（损坏正文 JSON、ID 不匹配、0 字节音频、截断音频、无法解码的损坏音频自动清理并重下恢复）。
2. 全量既有 XCTest（含 `OfflineCacheStoreTests`、`OfflineContentPresentationTests`、`LessonsTests`、`LessonAudioPlayerTests`、`LessonPlayerIntegrationTests`、`DictationPlaybackTests`、`LessonSpeakingReferenceModelTests`、`HomeLessonModelTests`）全部 0 failed / 0 skipped。
3. 本地运行 `python3 -I Scripts/validate_scaffold.py .` 与 `git diff --check`。
