import UIKit
import os

/// 默认以 30Hz 为上限。连续三帧超标才降档，避免一次冷启动编译滤镜就误判整台设备。
struct GlassFrameBudget {
    private(set) var frequency = 30
    private var overruns = 0

    mutating func record(main: TimeInterval, background: TimeInterval) {
        overruns = main > 0.002 || background > 0.008 ? overruns + 1 : 0
        if overruns >= 3 {
            frequency = frequency == 30 ? 15 : 0
            overruns = 0
        }
    }

    static func canSample(lowPower: Bool, thermal: ProcessInfo.ThermalState) -> Bool {
        !lowPower && (thermal == .nominal || thermal == .fair)
    }
}

/// 每个实际表面只缓存最近一张透明位图，缓存中没有业务内容。尺寸来自最终布局，
/// 不是 makeUIView 时常见的零尺寸。滚动换图和开关采样都不需要重算边光。
@MainActor
final class GlassRimView: UIView {
    private struct Key: Equatable {
        let size: CGSize
        let scale: CGFloat
        let dark: Bool
        let increased: Bool
    }

    private var style: (scale: CGFloat, dark: Bool, increased: Bool)?
    private var key: Key?
    private var task: Task<Void, Never>?

    func configure(scale: CGFloat, dark: Bool, increased: Bool) {
        isOpaque = false
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        style = (scale, dark, increased)
        setNeedsLayout()
    }

    #if DEBUG
    // 截图测试需要明确的完成信号；正式构建不提供等待接口，主线程也不会同步等待位图。
    func finishDrawing() async { await task?.value }
    #endif

    func clear() {
        task?.cancel()
        task = nil
        key = nil
        style = nil
        layer.contents = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let style else { return }
        let next = Key(size: bounds.size, scale: style.scale, dark: style.dark, increased: style.increased)
        guard key != next else { return }
        task?.cancel()
        key = next
        layer.contents = nil
        layer.contentsScale = style.scale
        guard !bounds.isEmpty else { return }
        let job = Task.detached(priority: .userInitiated) {
            GlassOptics.rim(size: next.size, scale: next.scale, dark: next.dark, increased: next.increased)
        }
        task = Task { [weak self] in
            // 旋转或换主题会使旧任务失效；即使旧线程晚返回也不能覆盖新的轮廓。
            let image = await withTaskCancellationHandler(operation: { await job.value }, onCancel: { job.cancel() })
            guard !Task.isCancelled, self?.key == next else { return }
            self?.layer.contents = image
        }
    }
}

/// UIKit 只绘制外壳。按钮仍由 SwiftUI 放在上面，触摸、焦点和辅助功能均不由此视图接管。
@MainActor
final class GlassSurfaceView: UIView {
    private let clipped = UIView()
    private let material = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    private let band = CALayer()
    private let tint = CALayer()
    private let rim = GlassRimView(frame: .zero)
    private var configuration: GlassSurfaceConfiguration?
    private weak var source: GlassBackdropSource?
    private var laidOutSize: CGSize = .zero

    // 没有合格源时甚至不创建 CIContext。后台只处理不可变截图，不接触视图树。
    private lazy var renderer = GlassFrameRenderer()
    private var renderTask: Task<Void, Never>?
    private var observations: [NSKeyValueObservation] = []
    private var observedIDs: [ObjectIdentifier] = []
    private var budget = GlassFrameBudget()
    private var generation: UInt64 = 0
    private var pending = false
    private var scheduled = false
    private var displayLink: CADisplayLink?
    private var scrolled = false
    private var active = true
    private var expiry: DispatchWorkItem?
    #if DEBUG
    private var didLogSamplingSuccess = false
    #endif
    private static let log = OSLog(subsystem: "EnglishLearning", category: "GlassSurface")

    var isRefreshing: Bool { displayLink != nil }
    var hasRefractionTexture: Bool { band.contents != nil }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        // 外层允许阴影溢出，只有内层进行圆角裁剪。UIVisualEffectView 不指定 alpha，保持系统实时模糊。
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowRadius = GlassSurfacePolicy.shadowRadius
        layer.shadowOffset = CGSize(width: 0, height: GlassSurfacePolicy.shadowYOffset)
        clipped.clipsToBounds = true
        addSubview(clipped)
        clipped.addSubview(material)
        for overlay in [band, tint] { clipped.layer.addSublayer(overlay) }
        clipped.addSubview(rim)
    }

    required init?(coder: NSCoder) { nil }

    func configure(_ next: GlassSurfaceConfiguration, source: GlassBackdropSource?) {
        guard configuration != next || self.source !== source else { return }
        stopSampling()
        #if DEBUG
        didLogSamplingSuccess = false
        #endif
        if self.source?.surface === self { self.source?.surface = nil }
        self.source = source
        source?.surface = self
        configuration = next
        overrideUserInterfaceStyle = next.dark ? .dark : .light
        withoutAnimations {
            layer.shadowOpacity = Float(next.dark ? GlassSurfacePolicy.darkShadowOpacity : GlassSurfacePolicy.lightShadowOpacity)
            tint.backgroundColor = UIColor.white.withAlphaComponent(CGFloat(next.tintAlpha)).cgColor
        }
        // 同一配置、同一尺寸只生成一次轮廓。滚动时只换 band.contents，绝不逐帧重画高光。
        laidOutSize = .zero
        setNeedsLayout()
        invalidateBackdrop()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let config = configuration, laidOutSize != bounds.size else { return }
        let size = bounds.size
        laidOutSize = size
        let radius = min(size.width, size.height) / 2
        withoutAnimations {
            clipped.frame = bounds
            clipped.layer.cornerRadius = radius
            layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: radius).cgPath
            material.frame = clipped.bounds
            for overlay in [band, tint] { overlay.frame = clipped.bounds }
            rim.frame = clipped.bounds
        }
        if config.highlights {
            rim.configure(scale: config.scale, dark: config.dark, increased: config.increased)
        } else {
            rim.clear()
        }
        invalidateBackdrop()
    }

    private func withoutAnimations(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        guard window != nil else {
            stopSampling()
            return
        }
        active = UIApplication.shared.applicationState == .active
        center.addObserver(self, selector: #selector(pause), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(resume), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(powerChanged), name: .NSProcessInfoPowerStateDidChange, object: nil)
        center.addObserver(self, selector: #selector(powerChanged), name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
        invalidateBackdrop()
    }

    override var isHidden: Bool {
        didSet {
            guard oldValue != isHidden else { return }
            if isHidden { stopSampling() } else { invalidateBackdrop() }
        }
    }

    @objc private func pause() {
        active = false
        stopSampling()
    }

    @objc private func resume() {
        active = true
        invalidateBackdrop()
    }

    @objc private func powerChanged() {
        // 系统电源通知并不保证从主线程送达，所有 UIKit 操作都切回主队列。
        DispatchQueue.main.async { [weak self] in self?.invalidateBackdrop() }
    }

    func disconnect() {
        NotificationCenter.default.removeObserver(self)
        if source?.surface === self { source?.surface = nil }
        source = nil
        stopSampling()
        rim.clear()
    }

    private var eligible: Bool {
        let process = ProcessInfo.processInfo
        return configuration?.sampling == true && source != nil && active && !isHidden && window != nil &&
            !bounds.isEmpty && budget.frequency > 0 && GlassFrameBudget.canSample(
                lowPower: process.isLowPowerModeEnabled, thermal: process.thermalState
            )
    }

    func stopSampling() {
        // 源、尺寸、主题和生命周期共享同一个代次。取消是协作式的，CI 已经开始的工作可能仍会返回。
        generation &+= 1
        renderTask?.cancel()
        pending = false
        scrolled = false
        stopClock()
        observations.removeAll()
        observedIDs.removeAll()
        expiry?.cancel()
        expiry = nil
        withoutAnimations { band.contents = nil }
    }

    func invalidateBackdrop() {
        stopSampling()
        guard eligible else {
            #if DEBUG
            if configuration?.sampling == true, window != nil, active, !isHidden, !bounds.isEmpty {
                let process = ProcessInfo.processInfo
                let reason: String
                if source == nil { reason = "安全来源不可用" }
                else if process.isLowPowerModeEnabled { reason = "低电量" }
                else if process.thermalState == .serious || process.thermalState == .critical { reason = "设备过热" }
                else if budget.frequency == 0 { reason = "连续超预算" }
                else { reason = "不可见或布局未完成" }
                print("G1 sampling=disabled reason=\(reason) frequency=\(budget.frequency)Hz")
            }
            #endif
            return
        }
        requestFrame()
    }

    #if DEBUG
    /// 只记录结果状态，不读入或输出截图、页面文本、账号和滚动内容。
    private func reportSamplingFailure(_ reason: String) {
        print("G1 sampling=disabled reason=\(reason) frequency=\(budget.frequency)Hz")
    }
    #endif

    private func observe(_ scrolls: [UIScrollView]) {
        let ids = scrolls.map(ObjectIdentifier.init)
        guard ids != observedIDs else { return }
        observedIDs = ids
        observations = scrolls.map { scroll in
            scroll.observe(\.contentOffset, options: [.old, .new]) { [weak self] _, change in
                guard change.oldValue != change.newValue else { return }
                DispatchQueue.main.async { [weak self] in self?.wakeClock() }
            }
        }
    }

    private func wakeClock() {
        guard eligible, !observations.isEmpty else { return }
        scrolled = true
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFramesPerSecond = budget.frequency
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func tick() {
        // 最后一次偏移也一定被消费。下一拍没有新事件就销毁时钟，而不是留一个空转的回调。
        guard scrolled else { stopClock(); return }
        scrolled = false
        requestFrame()
    }

    private func stopClock() {
        displayLink?.invalidate()
        displayLink = nil
    }

    private func requestFrame() {
        pending = true
        guard !scheduled, renderTask == nil else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scheduled = false
            guard self.pending else { return }
            self.pending = false
            self.captureFrame()
        }
    }

    private func captureFrame() {
        let start = CACurrentMediaTime()
        guard eligible, let config = configuration else {
            #if DEBUG
            reportSamplingFailure("表面不可见或策略已关闭")
            #endif
            stopSampling()
            return
        }
        guard let region = source?.region(for: self) else {
            #if DEBUG
            reportSamplingFailure("来源不唯一或正在转场")
            #endif
            stopSampling()
            return
        }
        guard let scrolls = GlassBackdropSource.scrollViews(in: region.view, intersecting: region.rect) else {
            #if DEBUG
            reportSamplingFailure("来源包含敏感输入或不支持的渲染层")
            #endif
            stopSampling()
            return
        }
        guard let snapshot = GlassBackdropSource.capture(view: region.view, rect: region.rect) else {
            #if DEBUG
            reportSamplingFailure("来源截图失败或超出尺寸预算")
            #endif
            stopSampling()
            return
        }
        observe(scrolls)
        let ticket = generation
        let rect = region.rect
        let captureTime = CACurrentMediaTime() - start
        renderTask = Task { [weak self, renderer] in
            let begin = CACurrentMediaTime()
            let result = await renderer.render(snapshot, canvas: config.canvas, dark: config.dark,
                                               displacePixels: config.displacement)
            guard let self else { return }
            self.renderTask = nil
            defer { if self.pending { self.requestFrame() } }
            guard self.generation == ticket, !Task.isCancelled else { return }
            let submit = CACurrentMediaTime()
            guard let result else {
                #if DEBUG
                self.reportSamplingFailure("位移标定、滤镜或纹理生成失败")
                #endif
                self.stopSampling()
                return
            }
            guard self.eligible, self.source?.region(for: self)?.rect == rect else {
                #if DEBUG
                self.reportSamplingFailure("渲染期间来源或设备策略改变")
                #endif
                self.stopSampling()
                return
            }
            // 一般业务内容没有覆盖所有动画的失效信号，因此不能无限保留最后一帧。
            // 只安排一次性撤图，不用轮询；静止后回到实时材质，旧图从捕获起最多存活 100ms。
            let remaining = 0.1 - (submit - start)
            self.expiry?.cancel()
            self.withoutAnimations { self.band.contents = remaining > 0 ? result : nil }
            if remaining > 0 {
                let clear = DispatchWorkItem { [weak self] in
                    guard let self, self.generation == ticket else { return }
                    self.withoutAnimations { self.band.contents = nil }
                }
                self.expiry = clear
                DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: clear)
            }
            let main = captureTime + (CACurrentMediaTime() - submit)
            self.budget.record(main: main, background: submit - begin)
            // Instruments 只收到耗时和档位，不记录任何图片、标题或账号信息。
            os_signpost(.event, log: Self.log, name: "GlassFrame", "main_ms=%f ci_ms=%f hz=%d displacement=%d",
                        main * 1000, (submit - begin) * 1000, self.budget.frequency, config.displacement ? 1 : 0)
            #if DEBUG
            if !self.didLogSamplingSuccess {
                self.didLogSamplingSuccess = true
                print("G1 sampling=active frequency=\(self.budget.frequency)Hz displacement=\(config.displacement)")
            }
            #endif
            if self.budget.frequency == 0 { self.stopSampling() }
            else { self.displayLink?.preferredFramesPerSecond = self.budget.frequency }
        }
    }
}
