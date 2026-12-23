import Foundation
import Combine

/// 学习状态独立于视图生命周期：切换 Tab 不丢当前卡，提交只锁评分按钮，不替换整张卡片。
@MainActor
final class StudyModel: ObservableObject {
    enum Scope: String, CaseIterable {
        case all = "今日学习"
        case due = "到期复习"
    }

    enum Mode: String, CaseIterable {
        case flashcard = "闪卡"
        case spelling = "拼写"
    }

    /// 这是一次逻辑评分，不是一次 HTTP 尝试；失败后保留它才能安全重试。
    /// answer 为 nil 表示闪卡，否则固定使用拼写端点；重试时不再读取可编辑的输入框。
    private struct PendingReview {
        let body: StudyReviewRequest
        let answer: String?
        let key: UUID
    }

    /// 后台受控滑窗预拉单张卡的任务结果（提升为类型成员，避免在 async 函数内嵌套局部泛型枚举）。
    private enum PrefetchCardOutcome: Sendable {
        case fetched(StudyWord, StudyPreview)
        case abortPrefetch
        case skipCard
    }

    /// 后台受控滑窗预拉窗口大小（与整合计划约定保持一致：从当前卡起最多预拉 20 张）。
    nonisolated static let prefetchWindowSize = 20
    /// 后台受控滑窗预拉单批最大并发数（最多同时并发 4 张卡，避免压垮后端与弱网）。
    nonisolated static let prefetchBatchSize = 4

    @Published private(set) var mode: Mode = .flashcard
    @Published private(set) var answer = ""
    @Published private(set) var firstAnswer: String?
    @Published private(set) var spellingCheck: StudySpellingPracticeResult?
    @Published private(set) var correction = ""
    @Published private(set) var correctionCheck: StudySpellingPracticeResult?
    @Published private(set) var spellingRating: StudyRating = .good
    @Published private(set) var isCheckingSpelling = false
    @Published private(set) var scope: Scope = .all
    @Published private(set) var cards: [StudyCard] = []
    @Published private(set) var completedCount = 0
    @Published private(set) var totalCount = 0
    @Published private(set) var isFlipped = false
    // 浏览位置与完成数分开：切词不代表评分，也不能删除尚未提交的卡片。
    @Published private(set) var currentIndex = 0
    // 沉浸偏好属于本次学习页面，重置单张卡片时保留，不写入账号或磁盘。
    @Published private(set) var isImmersive = false
    @Published private(set) var navigationDirection: StudySwipeDirection = .next
    @Published private(set) var isLoading = false
    @Published private(set) var isPreparingCard = false
    @Published private(set) var isSubmitting = false
    @Published private(set) var hasLoaded = false
    @Published private(set) var schedulingEnabled = true
    @Published private(set) var word: StudyWord?
    @Published private(set) var preview: StudyPreview?
    @Published private(set) var errorMessage: String?
    @Published private(set) var hasPendingReview = false
    @Published private(set) var lastCompletedCard: StudyCompletedCard?
    /// 当前是否处于断网回落后的本机离线练习态（仅在传输层网络异常且存在已绑定离线缓存时置为 `true`）。
    @Published private(set) var isOfflineMode = false
    /// 离线练习或本机暂存评分的轻量状态提示（例如“已暂存本机（待同步 2 条）”）。
    @Published private(set) var offlineNotice: String?
    /// 当前账号待同步到服务端的离线闪卡评分条数（实时同步自 `OfflineReviewQueueStore`）。
    @Published private(set) var pendingReviewCount = 0
    /// 后台同步协调器是否正在执行补传。
    @Published private(set) var isSyncingOfflineReviews = false
    /// 最近一次离线补传的结果或错误提示，用于学习页紧凑状态条展示。
    @Published private(set) var syncStatusMessage: String?
    /// 是否需要提示用户手动点击「重试」恢复同步。
    @Published private(set) var syncNeedsManualRetry = false

    private let service: StudyService
    // 发音复用词典的真人音频及 TTS 回退服务，继续使用学习页的登录客户端。
    let dictionaryService: DictionaryService
    // 生词本复用本次登录的客户端；由学习模型提供入口依赖，不必修改 RootTabView 或 Core。
    let wordbookService: WordbookService
    // 语法与闪卡共享同一登录客户端，但答题状态由语法页面独立管理，不改变闪卡队列。
    let grammarService: GrammarService
    // 配对只读取题目，不复用闪卡的评分流程；依赖从这里传入，不必改动根 Tab 或新建全局客户端。
    let matchingService: MatchingService
    // 学习聚合页仍复用这个依赖；学习 Tab 的快捷入口已迁往聊天页，不影响既有聚合路由。
    let speakingTasksService: SpeakingTasksService
    // 笔记本仅复用登录客户端；筛选、词条操作与自由练习均由独立模型管理。
    let notebookService: NotebookService
    private let sessionContext: SessionContext
    private let sessionIdentifier: UUID
    /// 可选账号级离线缓存仓库与快照适配器：默认 nil 保持既有测试零额外请求与 100% 兼容。
    private let offlineCache: OfflineCacheStore?
    private let snapshotStore: StudyOfflineSnapshotStore?
    /// 可选账号级待同步评分队列与补传协调器。
    private let reviewQueue: OfflineReviewQueueStore?
    private let syncCoordinator: OfflineReviewSyncCoordinator?
    /// 活跃学习期 pin 租约：保护闪卡聚合快照在练习期间不被大音频 LRU 淘汰，随模型释放自动归还。
    private var studyPinLease: OfflineCachePinLease?
    /// 当前运行中的后台受控滑窗预拉任务（用户评分、切词、切范围、切模式或断网时立即取消让路）。
    private var prefetchTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []
    private var pending: PendingReview?
    private var needsMoreQueue = false
    #if DEBUG
    /// 仅用于调试截图直达「闪卡背面评分」态：首张卡详情与间隔就绪后自动翻面一次，不影响普通学习与单测。
    private var debugAutoFlipPending = false

    /// 供调试种子模式在进入页面前设置初始学习模式（闪卡/拼写）及是否自动翻开首张闪卡。
    func configureDebugSeed(mode: Mode, autoFlipFirstCard: Bool) {
        self.mode = mode
        self.debugAutoFlipPending = autoFlipFirstCard
    }
    #endif

    init(
        service: StudyService,
        sessionContext: SessionContext = .shared,
        offlineCache: OfflineCacheStore? = nil,
        reviewQueue: OfflineReviewQueueStore? = nil,
        syncCoordinator: OfflineReviewSyncCoordinator? = nil
    ) {
        self.service = service
        dictionaryService = DictionaryService(client: service.client)
        wordbookService = WordbookService(client: service.client)
        grammarService = GrammarService(client: service.client)
        matchingService = MatchingService(client: service.client)
        speakingTasksService = SpeakingTasksService(client: service.client)
        notebookService = NotebookService(client: service.client)
        self.sessionContext = sessionContext
        sessionIdentifier = sessionContext.identifier
        self.offlineCache = offlineCache
        self.snapshotStore = offlineCache.map { StudyOfflineSnapshotStore(cacheStore: $0) }
        self.reviewQueue = reviewQueue
        self.syncCoordinator = syncCoordinator
        if let snapshotStore = self.snapshotStore {
            self.studyPinLease = snapshotStore.acquireStudyPin()
        }
        bindOfflineObservers()
    }

    var currentCard: StudyCard? { cards.indices.contains(currentIndex) ? cards[currentIndex] : nil }
    // 闪卡和未判定的拼写草稿都允许切词；resetCard 会清掉旧草稿，浏览本身不计分。
    // canReload 同时检查首次答案、pending 和请求锁，判定开始后不能切走冻结中的成绩。
    var canNavigate: Bool { canReload && isCurrentSession }
    var canGoPrevious: Bool { canNavigate && (currentIndex > 0 || lastCompletedCard != nil) }
    var canGoNext: Bool { canNavigate && currentIndex + 1 < cards.count }
    // 评分始终占据固定位置，学习模式翻面前只禁用按钮，避免翻面时卡片突然缩短。
    var showsRatings: Bool { mode == .flashcard }
    // 沉浸与 Web 一致，直接显示答案；拼写题面不能因保留了沉浸偏好而提前泄露英文。
    var showsAnswer: Bool { mode == .flashcard && (isFlipped || isImmersive) }
    var isComplete: Bool { hasLoaded && cards.isEmpty && !isLoading && !needsMoreQueue }
    /// 队列、详情和预览全部齐备才允许评分；三个网络阶段共用互斥条件，挡住连点与交错提交。
    private var isReady: Bool {
        isCurrentSession && currentCard != nil && word != nil && preview != nil && schedulingEnabled
            && !isSubmitting && !isLoading && !isPreparingCard && !isCheckingSpelling && pending == nil
    }
    // 沉浸直接看词义后自评；学习模式先回忆、翻面，再允许提交四档评级。
    var canRate: Bool { showsAnswer && isReady }
    var canReload: Bool {
        !isLoading && !isSubmitting && !isPreparingCard && !isCheckingSpelling
            && pending == nil && firstAnswer == nil
    }
    var canChangeMode: Bool { canReload && isCurrentSession }
    /// O3 阶段拼写判题强依赖服务端 `practice` 与发音校验，离线状态下显式禁用并引导切回闪卡。
    var isSpellingDisabledOffline: Bool { mode == .spelling && isOfflineMode }
    var canEditAnswer: Bool { mode == .spelling && !isOfflineMode && firstAnswer == nil && isReady }
    var canCheckSpelling: Bool {
        mode == .spelling && !isOfflineMode && isReady && spellingPrompt != nil && spellingCheck == nil
            && validSpellingLength(firstAnswer ?? answer)
    }
    var canCorrectSpelling: Bool {
        mode == .spelling && !isOfflineMode && isReady && spellingCheck?.correct == false && validSpellingLength(correction)
    }
    var canSubmitSpelling: Bool { mode == .spelling && !isOfflineMode && isReady && spellingCheck != nil }
    /// 是否允许点击状态条上的「立即同步 / 重试」按钮。
    var canSyncOfflineReviews: Bool {
        syncCoordinator != nil && pendingReviewCount > 0 && !isSyncingOfflineReviews && isCurrentSession
    }
    /// 是否需要在学习页顶部 status 区展示紧凑的离线/待同步状态条。
    /// 在线且待同步为 0 且无同步提示时返回 `false`，保证既有 375×667 布局高度 100% 不变。
    var showsOfflineStatusBar: Bool {
        isOfflineMode || pendingReviewCount > 0 || isSyncingOfflineReviews || syncStatusMessage != nil
    }
    var shownSpellingRatings: [StudyRating] { [.hard, .good, .easy] }
    var spellingPrompt: String? {
        // 题面只读释义，不输出英文答案或音标；听发音由卡片单独控制，空白译文继续尝试释义。
        StudyText.readable(word?.translation) ?? StudyText.readable(word?.definition)
    }
    var spellingIntervalText: String {
        preview?.intervalText(for: spellingCheck?.correct == false ? .again : spellingRating) ?? "正在读取…"
    }
    private var isCurrentSession: Bool { sessionContext.identifier == sessionIdentifier }

    func changeMode(_ mode: Mode) {
        guard canChangeMode, self.mode != mode else { return }
        cancelPrefetch()
        self.mode = mode
        // 只清除当前卡交互，不重取队列、不归零完成数，也不把闪卡英文带入拼写视图。
        resetInteraction()
        errorMessage = nil
    }

    /// 离线拼写提示区的一键切回闪卡快捷操作。
    func switchToFlashcardFromOfflineSpelling() {
        changeMode(.flashcard)
    }

    /// 手动触发离线评分队列同步；若同步成功且之前处于离线模式，会在安全状态下自动尝试恢复在线状态。
    func syncPendingReviewsManually() async {
        guard let coordinator = syncCoordinator, isCurrentSession else { return }
        let result = await coordinator.syncNow(manual: true)
        guard isCurrentSession else { return }
        if result.didConvergeAnyRecord && isOfflineMode && coordinator.isOnline {
            isOfflineMode = false
            offlineNotice = nil
        }
    }

    /// 供单元测试确定性等待当前后台受控滑窗预拉任务完成，彻底避免 `sleep` 等待。
    func waitForPrefetchIfRunning() async {
        await prefetchTask?.value
    }

    func updateAnswer(_ text: String) {
        guard canEditAnswer else { return }
        answer = text
    }

    func updateCorrection(_ text: String) {
        guard mode == .spelling, isReady, spellingCheck?.correct == false else { return }
        correction = text
        correctionCheck = nil
    }

    func selectSpellingRating(_ rating: StudyRating) {
        guard canSubmitSpelling, spellingCheck?.correct == true, shownSpellingRatings.contains(rating) else { return }
        spellingRating = rating
    }

    private func validSpellingLength(_ text: String) -> Bool {
        // Java @Size(max = 255) 按 UTF-16 长度验证。空答案合法，服务端会将其判为错误。
        text.utf16.count <= 255
    }

    /// 首页的“开始”会回到第一张尚未评分的卡。评分成功时已经从 cards 移除该词，
    /// 因此无需清空已完成数，也不需要为首页重新创建一份独立的学习队列。
    func startToday() {
        guard canChangeMode else { return }
        open(scope: .all)
        mode = .flashcard
        if currentIndex != 0 {
            currentIndex = 0
            // 旧详情属于之前浏览的词，交给学习页的 loadIfNeeded 补齐新卡详情。
            resetCard()
        } else {
            resetInteraction()
        }
    }

    /// 单词中心先同步选好范围再切换，避免页面自动加载抢先请求另一个范围。
    /// 同范围的未完成学习保持原卡；待确认答案也不能被入口按钮覆盖。
    func open(scope: Scope) {
        guard canReload, isCurrentSession, self.scope != scope || isComplete else { return }
        cancelPrefetch()
        self.scope = scope
        cards = []
        currentIndex = 0
        completedCount = 0
        totalCount = 0
        lastCompletedCard = nil
        hasLoaded = false
        needsMoreQueue = false
        errorMessage = nil
        resetCard()
    }

    func loadIfNeeded() async {
        if !hasLoaded {
            await load(scope: scope)
        } else if currentCard != nil && (word == nil || (schedulingEnabled && preview == nil)) {
            // 首次进入后立即切 Tab 可能取消详情请求；返回时补齐，不能停在永久“正在读取”。
            await retryCard()
        }
    }

    /// 同范围刷新保留卡片顺序、完成数和当前输入；切范围才开启新一轮。
    /// 409/404 恢复通过 resetCurrentCard 强制撤销旧答案，不能把旧成绩套到新版本上。
    func load(scope: Scope, resetCurrentCard: Bool = false) async {
        guard canReload, isCurrentSession else { return }
        cancelPrefetch()
        let preserveProgress = hasLoaded && self.scope == scope
        let previousID = currentCard?.id
        let writeToken = snapshotStore?.captureWriteToken()
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let queue = try await fetchQueue(scope: scope)
            try Task.checkCancellation()
            guard isCurrentSession else { return }

            // 若注入了待同步评分队列，先确保磁盘记录已加载，并剔除已在待同步队列中的词条避免重复刷卡。
            if let reviewQueue {
                await reviewQueue.loadFromDisk()
                guard isCurrentSession else { return }
            }
            let queuedIDs = reviewQueue?.queuedWordIDs ?? []
            let filteredItems = queuedIDs.isEmpty
                ? queue.items
                : queue.items.filter { !queuedIDs.contains($0.wordId) }

            isOfflineMode = false
            offlineNotice = nil

            if let snapshotStore, let writeToken {
                await snapshotStore.saveQueue(queue, scope: scope, token: writeToken)
            }

            if preserveProgress {
                // 保留仍在服务端队列中的旧卡次序，再追加新出现的卡；被移除的词不会继续出题。
                let oldIDs = Set(cards.map(\.wordId))
                let refreshed = Dictionary(filteredItems.map { ($0.wordId, $0) }, uniquingKeysWith: { _, last in last })
                cards = cards.compactMap { refreshed[$0.wordId] }
                    + filteredItems.filter { !oldIDs.contains($0.wordId) }
            } else {
                cards = filteredItems
                completedCount = 0
                lastCompletedCard = nil
            }
            // 同范围刷新以词条 ID 恢复浏览位置；索引可能因服务器移除旧卡而改变。
            currentIndex = preserveProgress ? (cards.firstIndex { $0.id == previousID } ?? 0) : 0
            self.scope = scope
            totalCount = completedCount + cards.count
            schedulingEnabled = queue.schedulingEnabled
            needsMoreQueue = false
            hasLoaded = true
            if !preserveProgress || previousID != currentCard?.id || resetCurrentCard { resetCard() }
            await prepareCard()
        } catch is CancellationError {
            // 被取消的初次加载不会设置 hasLoaded，返回页面时可以再次尝试。
        } catch {
            guard isCurrentSession else { return }
            // 仅传输层网络异常且已绑定离线缓存仓库时，才允许回落读取本机健康快照；401/403/404/5xx 严禁回落。
            if OfflineFallbackPolicy.shouldFallbackToOfflineCache(for: error),
               let snapshotStore,
               snapshotStore.cacheStore.isBound {
                if let reviewQueue {
                    await reviewQueue.loadFromDisk()
                    guard isCurrentSession else { return }
                }
                let queuedIDs = reviewQueue?.queuedWordIDs ?? []
                let cachedQueue = await snapshotStore.loadQueue(scope: scope)
                let bundle = await snapshotStore.loadCardsBundle()
                guard isCurrentSession else { return }

                if let cachedQueue {
                    let playableCards = cachedQueue.items.filter { card in
                        !queuedIDs.contains(card.wordId) && bundle[card.wordId] != nil
                    }
                    if !playableCards.isEmpty {
                        isOfflineMode = true
                        self.scope = scope
                        if !preserveProgress {
                            completedCount = 0
                            lastCompletedCard = nil
                        }
                        cards = playableCards
                        currentIndex = preserveProgress ? (cards.firstIndex { $0.id == previousID } ?? 0) : 0
                        totalCount = completedCount + cards.count
                        schedulingEnabled = cachedQueue.schedulingEnabled
                        needsMoreQueue = false
                        hasLoaded = true
                        errorMessage = nil
                        offlineNotice = "当前离线，可继续练习已缓存的 \(playableCards.count) 张闪卡。"
                        if !preserveProgress || previousID != currentCard?.id || resetCurrentCard { resetCard() }
                        if let current = currentCard, let snapshot = bundle[current.wordId] {
                            self.word = snapshot.word
                            self.preview = snapshot.preview
                        }
                        return
                    }
                }
                isOfflineMode = true
                offlineNotice = "当前离线，本机暂无已缓存的可练闪卡。"
                errorMessage = "当前离线且暂无已缓存闪卡，请联网后重试。"
                return
            }
            errorMessage = "学习队列加载失败，请重试。"
        }
    }

    func setImmersive(_ enabled: Bool) {
        // 胶囊是可重复点按的按钮；点击已选项不应把已经翻开的卡片重新遮住。
        guard mode == .flashcard, isImmersive != enabled else { return }
        isImmersive = enabled
        // 离开沉浸后回到学习正面，让用户重新回忆；沉浸是否显示答案由 showsAnswer 决定。
        isFlipped = false
    }

    func navigate(_ direction: StudySwipeDirection) async {
        guard canNavigate else { return }
        let target = currentIndex + (direction == .next ? 1 : -1)
        guard cards.indices.contains(target) else { return }
        cancelPrefetch()
        navigationDirection = direction
        currentIndex = target
        resetCard()
        // 只读取词条和间隔，不提交 review；用户返回时仍可为跳过的词评分。
        await prepareCard()
    }

    func flip() {
        guard mode == .flashcard, currentCard != nil, !isImmersive else { return }
        // 请求期间仍可翻看内容；评分锁只控制 canRate，不控制卡片本身。
        isFlipped.toggle()
    }

    func rate(_ rating: StudyRating) async {
        guard canRate, isCurrentSession, let card = currentCard, let preview = preview else { return }
        // 用户主动评分时立刻取消在途后台预拉，把网络带宽与并发资源完全让给正式评分提交。
        cancelPrefetch()
        let request = StudyReviewRequest(wordId: card.wordId, expectedVersion: preview.version, rating: rating)
        let key = UUID()

        // 离线模式下且已绑定待同步评分队列：直接原子暂存本机并推进下一张缓存卡，不伪造服务端完成回执。
        if isOfflineMode, reviewQueue != nil, offlineCache?.isBound == true {
            await enqueueFlashcardAndAdvance(card: card, request: request, idempotencyKey: key)
            return
        }

        pending = PendingReview(body: request, answer: nil, key: key)
        hasPendingReview = true
        await sendPending()
    }

    func checkSpelling() async {
        guard canCheckSpelling, let card = currentCard else { return }
        cancelPrefetch()
        // 必须在第一个 await 之前冻结输入并上锁；即使请求失败，也只能重判这份首次答案。
        if firstAnswer == nil { firstAnswer = answer }
        guard let firstAnswer = firstAnswer else { return }
        isCheckingSpelling = true
        errorMessage = nil
        defer { isCheckingSpelling = false }
        do {
            let check = try await service.practice(StudySpellingPracticeRequest(wordId: card.wordId, answer: firstAnswer))
            try Task.checkCancellation()
            guard isCurrentSession, currentCard?.id == card.id else { return }
            guard check.wordId == card.wordId else { throw APIError.invalidResponse }
            spellingCheck = check
        } catch {
            guard isCurrentSession else { return }
            if await recoverUnavailableSpellingCard(error) { return }
            if case APIError.http(let status, _, _) = error, status == 400 {
                // 参数被明确拒绝时没有发生判定；允许修改原输入，避免只能反复提交非法正文。
                resetInteraction()
                answer = firstAnswer
                errorMessage = "拼写参数无效，请检查输入后重试。"
            } else {
                errorMessage = "首次拼写尚未判定，请重试。重试会使用首次输入的答案。"
            }
        }
    }

    /// 页面使用的一步操作：先冻结并判定首次答案，只有首答正确才自动正式保存、进入下一词。
    /// 保留 checkSpelling / submitSpelling 的手动接口，纠错和旧调用方仍可单独控制两个阶段。
    func checkSpellingAndAdvance() async {
        // 入口检查必须发生在 await 之前；第二次点击不能借第一轮的判定结果再发一次正式请求。
        guard canCheckSpelling, let cardID = currentCard?.id else { return }
        await checkSpelling()
        // 404/409 可能在判定过程中刷新队列，取消或换会话也不能把旧操作续接到新卡片。
        guard !Task.isCancelled, isCurrentSession, currentCard?.id == cardID,
              spellingCheck?.correct == true else { return }
        await submitSpelling()
    }

    /// 离开拼写页面只丢弃尚未冻结的草稿；收键盘不调用这里，因此重新聚焦仍能继续输入。
    /// 首次答案及 pending 是成绩凭据，即使网络失败或正在提交也不能在视图消失时清掉。
    func clearSpellingDraftOnLeave(cardID: String?) {
        // 旧卡片的退出动画可能晚于新卡输入；只有离开的那张卡仍为当前卡时才允许清理。
        guard mode == .spelling, let cardID = cardID, currentCard?.id == cardID else { return }
        if firstAnswer == nil { answer = "" }
        correction = ""
        correctionCheck = nil
    }

    func checkCorrection() async {
        guard canCorrectSpelling, let card = currentCard else { return }
        isCheckingSpelling = true
        correctionCheck = nil
        errorMessage = nil
        defer { isCheckingSpelling = false }
        do {
            let check = try await service.practice(StudySpellingPracticeRequest(wordId: card.wordId, answer: correction))
            try Task.checkCancellation()
            guard isCurrentSession, currentCard?.id == card.id else { return }
            guard check.wordId == card.wordId else { throw APIError.invalidResponse }
            // 纠错单独存放，不能覆盖 spellingCheck / firstAnswer，否则会把首次错误改成正确。
            correctionCheck = check
        } catch {
            guard isCurrentSession else { return }
            if await recoverUnavailableSpellingCard(error) { return }
            errorMessage = "纠错判定失败，请重试；首次成绩不会改变。"
        }
    }

    /// 词条移除等明确业务拒绝不能无限重判；先释放 practice 锁，再按当前范围恢复队列。
    /// 网络断开或 5xx 不走这里，首次答案仍被冻结，避免重试改变首次成绩。
    private func recoverUnavailableSpellingCard(_ error: Error) async -> Bool {
        guard case APIError.http(let status, _, _) = error, status == 404 || status == 409 else { return false }
        isCheckingSpelling = false
        resetInteraction()
        preview = nil
        await load(scope: scope, resetCurrentCard: true)
        if errorMessage == nil { errorMessage = "词条状态已改变，已刷新学习队列，请重新作答。" }
        return true
    }

    func submitSpelling() async {
        guard canSubmitSpelling, let card = currentCard, let preview = preview,
              let firstAnswer = firstAnswer, let check = spellingCheck else { return }
        pending = PendingReview(
            body: StudyReviewRequest(wordId: card.wordId, expectedVersion: preview.version,
                                     rating: check.correct ? spellingRating : .again),
            answer: firstAnswer, key: UUID()
        )
        hasPendingReview = true
        await sendPending()
    }

    func retryReview() async {
        guard pending != nil, !isSubmitting, isCurrentSession else { return }
        await sendPending()
    }

    func retryCard() async {
        guard canReload, currentCard != nil, isCurrentSession else { return }
        await prepareCard()
    }

    /// 每批最多 100 项。只有把后续队列成功读空，才把“这一批用完”变成完成态。
    func loadMore() async {
        guard needsMoreQueue, !isLoading, isCurrentSession else { return }
        cancelPrefetch()
        let writeToken = snapshotStore?.captureWriteToken()
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let queue = try await fetchQueue(scope: scope)
            try Task.checkCancellation()
            guard isCurrentSession else { return }
            let queuedIDs = reviewQueue?.queuedWordIDs ?? []
            let filteredItems = queuedIDs.isEmpty
                ? queue.items
                : queue.items.filter { !queuedIDs.contains($0.wordId) }
            if let snapshotStore, let writeToken {
                await snapshotStore.saveQueue(queue, scope: scope, token: writeToken)
            }
            isOfflineMode = false
            offlineNotice = nil
            cards = filteredItems
            currentIndex = 0
            totalCount += cards.count
            schedulingEnabled = queue.schedulingEnabled
            needsMoreQueue = false
            resetCard()
            await prepareCard()
        } catch is CancellationError {
        } catch {
            errorMessage = "本批评分已保存，后续队列读取失败，请重试。"
        }
    }

    private func fetchQueue(scope: Scope) async throws -> StudyQueue {
        if scope == .due { return try await service.due() }
        return try await service.queue()
    }

    private func resetInteraction() {
        isFlipped = false
        answer = ""
        firstAnswer = nil
        spellingCheck = nil
        correction = ""
        correctionCheck = nil
        spellingRating = .good
    }

    private func resetCard() {
        resetInteraction()
        word = nil
        preview = nil
    }

    private func prepareCard() async {
        guard let card = currentCard, isCurrentSession else { return }
        isPreparingCard = true
        errorMessage = nil
        defer { isPreparingCard = false }

        // 已处于离线模式时直接从本机聚合快照读取，绝不向断网环境发送无意义请求。
        if isOfflineMode, let snapshotStore, snapshotStore.cacheStore.isBound {
            if let snapshot = await snapshotStore.loadCardSnapshot(wordId: card.wordId) {
                guard isCurrentSession, currentCard?.wordId == card.wordId else { return }
                self.word = snapshot.word
                self.preview = snapshot.preview
                return
            }
            preview = nil
            errorMessage = "该词条尚未离线缓存，请联网后重试。"
            return
        }

        let writeToken = snapshotStore?.captureWriteToken()
        do {
            // 详情与间隔并行读取；卡片已经可见，不用全屏加载态覆盖下一张正面。
            async let wordRequest = service.word(wordId: card.wordId)
            async let previewRequest = fetchPreview(for: card)
            let (word, preview) = try await (wordRequest, previewRequest)
            try Task.checkCancellation()
            guard isCurrentSession, currentCard?.wordId == card.wordId else { return }
            guard word.id == card.wordId, preview == nil || preview?.wordId == card.wordId else {
                throw APIError.invalidResponse
            }
            // 普通同范围刷新只更新词义和排期，保留尚未检查的输入和翻面状态。
            // 已冻结的首次答案禁止刷新；正式 409/404 则由专门恢复分支清除旧轮次。
            self.word = word
            self.preview = preview
            #if DEBUG
            if debugAutoFlipPending && mode == .flashcard && !isImmersive {
                debugAutoFlipPending = false
                isFlipped = true
            }
            #endif

            // 首卡就绪后先将当前卡写穿到本机快照，再启动后台「前 20 张、并发 4」受控滑窗预拉。
            if let snapshotStore, let writeToken, let preview {
                let protectedIDs = Set(cards.map(\.wordId))
                await snapshotStore.upsertCardSnapshots(
                    [(word: word, preview: preview)],
                    protectedWordIDs: protectedIDs,
                    token: writeToken
                )
                if isCurrentSession && !isOfflineMode && schedulingEnabled {
                    scheduleWindowPrefetch(token: writeToken)
                }
            }
        } catch is CancellationError {
        } catch {
            guard isCurrentSession else { return }
            // 在线切换卡片时如突遇断网，仅传输层网络异常允许平滑回落到该卡的本机完整快照。
            if OfflineFallbackPolicy.shouldFallbackToOfflineCache(for: error),
               let snapshotStore,
               snapshotStore.cacheStore.isBound,
               let snapshot = await snapshotStore.loadCardSnapshot(wordId: card.wordId) {
                guard isCurrentSession, currentCard?.wordId == card.wordId else { return }
                isOfflineMode = true
                offlineNotice = "网络已断开，正在使用本机缓存继续练习。"
                self.word = snapshot.word
                self.preview = snapshot.preview
                return
            }
            // 保留可见词义，但不再允许拿刷新失败前的预览评分；重试成功后才恢复资格。
            preview = nil
            errorMessage = "词条或评分间隔加载失败，请重试。"
        }
    }

    private func fetchPreview(for card: StudyCard) async throws -> StudyPreview? {
        // 对齐 Web：调度关闭仍可浏览词详情，但不发送一定会失败的预览请求。
        guard schedulingEnabled else { return nil }
        return try await service.preview(wordId: card.wordId)
    }

    private func sendPending() async {
        guard let request = pending, !isSubmitting else { return }
        isSubmitting = true
        errorMessage = nil
        do {
            let result: StudyReviewResult
            if let answer = request.answer {
                result = try await service.spelling(StudySpellingRequest(
                    wordId: request.body.wordId, expectedVersion: request.body.expectedVersion,
                    answer: answer, rating: request.body.rating
                ), idempotencyKey: request.key)
            } else {
                result = try await service.review(request.body, idempotencyKey: request.key)
            }
            try Task.checkCancellation()
            guard isCurrentSession else { isSubmitting = false; return }
            guard result.wordId == request.body.wordId, result.rating == request.body.rating,
                  result.version > request.body.expectedVersion else {
                throw APIError.invalidResponse
            }
            // 拼写响应必须明确确认首次对错；字段缺失或与该次请求矛盾时保留幂等键等待重试。
            if request.answer != nil, result.firstCorrect != (request.body.rating != .again) {
                throw APIError.invalidResponse
            }
            // 回看只记录已确认结果；超时或坏响应不能显示成“已保存”。
            if let word = word { lastCompletedCard = StudyCompletedCard(word: word, result: result) }
            // 在线评分成功后立即失效该词旧的本机预览快照，避免稍后断网拿到旧 expectedVersion。
            await snapshotStore?.invalidateCard(wordId: request.body.wordId)
            pending = nil
            hasPendingReview = false
            completedCount += 1
            // 用户可能跳到队列中间再评分，因此必须移除当前词，不能固定移除首项。
            cards.remove(at: currentIndex)
            currentIndex = min(currentIndex, max(0, cards.count - 1))
            navigationDirection = .next
            resetCard()
            isSubmitting = false
            // 只有服务器确认成功才移走卡片；最后一张后重读队列，覆盖超过 100 张的到期任务。
            if cards.isEmpty {
                needsMoreQueue = true
                await loadMore()
            } else {
                await prepareCard()
            }
        } catch {
            isSubmitting = false
            guard isCurrentSession else { return }
            if case APIError.http(let status, let code, _) = error {
                if status == 409 || status == 404 {
                    // 旧版本已无效，先清除首次答案锁、本地旧快照和预览；即使刷新失败也不能重交旧版本。
                    await snapshotStore?.invalidateCard(wordId: request.body.wordId)
                    pending = nil
                    hasPendingReview = false
                    resetInteraction()
                    preview = nil
                    await load(scope: scope, resetCurrentCard: true)
                    // 加载失败的提示优先保留，不能声称队列刷新成功。
                    if errorMessage == nil {
                        errorMessage = code == "CARD_VERSION_CONFLICT"
                            ? "卡片已在其他页面更新，已刷新卡片和间隔。请重新确认后再评级。"
                            : "卡片状态已改变，已刷新学习队列。"
                    }
                    return
                }
                if status == 400 {
                    await snapshotStore?.invalidateCard(wordId: request.body.wordId)
                    pending = nil
                    hasPendingReview = false
                    // 400 是明确拒绝，释放首次作答锁并撤销预览，允许重新读取后重新确认。
                    resetInteraction()
                    preview = nil
                    errorMessage = "评分参数无效，请刷新卡片后重试。"
                    return
                }
            }
            // 闪卡正式提交途中若遇传输层网络断开，且已注入并绑定离线评分队列：
            // 沿用同一个 Idempotency-Key 原子落盘暂存，不虚增服务端完成数，立即推进下一张已缓存卡。
            // HTTP 5xx、解码错误、取消、拼写提交或未注入离线队列仍严格保留既有原地 pending 重试语义。
            if request.answer == nil,
               OfflineFallbackPolicy.shouldFallbackToOfflineCache(for: error),
               reviewQueue != nil,
               offlineCache?.isBound == true,
               let card = currentCard,
               card.wordId == request.body.wordId {
                let enqueued = await enqueueFlashcardAndAdvance(
                    card: card,
                    request: request.body,
                    idempotencyKey: request.key,
                    enteredOfflineDuringSubmit: true
                )
                if enqueued || errorMessage != nil {
                    return
                }
            }
            // 网络断开、5xx、取消、无法解码成功响应，都不能证明服务器未保存。
            // 原请求和 UUID 一起保留；用户只能重试原提交，不能换个评分制造第二次写入。
            errorMessage = "本次提交尚待确认。重试会保留原答案与请求编号，已经保存的评级不会重复计算。"
        }
    }

    // MARK: - O3 离线队列观察、评分暂存与后台受控滑窗预拉

    /// 绑定 `OfflineReviewQueueStore` 与 `OfflineReviewSyncCoordinator` 的只读状态流，
    /// 让学习页紧凑状态条实时反映待同步条数、同步中、最近同步摘要与手动重试提示。
    private func bindOfflineObservers() {
        if let reviewQueue {
            pendingReviewCount = reviewQueue.pendingCount
            reviewQueue.$pendingCount
                .receive(on: RunLoop.main)
                .sink { [weak self] count in
                    self?.pendingReviewCount = count
                }
                .store(in: &cancellables)
        }

        if let syncCoordinator {
            isSyncingOfflineReviews = syncCoordinator.isSyncing
            syncNeedsManualRetry = syncCoordinator.needsManualRetry
            syncStatusMessage = syncCoordinator.lastSyncError ?? syncCoordinator.lastSyncSummary

            syncCoordinator.$isSyncing
                .receive(on: RunLoop.main)
                .sink { [weak self] syncing in
                    self?.isSyncingOfflineReviews = syncing
                }
                .store(in: &cancellables)

            syncCoordinator.$needsManualRetry
                .receive(on: RunLoop.main)
                .sink { [weak self] needsRetry in
                    self?.syncNeedsManualRetry = needsRetry
                }
                .store(in: &cancellables)

            Publishers.CombineLatest(syncCoordinator.$lastSyncError, syncCoordinator.$lastSyncSummary)
                .receive(on: RunLoop.main)
                .sink { [weak self] errorText, summaryText in
                    self?.syncStatusMessage = errorText ?? summaryText
                }
                .store(in: &cancellables)

            syncCoordinator.$syncCompletedVersion
                .dropFirst()
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in
                    guard let self, self.isCurrentSession else { return }
                    if self.isOfflineMode && syncCoordinator.isOnline {
                        self.isOfflineMode = false
                        self.offlineNotice = nil
                    }
                }
                .store(in: &cancellables)
        }
    }

    /// 取消当前正在运行的后台受控滑窗预拉任务（确保评分、切词、切范围、切模式或断网立即让路）。
    private func cancelPrefetch() {
        prefetchTask?.cancel()
        prefetchTask = nil
    }

    /// 启动后台「前 20 张、每批并发 4 张」受控滑窗预拉：
    /// 1. 自动跳过已在待同步队列或本机已有最新版本的卡片（`preview.version >= card.version`）；
    /// 2. 遇到首次传输层网络错误或 401 立刻终止整轮预拉防空转；
    /// 3. 单卡失败静默跳过，绝不覆盖页面 `errorMessage` 或锁住 `canRate`。
    private func scheduleWindowPrefetch(token: OfflineCacheWriteToken) {
        guard let snapshotStore,
              snapshotStore.cacheStore.isBound,
              !isOfflineMode,
              schedulingEnabled,
              isCurrentSession else {
            return
        }

        cancelPrefetch()

        let startIndex = max(0, currentIndex)
        let endIndex = min(cards.count, startIndex + Self.prefetchWindowSize)
        guard startIndex < endIndex else { return }

        let windowCards = Array(cards[startIndex..<endIndex])
        let protectedWordIDs = Set(cards.map(\.wordId))
        let queuedWordIDs = reviewQueue?.queuedWordIDs ?? []
        let service = self.service

        prefetchTask = Task { [weak self] in
            guard let self else { return }
            let existingBundle = await snapshotStore.loadCardsBundle(expectedGeneration: token.generation)
            guard !Task.isCancelled, self.isCurrentSession, !self.isOfflineMode else { return }

            // 筛选尚未缓存或服务端版本号已更新的候选卡，保留窗口内原始顺序。
            let candidates = windowCards.filter { card in
                guard !queuedWordIDs.contains(card.wordId) else { return false }
                if let cached = existingBundle[card.wordId], cached.preview.version >= card.version {
                    return false
                }
                return true
            }
            guard !candidates.isEmpty else { return }

            var offset = 0
            while offset < candidates.count {
                guard !Task.isCancelled,
                      self.isCurrentSession,
                      !self.isOfflineMode,
                      self.schedulingEnabled,
                      snapshotStore.cacheStore.generation == token.generation,
                      snapshotStore.cacheStore.clearGeneration == token.clearGeneration else {
                    return
                }

                let batchEnd = min(candidates.count, offset + Self.prefetchBatchSize)
                let batch = Array(candidates[offset..<batchEnd])
                offset = batchEnd

                var fetchedSnapshots: [(word: StudyWord, preview: StudyPreview)] = []
                var shouldAbort = false

                await withTaskGroup(of: PrefetchCardOutcome.self) { group in
                    for card in batch {
                        group.addTask {
                            do {
                                try Task.checkCancellation()
                                async let wordReq = service.word(wordId: card.wordId)
                                async let previewReq = service.preview(wordId: card.wordId)
                                let (fetchedWord, fetchedPreview) = try await (wordReq, previewReq)
                                guard fetchedWord.id == card.wordId, fetchedPreview.wordId == card.wordId else {
                                    return .skipCard
                                }
                                return .fetched(fetchedWord, fetchedPreview)
                            } catch is CancellationError {
                                return .abortPrefetch
                            } catch {
                                if OfflineFallbackPolicy.shouldFallbackToOfflineCache(for: error) {
                                    return .abortPrefetch
                                }
                                if case APIError.http(let status, _, _) = error, status == 401 {
                                    return .abortPrefetch
                                }
                                return .skipCard
                            }
                        }
                    }

                    for await outcome in group {
                        switch outcome {
                        case .fetched(let word, let preview):
                            fetchedSnapshots.append((word: word, preview: preview))
                        case .abortPrefetch:
                            shouldAbort = true
                            group.cancelAll()
                        case .skipCard:
                            break
                        }
                    }
                }

                if !fetchedSnapshots.isEmpty,
                   !Task.isCancelled,
                   self.isCurrentSession {
                    await snapshotStore.upsertCardSnapshots(
                        fetchedSnapshots,
                        protectedWordIDs: protectedWordIDs,
                        token: token
                    )
                }

                if shouldAbort {
                    return
                }
            }
        }
    }

    /// 将当前闪卡评分原子暂存至本机待同步队列，并安全推进到下一张已缓存闪卡：
    /// - 绝不虚增 `completedCount`，绝不伪造 `lastCompletedCard` 与服务端 `dueAt`；
    /// - 入队成功后立即失效该词本机旧预览快照，防止断网用旧 `expectedVersion` 重刷；
    /// - 当队列满 500 条或写盘失败时明确提示且绝不丢弃当前评分。
    @discardableResult
    private func enqueueFlashcardAndAdvance(
        card: StudyCard,
        request: StudyReviewRequest,
        idempotencyKey: UUID,
        enteredOfflineDuringSubmit: Bool = false
    ) async -> Bool {
        guard let reviewQueue, let offlineCache, offlineCache.isBound else {
            return false
        }
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }

        do {
            _ = try await reviewQueue.enqueueFlashcard(
                wordId: request.wordId,
                wordText: card.word,
                expectedVersion: request.expectedVersion,
                rating: request.rating,
                idempotencyKey: idempotencyKey,
                expectedGeneration: offlineCache.generation
            )
            guard isCurrentSession else { return false }

            // 立即清除该词的本机旧预览快照与队列快照记录，杜绝后续拿过期版本号重复评分。
            await snapshotStore?.invalidateCard(wordId: request.wordId)
            guard isCurrentSession else { return false }

            isOfflineMode = true
            pending = nil
            hasPendingReview = false
            pendingReviewCount = reviewQueue.pendingCount

            // 只从本轮剩余队列移除该词并同步调整 totalCount，绝不伪造服务端已确认的 completedCount。
            if cards.indices.contains(currentIndex), cards[currentIndex].wordId == request.wordId {
                cards.remove(at: currentIndex)
            } else if let idx = cards.firstIndex(where: { $0.wordId == request.wordId }) {
                cards.remove(at: idx)
            }
            // 若在提交途中突遇断网，顺带过滤掉剩余队列中尚未缓存完整快照的卡片，确保后续每张离线卡片都完整可练。
            if enteredOfflineDuringSubmit, let snapshotStore {
                let bundle = await snapshotStore.loadCardsBundle()
                let queuedIDs = reviewQueue.queuedWordIDs
                cards = cards.filter { !queuedIDs.contains($0.wordId) && bundle[$0.wordId] != nil }
            }

            totalCount = completedCount + cards.count
            currentIndex = min(currentIndex, max(0, cards.count - 1))
            navigationDirection = .next
            resetCard()
            needsMoreQueue = false

            if enteredOfflineDuringSubmit {
                offlineNotice = "网络中断，评分已暂存本机（待同步 \(reviewQueue.pendingCount) 条），联网后自动补传。"
            } else {
                offlineNotice = "评分已暂存本机（待同步 \(reviewQueue.pendingCount) 条），联网后自动补传。"
            }

            if !cards.isEmpty {
                await prepareCard()
            }
            return true
        } catch {
            guard isCurrentSession else { return false }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "暂存离线评分失败，请重试。"
            return false
        }
    }
}
