# English Learning iOS 离线能力 O1（缓存层基础）实施计划

## 1. Context（背景、基线与范围）

- **代码基线**：`main` 分支 `004eb5f`（`Merge pull request #75 from alan1-rgb/fix/dictation-hang-flashcard-swipe`）。
- **未合入依赖说明**：**音频相关 PR #76 尚未合入 `main`**，本计划明确划定与 PR #76 的接口边界，O1 不触碰任何音频播放器或媒体下载文件，保持零冲突面。
- **O1 范围（仅缓存基座 + 离线内容页接真）**：
  1. 新增 `OfflineCacheStore` 与版本化 `OfflineCacheManifest`（落盘目录、原子写入、损坏容错、路径穿越与符号链接防护、`isExcludedFromBackup`）。
  2. 账号隔离：严格沿用 `LessonHistoryStore` 的 **`API origin` + 裁剪后 `username` SHA-256 摘要**、`Identity` 映射/升级迁移口径，以及 **`generation`（防旧账号迟到写）+ `clearGeneration`（防清空后写回）**双重代次门禁。
  3. 真实磁盘容量统计：基于当前账号磁盘目录真实文件字节与 manifest 交叉核对（不虚报、不漏算孤儿文件）。
  4. 清空缓存：**只清当前账号**（保留同设备其他账号与其他 API origin 目录，清空后当前账号目录磁盘占用精确归零）。
  5. 离线内容页接真：将「我的 → 离线内容」从静态 `MeNoticeSheet` 占位说明升级为直连 `OfflineCacheStore` 的真实二级页 `OfflineContentView`（只读 manifest，O1 如实展示 0 项）。
  6. **明确不做（留给 O2 / 后续阶段）**：O1 生产路径**0 处写入业务缓存**（不改课文、词书、查词、学习队列、音频下载逻辑，不引入离线作答队列与网络探测同步）。其中 **`lessonMedia` / 课文音频归 O2**，O1 仅提供地基与兼容 O2 契约的接口。
- **CI 与归档红线**：
  - 验收采用确定性 **XCTest**（通过 PR 触发 `.github/workflows/ios-tests.yml` 或 macOS 本地 `xcodebuild test`）与 `Scripts/validate_scaffold.py .`。
  - **禁止触发 IPA CI**（不打 `v*` tag，不手动 dispatch `.github/workflows/ios-ipa.yml`）。
  - 计划归档路径：`docs/plan/2026-12-23-offline-o1-cache-foundation-plan.md`（随分支提交）。

---

## 2. 现状核查（`Core/Storage` 与 `APISession`）

已核对基线 `004eb5f` 相关源码如下：

| 模块 | 文件与行号 | 现状核查结论 |
| --- | --- | --- |
| 可写令牌协议 | `Core/Storage/SessionTokenStore.swift:5-15` | 扩展只读 `TokenStore`，暴露可抛错 `readToken()` / `setToken(_:)` 供 `AuthSession` 使用；网络层只依赖只读 `accessToken()`。 |
| Keychain 存储 | `Core/Storage/KeychainTokenStore.swift:6-69` | `actor` 串行封装 generic password（`service = "com.englishlearning.app.auth"`、`account = "access-token"`，`kSecAttrAccessibleAfterFirstUnlock`），不启用 iCloud 同步，是正式 App 唯一凭据持久化位置。 |
| 课文历史仓库 | `Core/Storage/LessonHistoryStore.swift:41-120` | `@MainActor ObservableObject`；以 `namespace = SHA256(origin)`（`origin = Config.apiBaseURL?.absoluteString ?? ""`）与 `SHA256(username.trimmingCharacters(in: .whitespacesAndNewlines))` 做账号隔离；`Identity(tokenDigest, accountKey)` 存 `UserDefaults`；`activate` 先删旧映射再写新映射；`restore` 支持从 `english-learning:reading-identity:<namespace>` 迁移用户名摘要；`generation: UUID` 防旧账号迟到写入；`reset()` 删 `identityKey` 解绑当前会话但不删除历史记录。 |
| 朗读偏好仓库 | `Core/TTS/TTSReadingPreferences.swift:26-152` | 同源 `origin + username` SHA-256 隔离与 `Identity` 校验模式，与 `LessonHistoryStore` 一并挂在 `AuthSession` 上驱动。 |
| 正式 HTTP 会话 | `Core/Networking/APISession.swift:5-13`<br>`Core/Networking/APIRequestBuilder.swift:47-50` | `APISession.shared` 使用 `.ephemeral`，显式关闭 `urlCache = nil`、`httpCookieStorage = nil`、`httpShouldSetCookies = false`；请求固定 `cachePolicy: .reloadIgnoringLocalCacheData`。**O1 及后续 O2/O3 均必须保持 `URLCache` 禁用**，避免 token 或私有响应经系统未隔离缓存落盘（同时保障 `Tests/MatchingServiceTests.swift:32` 与 `Tests/AuthenticationEventsTests.swift:91` 断言持续成立）。 |
| 会话生命周期 | `Features/Auth/AuthSession.swift:19-155` | 在 `restore()`、`login(username:password:)`、`clearLocalSession(message:)` 中统一驱动 `readingPreferences` 与 `lessonHistory`；启动恢复只读 Keychain，不发 `/me` 请求。 |
| 离线内容入口 | `App/AppNavigation.swift:26-33, 90, 141-144`<br>`Features/Me/MeView.swift:245-261`<br>`Tests/AppNavigationTests.swift:56-67` | `.offlineStatus` 原本在 `AppRoute.noticeContent` 返回静态提示“离线下载暂未开放。目前查看学习内容需要网络连接。”，`MeView` 点击后弹出底部 `MeNoticeSheet`，兜底路由仅渲染 `PlaceholderPage`。 |

---

## 3. 与 Web 端离线口径对齐

对照 Web 仓库 `/data/workspace/english-learning`（`frontend/src/shared/pwa/offline.ts`、`frontend/src/clients/mobile/components/OfflinePanel.vue`、`frontend/src/shared/stores/auth.ts`、`docs/USER-GUIDE.md §13`）：

| 维度 | Web 端口径 | iOS O1 对齐方案与差异说明 |
| --- | --- | --- |
| 缓存范围白名单 | `offline.ts:102-106`：仅缓存业务快照（词书/词表/词义/标签/计数、课程/课文正文、学习队列/卡片预览）；**严禁落盘凭据/token、密码、Cookie、AI 流式回复、导出文件**。 | 完全对齐禁落盘红线；`OfflineCacheResourceKind` 覆盖文本快照与课文音频 `.lessonMedia`（均归 O2 写入），并预留 `.pronunciation`（后续媒体扩展）；O1 不写业务内容。 |
| 账号隔离 | 单库 IndexedDB 存 `identity.user.id + epoch`（Web 登录后调 `/me` 获 `user.id`）；换号清旧桶。 | iOS 启动不请求 `/me`，沿用 `LessonHistoryStore` 口径：**`SHA256(origin)` + `SHA256(trimmedUsername)`** 建立物理分账号目录，配合 `generation: UUID` 与 `clearGeneration: UInt64` 双重代次门禁阻断迟到写入与清空后写回。 |
| 登出与清空边界 | Web 单库共享，主动登出调用 `clearOfflineAccount()` 清库，401 过期调用 `lockOfflineIdentity()` 锁身份保留数据待原账号重登。 | iOS 因物理分账号目录，登出与 401 均执行 `offlineCache.reset()`（删 `identityKey`、递增代次、清空内存状态，换号完全不可见，同账号重登不丢离线内容）；「离线内容」页提供**主动清空当前账号缓存**，仅删当前账号磁盘目录与 manifest，不影响其他账号。 |
| 离线内容页真实性 | `OfflinePanel.vue:25-37`：明确区分“最近打开历史”≠“已离线缓存”，绝不拿历史记录伪装成已缓存，清楚告知 AI/转写/TTS/写入需联网。 | `OfflineContentView` **只读取 `OfflineCacheStore` 的真实 manifest 与磁盘统计**，绝不把 `LessonHistoryStore` 或 `temporaryDirectory` 临时音频冒充为离线缓存；O1 如实展示 0 项 / `0 B` 与当前阶段说明。 |
| 存储故障降级 | `offline.ts:50`：读写失败不崩溃，给出明确可恢复提示，不把失败伪装成成功持久化。 | 磁盘统计/清空失败在 store 暴露结构化 `errorMessage` 供页面提示与重试；损坏 manifest 安全降级且可被清空修复。 |

---

## 4. 与未合入音频 PR #76 及 O2 契约的接口边界

### 4.1 O1 严禁修改的文件（避免与 PR #76 冲突）

基线 `004eb5f` 上，`LessonsService.downloadMedia(id:)`、`LessonModel.startAudioLoading()`、`DictationPlaybackModel.load()`、`LessonAudioPlayer` 与 `DictionaryPronunciationModel` 均使用 `FileManager.default.temporaryDirectory` 临时文件并由播放器释放即删。PR #76 未合入前，O1 **不修改**以下任何文件：
- `Features/Lessons/LessonAudioPlayer.swift`
- `Features/Lessons/LessonModel.swift`
- `Features/Lessons/LessonModels.swift`
- `Features/Lessons/LessonsService.swift`
- `Features/Dictation/DictationPlaybackModel.swift`
- `Features/Dictionary/DictionaryPronunciationModel.swift`
- `Core/Audio/AudioSessionCoordinator.swift`
- `Features/Study/StudyService.swift`、`Features/Wordbook/WordbookService.swift`、`Features/Dictionary/DictionaryService.swift`

### 4.2 为 O2 预留的稳定契约

1. **资源分类扩展点**：`OfflineCacheResourceKind` 预置：
   - O2（文本快照 + 课文音频）：`courseCatalog`、`lessonText`、`vocabulary`、`studySnapshot`、`lessonMedia`
   - 后续媒体扩展：`pronunciation`
2. **文件所有权边界（关键给 O2 + PR #76）**：
   - `temporaryDirectory` 中的随机临时文件归播放器所有（`reset()` / `deinit` 删除）；
   - `OfflineCacheStore` 管理的 `blobs/` 文件归缓存层所有，O2 通过 `audioFileURL(lessonId:generation:)` 向播放器提供本地 `URL` 时必须告知播放器**不删除受控缓存文件**，避免播放结束误删离线缓存。
3. **兼容 O2 契约的存储接口（O1 生产路径 0 处调用）**：
   - 通用底层原语：`storePayload`、`readPayloadURL`、`readPayloadData`、`removeEntry`；
   - O2 契约薄适配方法：`saveLesson`、`loadLesson`、`storeAudio`、`audioFileURL`、`pin`、`unpin`、`clearCurrentAccount`，全部支持 `generation` 与 `clearGeneration` 双重代次校验。

---

## 5. 架构与详细设计

### 5.1 磁盘目录与安全布局

根目录：`Application Support/OfflineCache/`（而非易被系统静默局部驱逐导致 manifest 与文件失配的 `Library/Caches`），创建时立即设置 `URLResourceValues.isExcludedFromBackup = true`（排除 iCloud/iTunes 备份）。测试时通过构造函数注入独立临时目录 `rootDirectory: URL`。

```text
<rootDirectory>/
  v1/
    <originDigest>/                 # SHA-256(origin)，64 位小写 hex
      <accountDigest>/              # SHA-256(trimmedUsername)，64 位小写 hex
        manifest.json               # 当前账号离线清单（JSON, ISO-8601, sortedKeys, 原子写入）
        blobs/                      # 实际缓存载荷文件目录（O1 生产路径不写业务文件）
          <entryDigest>.<ext>       # 安全文件名，禁止包含明文标题/路径分隔符
```

安全约束：
- 路径中绝不出现明文 `username`、`origin` URL、`token` 或业务标题。
- 校验 `accountDigest` 必须为 64 位小写十六进制字符（防篡改 `UserDefaults` 导致目录穿越）。
- 校验每条 `OfflineCacheEntry.relativePath` 必须位于 `blobs/` 下、不含 `..`、非绝对路径且规范化与解析符号链接后仍严格落在当前账号 `blobs/` 目录内；扫描磁盘时跳过符号链接（`isSymbolicLinkKey == true`）。

### 5.2 清单与统计模型（`Core/Storage/OfflineCacheManifest.swift`）

- `OfflineCacheResourceKind`：6 类资源，提供中文 `displayTitle` 与 `symbol`。
- `OfflineCacheEntry`：`key`、`kind`、`relativePath`、`byteSize`、`contentVersion`、`title`、`pinned`（向后兼容缺省 `false`）、`updatedAt`、`lastAccessedAt`。
- `OfflineCacheManifest`：`currentSchemaVersion = 1`、`schemaVersion`、`updatedAt`、`lastClearedAt`、`entries`、`sortedEntries`（按 `updatedAt` 降序，`key` 升序兜底）。
- `OfflineStorageStats`：`totalBytes`、`payloadBytes`、`manifestBytes`、`entryCount`、`pinnedCount`、`countsByKind`、`bytesByKind`、`orphanFileCount`、`missingPayloadCount`、`lastUpdatedAt`、`lastClearedAt`、`isEmpty`。

### 5.3 缓存存储引擎（`Core/Storage/OfflineCacheStore.swift`）

采用 **`@MainActor final class OfflineCacheStore: ObservableObject` + 线程安全代次守卫 `OfflineCacheGenerationGuard` + 后台串行 `actor OfflineCacheDiskWorker`** 三层协作结构：
- 主线程只管理 UI 发布态与账号生命周期；所有磁盘 I/O 均在后台串行 `actor` 中执行，避免阻塞主线程触发 `MainThreadWatchdog`。
- `activate` / `restore` / `reset` 与 `LessonHistoryStore` 严格对齐；`restore` 支持从 `lesson-history-identity` 与 `reading-identity` 无缝迁移用户名摘要。
- `clearCurrentAccount()` 在任何 `await` 前同步递增 `clearGeneration` 并刷新 `OfflineCacheGenerationGuard`，彻底阻断在途写入在清空后写回；删除当前账号目录本身使磁盘占用精确归零（`0 B`），且绝不触碰其他账号或其他 origin 目录。

### 5.4 会话与根容器接线

- `Features/Auth/AuthSession.swift`：持有并同步驱动 `offlineCache`（`restore` / `login` / `clearLocalSession`）。
- `App/AuthRootView.swift`、`App/RootTabView.swift`、`Features/Me/MeView.swift`、`Features/Home/HomeView.swift`、`Features/Lessons/LessonsView.swift`、`Features/Hubs/LearningHubView.swift`：透传 `offlineCache`（全部保留默认参数兼容既有调用点）。
- `App/AppNavigation.swift`：移出 `.offlineStatus` 的静态 `noticeContent`，在 `AppDestinationView` 接入 `OfflineContentView`。
- `App/DebugSeed/DebugSeedLaunch.swift` & `App/DebugSeed/DebugRouteHostView.swift`：为 `DebugSeedRuntime` 注入独立临时目录与独立 `UserDefaults` 的 `OfflineCacheStore`，保持 29 个 `DebugSeedRoute` 不变。

### 5.5 离线内容页接真（`Features/Me/OfflineContentPresentation.swift` + `OfflineContentView.swift`）

- 未绑定态明确提示尚未启用当前账号离线空间，禁用清空。
- 已绑定态展示本机存储概览卡（等宽真实总占用、有效条目数、非零分类汇总、最近更新/清空时间、损坏/孤儿诊断提示、刷新按钮）、已缓存内容清单（O1 空态明确说明不包含最近浏览历史）与缓存管理（二次确认仅清空当前账号缓存）+ 底部范围说明。

---

## 6. 文件改动清单

### 新增文件
1. `Core/Storage/OfflineCacheManifest.swift`
2. `Core/Storage/OfflineCacheStore.swift`
3. `Features/Me/OfflineContentPresentation.swift`
4. `Features/Me/OfflineContentView.swift`
5. `Tests/OfflineCacheStoreTests.swift`
6. `Tests/OfflineContentPresentationTests.swift`
7. `docs/plan/2026-12-23-offline-o1-cache-foundation-plan.md`

### 修改文件
1. `Features/Auth/AuthSession.swift`
2. `App/AuthRootView.swift`
3. `App/RootTabView.swift`
4. `App/AppNavigation.swift`
5. `Features/Me/MeView.swift`
6. `Features/Home/HomeView.swift`
7. `Features/Lessons/LessonsView.swift`
8. `Features/Hubs/LearningHubView.swift`
9. `App/DebugSeed/DebugSeedLaunch.swift`
10. `App/DebugSeed/DebugRouteHostView.swift`
11. `Core/Storage/README.md`
12. `Tests/AppNavigationTests.swift`
13. `Tests/AuthSessionTests.swift`

---

## 7. 验证与 XCTest 验收方案

1. **Linux 本地静态校验**：`python3 -I Scripts/validate_scaffold.py .`。
2. **XCTest 全量确定性验收**（通过 PR 触发 `.github/workflows/ios-tests.yml`）：
   - `Tests/OfflineCacheStoreTests.swift`：覆盖未绑定防线、同 origin 账号隔离、不同 origin 隔离、用户名裁剪与换 token 恢复、从 `lesson-history-identity` / `reading-identity` 升级迁移、`generation` 防旧账号迟到写、`clearGeneration` 防清空后写回（含显式旧清空代次与并发提交前挂钩两种确定性竞态测试）、真实磁盘容量统计（含孤儿文件、缺失载荷、损坏 JSON 与不兼容 schemaVersion）、路径穿越与符号链接防护、清空只清当前账号、`isExcludedFromBackup` 校验、O2 契约方法（`saveLesson`/`loadLesson`/`storeAudio`/`audioFileURL`/`pin`/`unpin`）以及 `APISession.shared.configuration.urlCache == nil` 回归断言。
   - `Tests/OfflineContentPresentationTests.swift`：覆盖未绑定、空态、有条目、已固定、损坏清单、孤儿文件、缺失载荷、`formatBytes` 确定性格式化、`canClear`/`canRefresh` 状态机断言。
   - `Tests/AppNavigationTests.swift`、`Tests/AuthSessionTests.swift` 及全部既有测试 100% 通过（0 failed、0 skipped）。
3. **CI 纪律**：绝不打 `v*` tag，绝不触发 `.github/workflows/ios-ipa.yml`。
