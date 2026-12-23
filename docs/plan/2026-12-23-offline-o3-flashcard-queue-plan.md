# English Learning iOS 离线能力 O3（闪卡离线评分队列）整合实施计划

> **归档说明**：本文档整合自两份 O3 草案（主基线方案 `tj-o3-plan` 与补充方案 `english-learning-ios-o3-curried-cerf`），按仓库 `docs/plan/` 既定命名与归档惯例（与 O1 `2026-12-23-offline-o1-cache-foundation-plan.md`、O2 `2026-12-23-offline-o2-lesson-read-listen-plan.md` 同级）落盘归档为 `docs/plan/2026-12-23-offline-o3-flashcard-queue-plan.md`，作为 O3 唯一实施蓝本。

---

## 1. 背景、基线与范围

- **代码基线**：`main` 分支 `51fd0fc`（已合入 O1 `OfflineCacheStore` 缓存基座、O2 课文离线读听、PR #76 流式音频收敛及 PR #77 增量 XCTest）。
- **实施分支**：`feat/offline-o3-flashcard-queue`。
- **核心目标**：
  1. **闪卡离线可练**：在线进入学习页时首卡优先零阻塞加载，并在后台按「前 20 张、每批并发 4 张」受控预拉词义详情与 FSRS 预览快照；断网后仅基于本机已完整缓存（`word` + `preview`）且未暂存评分的卡片继续翻面与四档评分。
  2. **评分本机暂存**：离线或网络传输层中断提交闪卡评分时，将原请求（`wordId`、`expectedVersion`、`rating`、冻结 `idempotencyKey: UUID`）原子持久化至当前账号隔离目录 `<accountDir>/pending-reviews.json`，不伪造服务端完成数与排期，并立即推进至下一张已缓存卡片。
  3. **联网幂等补传与冲突分类**：网络恢复、App 回到前台、账号恢复/重登或用户手动触发时，按 FIFO 串行携带原 `Idempotency-Key` 补传至 `POST /api/v1/reviews`；严格区分**可重试退避**与**永久冲突出队**，已落库记录不重复计分，冲突或失效条目以服务端为准出队并提示。
  4. **待同步计数与失败重试**：在学习页状态条、「我的」页离线入口行及「我的 → 离线内容」管理页准确呈现待同步条数、网络与同步状态，提供手动「立即同步 / 重试」与自动指数退避重试。
  5. **清空保护与账号隔离**：完全复用 O1 `OfflineCacheStore` 的 `SHA256(origin) + SHA256(trimmedUsername)` 目录体系与双代次门禁；清空当前账号缓存时默认仅清可再生只读缓存，**绝不误删待同步评分数据**；严禁落盘 token、密码、Cookie 或明文用户名，保持 `APISession.shared.configuration.urlCache == nil`。
- **红线约束**：
  - **禁止触发 IPA CI**：不修改 `.github/workflows/ios-ipa.yml`，不打 `v*` tag，不手动触发 IPA workflow。
  - **严格防空转**：客户端同步引擎内置单飞锁、指数退避、自动重试上限、单轮遇阻即止、终态立即出队五重护栏；测试脚本严格遵守 `Scripts/select_xctest_targets.py` 零孤儿守卫。

---

## 2. 两份草案整合取舍与理由

| 决策项 | 草案 1（tj 版，主方案） | 草案 2（va 版，补充方案） | 最终整合方案与取舍理由 |
| --- | --- | --- | --- |
| **预拉窗口与并发** | 首卡优先 + 后台受控滑窗前 20 张、并发 4、新鲜度跳过、交互即让路 | 首卡优先 + 后台 20 张、并发 4、遇首错即停 | **完全一致，合并优势**：采用「前 20 张 / 并发 4」，同时吸收遇首次网络传输错误立即终止本轮预拉防空转的机制。 |
| **评分队列落盘位置与孤儿登记** | `<accountDir>/pending-reviews.json`（与 `manifest.json` 同级），在 `OfflineCacheStore.performScan()` 登记为受控元数据，不计入 `orphanFileCount` | `<root>/queues/v1/<origin>/<account>/review-queue.json` 独立子目录 | **以草案 1 为主**：统一落盘在 `<accountDir>/pending-reviews.json`，避免在 `Application Support/OfflineCache/` 下再建平行目录树；通过 `OfflineCachePathPolicy` 与 `performScan()` 正式登记为受控元数据（计入 `totalBytes`、排除在 `orphanFileCount` 之外、永不参与 200 MiB LRU）。 |
| **清空缓存对未同步评分的保护** | `clearCurrentAccount(preservePendingReviews: Bool = true)` 保留非空 `pending-reviews.json` | 物理分目录使清空只读缓存天然不删除待同步评分，并在 UI 明确说明 | **吸收草案 2 的强保护原则并与草案 1 融合**：当队列为空时自动删除 `pending-reviews.json`（确保无待同步时清空整目录精确归零 `0 B`，兼容全部 O1/O2 单测）；当存在未同步记录时，`clearCurrentAccount(preservePendingReviews: true)` 只删除 `blobs/`、`manifest.json`、孤儿文件及旧音频目录，**完整保留 `pending-reviews.json`**，并让 `OfflineContentPresentation.canClear` 仅统计可清理缓存，避免出现清不掉的按钮状态。 |
| **错误与冲突分类模型** | 在协调器分支中处理 2xx / 409-404-400-422 / 401 / 5xx / 网络错 | 显式定义状态机与错误矩阵（`.pending` / `.failedRetryable`、可重试退避 vs 永久冲突出队 vs 401 暂停 vs 取消无惩罚） | **吸收草案 2 的显式冲突分类**：抽象独立可单测的 `OfflineReviewSyncErrorDisposition` 分类器与 `OfflineReviewRecordStatus`（`.pending` / `.failedRetryable`），将 409/404/400/422/`APIError.business` 明确归类为永久冲突出队（不阻塞后续 FIFO 记录），将网络错/5xx/429/解码错/非法回执归类为可重试退避（保留原 `idempotencyKey` 并遇阻即止），401 归类为鉴权暂停不扣重试次数。 |
| **只读闪卡快照存储形态** | 3 个 `.studySnapshot` 聚合键：`study:queue:all`、`study:queue:due`、`study:cards-bundle`（200 词 / 2 MiB 上限） | `study-queue:<scope>` + 逐词 `study-card:<wordId>`（200 条软上限） | **以草案 1 为主**：3 个聚合逻辑键避免在「离线内容」页刷出数百条碎片条目，且减少频繁原子重写 `manifest.json` 的磁盘放大，同时在活跃学习期通过 `acquireActivePin` 保护不被大音频 LRU 淘汰。 |
| **拼写模式离线体验** | 显式禁用提交 + 提示需联网，模型预留 `mode`/`answer` 字段 | 禁止离线本地判题，提示并提供「一键切换闪卡」动作 | **融合两者**：严禁客户端伪造拼写判题与提前泄露答案；在 `SpellingCardView` 离线态禁用提交并展示清晰提示 +「切换闪卡离线练习」快捷按钮；`OfflineReviewRecord` 预留 `mode` 与 `answer` 字段兼容未来扩展。 |
| **测试文件与零孤儿守卫** | `OfflineReviewQueueStoreTests.swift` + `OfflineFlashcardStudyTests.swift`，登记到 `Scripts/select_xctest_targets.py` | `OfflineFlashcardQueueTests.swift`，登记到 `Scripts/select_xctest_targets.py` | **以草案 1 为主**：拆分存储队列测试（`CORE_APP_TEST_FILES`）与闪卡离线学习/同步测试（`FEATURE_MODULE_MAP["Study"]` 及 `Me` 联动），均严格通过 `test_select_xctest_targets.py` 零孤儿守卫。 |

---

## 3. 详细架构设计

### 3.1 磁盘布局与受控元数据登记

```text
Application Support/OfflineCache/
  v1/
    <originDigest>/                      # SHA-256(origin)
      <accountDigest>/                   # SHA-256(trimmedUsername)
        manifest.json                    # 只读缓存清单（含 .studySnapshot 聚合键）
        pending-reviews.json             # O3 待同步评分队列（受控元数据，免疫 LRU，不计为孤儿）
        blobs/
          <SHA256(key)>.<ext>            # 课文正文、课文音频、闪卡快照聚合 JSON
```

- **`OfflineCacheManifest.swift` 增强**：
  - `OfflineCachePathPolicy.pendingReviewsFileName = "pending-reviews.json"`；
  - 新增 `OfflineCachePathPolicy.resolveSafeMetadataFileURL(fileName:in:)`：校验单级安全文件名，执行规范路径边界与逐段符号链接检查；
  - `OfflineStorageStats` 新增 `pendingReviewsBytes: Int64 = 0`（保持默认参数向后兼容既有构造点）与 `hasClearableCache: Bool`（不含受保护的 `pending-reviews.json`）。
- **`OfflineCacheStore.swift` 增强**：
  - `performScan()`：识别 `pending-reviews.json`，计入 `totalBytes` 与 `pendingReviewsBytes`，**不计入 `orphanFileCount`**；
  - `clearCurrentAccount(preservePendingReviews: Bool = true)`：
    - 默认 `preservePendingReviews == true` 时，检查 `<accountDir>/pending-reviews.json` 是否存在且为非空常规文件（非软链）：若存在，仅删除 `<accountDir>` 下除 `pending-reviews.json` 外的全部文件与子目录（包括 `blobs/`、`manifest.json` 及任何孤儿文件）并清理旧音频目录，随后重扫磁盘返回准确 `stats`；
    - 若不存在待同步文件（或显式传 `preservePendingReviews: false`），直接删除整个 `<accountDir>` 与旧音频目录，使磁盘精确归零 `0 B`。
  - 暴露只读属性 `currentOriginDigest`、`currentAccountDigest` 与 `currentPendingReviewsFileURL()` 供 `OfflineReviewQueueStore` 严格复用同一账号隔离与路径安全策略。

### 3.2 待同步评分队列仓储（`Core/Storage/OfflineReviewQueueStore.swift`）

- 数据模型（`schemaVersion = 1`）：
  - `OfflineReviewMode: String, Codable, Equatable, Sendable`（`.flashcard`、`.spelling`）；
  - `OfflineReviewRecordStatus: String, Codable, Equatable, Sendable`（`.pending`、`.failedRetryable`）；
  - `OfflineReviewRecord`：`idempotencyKey: UUID`、`originDigest: String`、`accountDigest: String`、`mode: OfflineReviewMode`、`wordId: String`、`wordText: String`、`expectedVersion: Int64`、`rating: StudyRating`、`answer: String?`、`createdAt: Date`、`status: OfflineReviewRecordStatus`、`attemptCount: Int`、`lastAttemptAt: Date?`、`nextRetryAt: Date?`、`lastErrorMessage: String?`。
- 存储仓储 `@MainActor final class OfflineReviewQueueStore: ObservableObject` + 后台串行 `actor OfflineReviewQueueDiskWorker`：
  - 绑定同一个 `OfflineCacheStore`，复用其账号绑定、代次 `generation` 与 `isExcludedFromBackup` 目录策略；
  - **500 条硬上限**（`maxPendingCount = 500`）：达上限时拒绝新入队并抛出 `.queueFull(limit: 500)`，绝不静默丢弃旧记录；
  - **按 `wordId` 去重**：同 `wordId` 已有待同步评分时返回既有记录并阻止重复入队；
  - **队列归零即删文件**：当最后一条记录被移除或主动清空队列后，原子移除 `pending-reviews.json`（若无其他缓存可让后续 `clearCurrentAccount()` 归零 `0 B`）；
  - **损坏降级**：若 `pending-reviews.json` 损坏或 `schemaVersion` 不兼容，标记 `isCorrupted = true`，不崩溃且不静默覆盖原始损坏文件，直到用户显式修复/清空或新写入；
  - **账号切换与 401**：`reset()` 仅刷新内存列表与代次，**完整保留磁盘上的原账号 `pending-reviews.json`**，原账号重登调用 `syncAccountBinding()` 后自动恢复。

### 3.3 冲突分类与幂等补传协调器（`Features/Study/OfflineReviewSyncCoordinator.swift`）

- **显式错误/冲突分类器 `OfflineReviewSyncErrorDisposition`**（纯函数，可独立单元测试）：
  - `.permanentConflictDequeue(reason: String)`：HTTP `409` / `404` / `400` / `422`、以及 `APIError.business` → 立即移出队列、失效该词旧缓存、记录冲突计数并继续处理下一条记录；
  - `.retryableWithBackoff(reason: String)`：传输层网络错（`URLError` / `APIError.network`）、HTTP `5xx`、`429`、`APIError.decoding`、`APIError.invalidResponse`、`APIError.encoding`、`APIError.invalidRequest` → 保留原记录与原 `idempotencyKey`，状态置为 `.failedRetryable`，`attemptCount += 1`，计算 `nextRetryAt = now + backoff(attemptCount)`（默认阶梯 `[5, 15, 45, 120, 300]` 秒），**立即终止本轮循环（遇阻即止）**；
  - `.unauthorizedPause`：HTTP `401` → 保留磁盘原记录与原 `idempotencyKey`（不增 `attemptCount`），立刻终止本轮并暂停自动同步；
  - `.cancelledNoPenalty`：`CancellationError` 或账号/会话代次变更 → 原样保留记录，不计失败次数，立刻终止本轮。
- **五重防空转护栏**：
  1. 单飞互斥（`isSyncing` 锁）；
  2. 每条请求前核对 `offlineCache.generation` 与 `sessionContext.identifier`；
  3. 指数退避 + 自动重试上限（`maxAutoAttempts = 5`，达上限置 `isAutoRetryPaused = true` / `needsManualRetry = true`；手动同步重置退避与暂停标记）；
  4. 单轮遇阻即止（网络/5xx/429/401 立即跳出循环）；
  5. 业务终态立即出队（2xx 回执校验合法或永久冲突立即出队，绝不死循环）。
- **四类零轮询触发入口**：
  - `NetworkReachabilityProviding` 从离线跃迁为在线；
  - App `scenePhase` 变为 `.active` 且 `pendingCount > 0`；
  - 账号绑定恢复完成且 `pendingCount > 0` 且在线；
  - 用户手动点击「立即同步 / 重试」（`syncNow(manual: true)`）。

### 3.4 闪卡只读快照仓储与受控滑窗预拉

- `Features/Study/StudyOfflineSnapshotStore.swift`：
  - 聚合键：`study:queue:all`、`study:queue:due`、`study:cards-bundle`（全部使用 `OfflineCacheResourceKind.studySnapshot`）；
  - `study:cards-bundle` 内软上限 **200 词** / **2 MiB**；裁剪时优先保留当前队列中的词条，淘汰队列外且 `lastAccessedAt` 最旧的词条；
  - 所有写盘前捕获并透传 `OfflineCacheWriteToken`（双代次门禁）；
  - 某词在线评分成功、离线评分入队、补传成功或永久冲突出队后，立即调用 `invalidateCard(wordId:)` 移除旧 `preview` 与队列中该词条目，杜绝用旧 `expectedVersion` 重刷；
  - 损坏快照 JSON 自动自愈清理并返回 `nil`。
- `Features/Study/StudyModel.swift` 集成：
  - 新增默认 `nil` 的可选依赖：`offlineCache: OfflineCacheStore? = nil`、`reviewQueue: OfflineReviewQueueStore? = nil`、`syncCoordinator: OfflineReviewSyncCoordinator? = nil`，确保全部既有单测零额外请求、100% 兼容；
  - 首卡零阻塞加载后，若已绑定 `offlineCache` 且 `schedulingEnabled == true` 且在线，启动可取消的后台滑窗预拉任务（从 `currentIndex` 起最多 **20 张**、每批最多并发 **4 张**）；已缓存且 `preview.version >= card.version` 跳过；遇首次传输层网络错误立即停止本轮预拉；用户评分、切词/切范围/切模式或会话变更立即取消旧预拉；
  - 断网回落严格遵守 `OfflineFallbackPolicy.shouldFallbackToOfflineCache(for:)`，仅加载本机同时具备健康 `word` + `preview` 且未在 `reviewQueue` 中的闪卡；
  - 闪卡模式离线提交（或在线提交遇传输层网络错误）且已注入 `reviewQueue`：冻结原 `Idempotency-Key` 原子入队、失效本地该词旧快照、从内存 `cards` 移除并调整 `totalCount = completedCount + cards.count`（不虚增 `completedCount`，不伪造 `lastCompletedCard`）、立即推进下一张缓存卡；HTTP 5xx/解码错/取消/未注入 `reviewQueue` 保持既有原地 `hasPendingReview` 重试语义；
  - 拼写模式在 `isOfflineMode` 时禁用判题与提交，引导用户一键切换闪卡继续离线练习。

---

## 4. 文件改动清单

### 新增文件
1. `Core/Networking/NetworkMonitor.swift`
2. `Core/Storage/OfflineReviewQueueStore.swift`
3. `Features/Study/StudyOfflineSnapshotStore.swift`
4. `Features/Study/OfflineReviewSyncCoordinator.swift`
5. `Tests/OfflineReviewQueueStoreTests.swift`
6. `Tests/OfflineFlashcardStudyTests.swift`
7. `docs/plan/2026-12-23-offline-o3-flashcard-queue-plan.md`

### 修改文件
1. `Core/Storage/OfflineCacheManifest.swift`
2. `Core/Storage/OfflineCacheStore.swift`
3. `Features/Study/StudyModels.swift`
4. `Features/Study/StudyModel.swift`
5. `Features/Study/StudyView.swift`
6. `Features/Study/SpellingCardView.swift`
7. `Features/Auth/AuthSession.swift`
8. `Features/Me/OfflineContentPresentation.swift`
9. `Features/Me/OfflineContentView.swift`
10. `Features/Me/MeView.swift`
11. `App/AppNavigation.swift`、`App/RootTabView.swift`、`App/AuthRootView.swift`、`App/DebugSeed/DebugSeedLaunch.swift`、`App/DebugSeed/DebugRouteHostView.swift`
12. `Features/Home/HomeView.swift`、`Features/Hubs/LearningHubView.swift`、`Features/Lessons/LessonsView.swift`（按需透传可选 `reviewQueue` / `syncCoordinator`，均保留默认 `nil` 兼容）
13. `Scripts/select_xctest_targets.py`
14. `Tests/OfflineContentPresentationTests.swift`、`Tests/AuthSessionTests.swift`

---

## 5. 验收标准与验证清单

1. **Linux 本地前置静态与守卫校验**：
   - `python3 -I Scripts/validate_scaffold.py .` 通过；
   - `python3 -I -m unittest discover -s Scripts -p 'test_select_xctest_targets.py' -v` 通过（含零孤儿守卫）；
   - `git diff --check` 无空白或冲突标记错误。
2. **新增确定性 XCTest 验收矩阵**（全独立临时目录、`MockURLProtocol`、`StubNetworkMonitor` 与可注入时钟）：
   - `Tests/OfflineReviewQueueStoreTests.swift`：
     - 未绑定防线、多账号/多 origin 物理隔离、切号不可见、原号重登冷启动恢复、路径无明文、软链防护；
     - 幂等键冻结、同 `wordId` 去重、500 条硬上限拒绝且不丢旧记录；
     - `pending-reviews.json` 孤儿登记：计入 `totalBytes` 与 `pendingReviewsBytes`，且 `orphanFileCount == 0`；
     - 清空保护：`clearCurrentAccount()` 默认清空只读缓存且**不误删 `pending-reviews.json`**；队列归零后清空整目录精确归零 `0 B`；
     - 200 MiB LRU 淘汰大音频绝不淘汰 `pending-reviews.json`；
     - 损坏 `pending-reviews.json` 安全降级不崩溃。
   - `Tests/OfflineFlashcardStudyTests.swift`：
     - 首卡零阻塞 + 后台滑窗预拉最多 20 张、单批并发 ≤ 4、已有最新版本跳过、遇首次网络错或用户评分即停预拉；
     - 断网回落仅展示已完整缓存且未入队的闪卡；401/403/404/500 绝不误回落；
     - 闪卡离线评分原子入队、推进下一卡、不伪造 `completedCount` / `lastCompletedCard`；5xx 保持原地 `hasPendingReview` 重试；
     - 拼写模式离线禁止提交、不泄露答案、可一键切回闪卡；
     - 冲突分类单元测试与端到端补传：2xx 幂等补传沿用原 `Idempotency-Key` 并清旧快照；409/404/400/422 永久冲突出队并继续后续 FIFO 条目；5xx/429/网络错可重试退避并遇阻即止、达 5 次自动上限暂停、手动重试重置退避并成功；401 暂停且保留磁盘记录待原号重登恢复；
     - 单飞互斥防并发重放、换号中断在途同步、冷启动恢复后联网补传、`APISession.shared.configuration.urlCache == nil` 回归校验。
   - `Tests/OfflineContentPresentationTests.swift` 与 `Tests/AuthSessionTests.swift`：补齐待同步计数、清空保护文案与账号生命周期联动测试。
3. **CI 纪律**：
   - 严禁触发 `.github/workflows/ios-ipa.yml` 与推送 `v*` tag；仅通过常规代码分支/PR 走 `.github/workflows/ios-tests.yml`。
