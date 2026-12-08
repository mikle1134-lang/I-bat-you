import AppKit
import QuartzCore
import SwiftUI

/// Borderless, transparent floating panel that hosts the Liquid Glass popover with zero native
/// square-corner artifacts and full control over open/close animations.
final class FloatingGlassPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Non-flipped layer-backed container transformed by Core Animation during open/close.
private final class AnimationContainerView: NSView {
    override var isFlipped: Bool { false }
}

/// `NSHostingView` that reports whenever SwiftUI invalidates its intrinsic size (sparkline, top-app rows or
/// the brightness banner arriving after the panel was first measured), so the panel can be re-fitted.
@MainActor
private final class SizeReportingHostingView: NSHostingView<MenuBarPopoverView> {
    var onIntrinsicSizeInvalidated: (() -> Void)?

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        onIntrinsicSizeInvalidated?()
    }
}

/// Reusable AppKit container that pairs a single `NSVisualEffectView` (masked and layer-clipped
/// to `24pt` continuous rounded corners) with the SwiftUI `MenuBarPopoverView` and a clean
/// rounded `CGPath` drop shadow — guaranteeing zero grey corner halos and zero bottom clipping.
@MainActor
final class GlassPopoverHostView: NSView {
    let shadowView = NSView()
    let clipView = NSView()
    let visualEffectView = NSVisualEffectView()
    let hostingView: NSHostingView<MenuBarPopoverView>
    private let sizeReporter: SizeReportingHostingView

    /// Fired (coalesced, next run-loop turn) when the SwiftUI content's natural size changed after layout.
    var onContentSizeChange: (() -> Void)?
    private var isMeasuring = false
    private var pendingRefit = false

    let cardWidth: CGFloat = MenuBarPopoverView.cardWidth
    let cornerRadius: CGFloat = MenuBarPopoverView.cornerRadius
    let sideMargin: CGFloat = 34
    let topMargin: CGFloat = 10
    let bottomMargin: CGFloat = 40

    override var isFlipped: Bool { false }

    init(rootView: MenuBarPopoverView, blendingMode: NSVisualEffectView.BlendingMode = .behindWindow) {
        let reporter = SizeReportingHostingView(rootView: rootView)
        self.sizeReporter = reporter
        self.hostingView = reporter
        super.init(frame: .zero)

        reporter.onIntrinsicSizeInvalidated = { [weak self] in
            guard let self, !self.isMeasuring, !self.pendingRefit else { return }
            self.pendingRefit = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pendingRefit = false
                self.onContentSizeChange?()
            }
        }

        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        // 1. Outer shadow holder (not clipped so the rounded shadow spreads naturally)
        shadowView.wantsLayer = true
        shadowView.layer?.backgroundColor = NSColor.clear.cgColor
        shadowView.layer?.masksToBounds = false
        shadowView.layer?.shadowColor = NSColor.black.cgColor
        shadowView.layer?.shadowOpacity = 0.24
        shadowView.layer?.shadowRadius = 16
        shadowView.layer?.shadowOffset = CGSize(width: 0, height: -8)

        // 2. Hard 24pt continuous corner clip container (clips BOTH NSVisualEffectView AND NSHostingView)
        clipView.wantsLayer = true
        clipView.layer?.cornerRadius = cornerRadius
        clipView.layer?.cornerCurve = .continuous
        clipView.layer?.masksToBounds = true
        clipView.layer?.backgroundColor = NSColor.clear.cgColor

        // 3. Adaptive Liquid Glass behind-window blur (adapts automatically to Light & Dark mode)
        visualEffectView.material = .popover
        visualEffectView.blendingMode = blendingMode
        visualEffectView.state = .active
        visualEffectView.wantsLayer = true
        visualEffectView.layer?.cornerRadius = cornerRadius
        visualEffectView.layer?.cornerCurve = .continuous
        visualEffectView.layer?.masksToBounds = true
        visualEffectView.maskImage = Self.makeStretchableMaskImage(cornerRadius: cornerRadius)

        // 4. SwiftUI content
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        if #available(macOS 13.0, *) {
            hostingView.sizingOptions = [.intrinsicContentSize]
        }

        clipView.addSubview(visualEffectView)
        clipView.addSubview(hostingView)
        shadowView.addSubview(clipView)
        addSubview(shadowView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Updates all subview frames and the rounded shadow path to an exact SwiftUI-measured card height,
    /// avoiding `NSHostingView.fittingSize` returning stale/undersized heights during live state changes.
    @discardableResult
    func applyCardHeight(_ rawHeight: CGFloat) -> NSSize {
        let cardHeight = ceil(max(360, rawHeight))
        let totalWidth = cardWidth + (sideMargin * 2)
        let totalHeight = cardHeight + topMargin + bottomMargin

        let totalRect = NSRect(x: 0, y: 0, width: totalWidth, height: totalHeight)
        let cardFrame = NSRect(x: sideMargin, y: bottomMargin, width: cardWidth, height: cardHeight)
        let cardBounds = NSRect(x: 0, y: 0, width: cardWidth, height: cardHeight)

        self.frame = totalRect
        shadowView.frame = cardFrame
        clipView.frame = cardBounds
        visualEffectView.frame = cardBounds
        hostingView.frame = cardBounds

        shadowView.layer?.shadowPath = CGPath(
            roundedRect: cardBounds,
            cornerWidth: cornerRadius,
            cornerHeight: cornerRadius,
            transform: nil
        )

        return totalRect.size
    }

    /// Computes initial natural height of the SwiftUI content and updates all subview frames
    /// and the rounded shadow path so the bottom is never clipped.
    @discardableResult
    func updateLayoutForFittingSize() -> NSSize {
        isMeasuring = true
        defer { isMeasuring = false }
        hostingView.invalidateIntrinsicContentSize()
        hostingView.layoutSubtreeIfNeeded()
        return applyCardHeight(hostingView.fittingSize.height)
    }

    /// Template mask image (`isTemplate = true` — alpha channel masks WindowServer backdrop blur).
    private static func makeStretchableMaskImage(cornerRadius: CGFloat) -> NSImage {
        let dim = (cornerRadius * 2) + 4
        let size = NSSize(width: dim, height: dim)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.clear.setFill()
            rect.fill()
            let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
            NSColor.black.setFill()
            path.fill()
            return true
        }
        image.isTemplate = true
        image.capInsets = NSEdgeInsets(
            top: cornerRadius,
            left: cornerRadius,
            bottom: cornerRadius,
            right: cornerRadius
        )
        image.resizingMode = .stretch
        return image
    }
}

/// Manages the macOS menu bar `NSStatusItem` and the custom Liquid Glass `FloatingGlassPanel`.
@MainActor
final class MenuBarPanelController: NSObject {
    private enum PanelState: String {
        case closed, opening, open, closing
    }

    // MARK: Animation tuning (open curve and its exact time-reverse for closing)
    private let animationDuration: CFTimeInterval = 0.32
    private let collapsedScaleX: CGFloat = 0.30
    private let collapsedScaleY: CGFloat = 0.06
    private let openCurve = CAMediaTimingFunction(controlPoints: 0.20, 0.90, 0.30, 1.00)
    private let closeCurve = CAMediaTimingFunction(controlPoints: 0.70, 0.00, 0.80, 0.10)

    // MARK: State
    private let viewModel: MonitorViewModel
    private let onOpenDashboard: () -> Void

    private var statusItem: NSStatusItem?
    private var panel: FloatingGlassPanel?
    private var animView: AnimationContainerView?
    private var glassHost: GlassPopoverHostView?

    private(set) var stateDescription: String = PanelState.closed.rawValue
    private var state: PanelState = .closed {
        didSet { stateDescription = state.rawValue }
    }
    private var animationGeneration: Int = 0
    private var anchorInLayer: CGPoint = .zero
    private var lastToggleTime: TimeInterval = 0

    private var globalClickMonitor: Any?
    private var localEventMonitor: Any?
    private var lastStatusLabel: String = ""
    private var lastStatusIcon: String = ""
    private var lastMascotPercent: Int = -1
    private var lastMascotCharging: Bool = false
    private var lastMeasuredTotalSize: NSSize = .zero
    private var lastSwiftUICardHeight: CGFloat = 0
    private var lastVisibleTopAppCount: Int = -1
    private var lastPopoverActiveSlot: String? = nil
    private var lastPopoverShowedBrightnessNotice: Bool = false
    private let statusFont = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize - 1, weight: .medium)
    private var statusSymbolCache: [String: NSImage] = [:]

    var isPanelVisible: Bool { panel?.isVisible ?? false }

    init(viewModel: MonitorViewModel, onOpenDashboard: @escaping () -> Void) {
        self.viewModel = viewModel
        self.onOpenDashboard = onOpenDashboard
        super.init()
        setupStatusItem()
        // Event-driven status bar updates — zero separate 1.5s RunLoop timer wakeups!
        viewModel.onMenuBarUpdate = { [weak self] in
            self?.handleTelemetryTick()
        }
    }

    func tearDown() {
        viewModel.onMenuBarUpdate = nil
        removeEventMonitors()
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
        }
    }

    // MARK: - Setup

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseDown])
            button.imagePosition = .imageLeading
            button.imageHugsTitle = true
        }
        statusItem = item
        updateStatusItemAppearance(force: true)
    }

    private func setupPanel() {
        let popoverView = MenuBarPopoverView(
            vm: viewModel,
            onOpenDashboard: { [weak self] in
                self?.closePanel()
                self?.onOpenDashboard()
            },
            onMeasuredHeight: { [weak self] height in
                self?.handleMeasuredSwiftUIHeight(height)
            }
        )
        let host = GlassPopoverHostView(rootView: popoverView, blendingMode: .behindWindow)
        host.onContentSizeChange = { [weak self] in
            self?.refitPanelIfNeeded()
        }
        let initialSize = host.updateLayoutForFittingSize()
        self.lastMeasuredTotalSize = initialSize
        let rect = NSRect(origin: .zero, size: initialSize)

        let panel = FloatingGlassPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false // Explicit CGPath shadow inside GlassPopoverHostView avoids any rectangular shadow halo!
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.animationBehavior = .none

        let root = NSView(frame: rect)
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.clear.cgColor

        let animView = AnimationContainerView(frame: rect)
        animView.wantsLayer = true
        animView.layer?.backgroundColor = NSColor.clear.cgColor

        animView.addSubview(host)
        root.addSubview(animView)
        panel.contentView = root

        self.panel = panel
        self.animView = animView
        self.glassHost = host
    }

    /// Called directly by SwiftUI's `GeometryReader` whenever `activePopoverContent`'s true height
    /// changes (e.g., plugging/unplugging charger hiding/showing the brightness notice).
    private func handleMeasuredSwiftUIHeight(_ cardHeight: CGFloat) {
        guard cardHeight > 100 else { return }
        lastSwiftUICardHeight = cardHeight
        guard state == .open, let host = glassHost else { return }
        let newSize = host.applyCardHeight(cardHeight)
        if abs(newSize.height - lastMeasuredTotalSize.height) > 0.5 {
            lastMeasuredTotalSize = newSize
            positionPanelUnderStatusItem(totalSize: newSize)
        }
    }

    /// Re-measures the SwiftUI content and resizes/repositions the open panel when its natural height
    /// changed (data arriving after open). Only runs once the open animation has settled (`state == .open`)
    /// so `animView.frame` and `anchorInLayer` are never mutated mid-scale-animation.
    private func refitPanelIfNeeded() {
        guard state == .open, let host = glassHost else { return }
        let newSize = lastSwiftUICardHeight > 100
            ? host.applyCardHeight(lastSwiftUICardHeight)
            : host.updateLayoutForFittingSize()
        if abs(newSize.height - lastMeasuredTotalSize.height) > 0.5 {
            lastMeasuredTotalSize = newSize
            positionPanelUnderStatusItem(totalSize: newSize)
        }
    }

    private func handleTelemetryTick() {
        updateStatusItemAppearance(force: false)
        let currentTopCount = min(3, viewModel.liveTopApps.count)
        let activeSlot = viewModel.activeExperimentSlot
        let showsBrightnessNotice = viewModel.showHighBrightnessNotice
        if state == .open,
           (currentTopCount != lastVisibleTopAppCount
                || activeSlot != lastPopoverActiveSlot
                || showsBrightnessNotice != lastPopoverShowedBrightnessNotice) {
            lastVisibleTopAppCount = currentTopCount
            lastPopoverActiveSlot = activeSlot
            lastPopoverShowedBrightnessNotice = showsBrightnessNotice
            refitPanelIfNeeded()
        }
    }

    private func updateStatusItemAppearance(force: Bool) {
        guard let button = statusItem?.button else { return }
        let iconName = viewModel.menuBarIconName
        let label = viewModel.menuBarLabel
        let battery = viewModel.menuBarBattery
        let mascotPercent = battery?.chargePercent ?? 0
        let mascotCharging = (battery?.isCharging == true) || (battery?.isPluggedIn == true) || ((battery?.adapterPowerW ?? 0) > 0.5)

        // Easter-egg mascot (full-color character + fill-gauge battery, cached per charge state)
        // replaces the SF Symbol. The glyph is redrawn only when percent or charging changes.
        let usesMascot = viewModel.usesMascotMenuBarIcon
        let effectiveIcon = usesMascot ? "ibatyou.mascot" : iconName
        let mascotChanged = usesMascot && (mascotPercent != lastMascotPercent || mascotCharging != lastMascotCharging)
        if force || effectiveIcon != lastStatusIcon || mascotChanged {
            lastStatusIcon = effectiveIcon
            lastMascotPercent = mascotPercent
            lastMascotCharging = mascotCharging
            if usesMascot {
                button.image = MenuBarMascotGlyph.image(percent: mascotPercent, isCharging: mascotCharging)
            } else if let cached = statusSymbolCache[iconName] {
                button.image = cached
            } else if let symbol = NSImage(systemSymbolName: iconName, accessibilityDescription: "I bat you") {
                symbol.isTemplate = true
                statusSymbolCache[iconName] = symbol
                button.image = symbol
            }
        }

        if force || label != lastStatusLabel {
            lastStatusLabel = label
            if label.isEmpty {
                button.attributedTitle = NSAttributedString(string: "")
            } else {
                // No leading space: imageHugsTitle + a 2pt gap in tightenStatusItemLength()
                // already separate the glyph from the text.
                button.attributedTitle = NSAttributedString(string: label, attributes: [.font: statusFont])
            }
        }

        tightenStatusItemLength(force: force)
    }

    /// Match neighboring menu-bar extras: `variableLength` plus the default
    /// `NSStatusBarButton` insets left a noticeable gap on both sides of our item.
    /// Pin the length to the image + title plus a tight 3pt side inset (and a 2pt
    /// image-to-title gap), which is close to system items like Wi-Fi.
    private func tightenStatusItemLength(force: Bool) {
        guard let item = statusItem, let button = item.button else { return }
        let imageW = button.image?.size.width ?? 0
        let titleW = button.attributedTitle.string.isEmpty ? 0 : ceil(button.attributedTitle.size().width)
        let gap: CGFloat = (imageW > 0 && titleW > 0) ? 2 : 0
        let side: CGFloat = 0
        let width = ceil(imageW + gap + titleW + side * 2)
        if force || abs(item.length - width) > 0.5 {
            item.length = width
        }
        if force {
            let bounds = button.bounds
            let line = "length=\(item.length) imageW=\(imageW) titleW=\(titleW) gap=\(gap) side=\(side) buttonBounds=\(bounds.width)x\(bounds.height)\n"
            let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ibatyou-status-item-width.txt")
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    // MARK: - Toggle

    @objc private func handleStatusItemClick(_ sender: Any?) {
        togglePanel()
    }

    func togglePanel() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastToggleTime > 0.08 else { return }
        lastToggleTime = now

        switch state {
        case .closed, .closing:
            openPanel()
        case .open, .opening:
            closePanel()
        }
    }

    // MARK: - Open / Close

    func openPanel() {
        if panel == nil {
            setupPanel()
        }
        guard let panel, let layer = animView?.layer, let host = glassHost else { return }

        viewModel.isPopoverVisible = true
        host.visualEffectView.state = .active
        if state == .closed {
            lastVisibleTopAppCount = min(3, viewModel.liveTopApps.count)
            lastPopoverActiveSlot = viewModel.activeExperimentSlot
            lastPopoverShowedBrightnessNotice = viewModel.showHighBrightnessNotice
            let measuredSize = host.updateLayoutForFittingSize()
            lastMeasuredTotalSize = measuredSize
            positionPanelUnderStatusItem(totalSize: measuredSize)
            setModel(layer: layer, transform: collapsedTransform(), opacity: 0)
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }

        state = .opening
        statusItem?.button?.highlight(true)
        panel.makeKey()
        installEventMonitors()

        animate(layer: layer, expand: true) { [weak self] in
            guard let self, self.state == .opening else { return }
            self.state = .open
            self.refitPanelIfNeeded()
        }

        // Single post-open safety net in case async data (sparkline / brightness) arrives right after animation ends.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { [weak self] in
            self?.refitPanelIfNeeded()
        }
    }

    func closePanel() {
        guard let panel, let layer = animView?.layer else { return }
        guard state == .open || state == .opening else { return }

        state = .closing
        statusItem?.button?.highlight(false)
        removeEventMonitors()

        animate(layer: layer, expand: false) { [weak self, weak panel] in
            guard let self, self.state == .closing else { return }
            self.glassHost?.visualEffectView.state = .inactive
            panel?.orderOut(nil)
            self.state = .closed
            self.viewModel.isPopoverVisible = false
            self.releasePanelResources()
        }
    }

    /// Drops the SwiftUI hosting view, blur view and Charts/Metal backing of the closed popover.
    /// It is rebuilt on the next open (same path as the very first open), so a closed menu bar
    /// app does not keep ~50 MB of popover UI alive.
    private func releasePanelResources() {
        guard state == .closed else { return }
        panel?.contentView = nil
        panel = nil
        animView = nil
        glassHost = nil
        lastMeasuredTotalSize = .zero
        lastSwiftUICardHeight = 0
        lastVisibleTopAppCount = -1
        MemoryTrim.scheduleAfterUIClose()
    }

    private func animate(layer: CALayer, expand: Bool, completion: @escaping () -> Void) {
        animationGeneration += 1
        let generation = animationGeneration

        let presentation = layer.presentation()
        let fromTransform = presentation?.transform ?? layer.transform
        let fromOpacity = presentation?.opacity ?? layer.opacity

        let toTransform = expand ? CATransform3DIdentity : collapsedTransform()
        let toOpacity: Float = expand ? 1 : 0

        let progress = CGFloat(max(0, min(1, fromOpacity)))
        let remaining = expand ? (1 - progress) : progress
        let duration = max(0.12, animationDuration * CFTimeInterval(max(0.15, remaining)))

        layer.removeAllAnimations()
        setModel(layer: layer, transform: toTransform, opacity: toOpacity)

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            Task { @MainActor in
                guard let self, self.animationGeneration == generation else { return }
                completion()
            }
        }

        let transformAnim = CABasicAnimation(keyPath: "transform")
        transformAnim.fromValue = NSValue(caTransform3D: fromTransform)
        transformAnim.toValue = NSValue(caTransform3D: toTransform)
        transformAnim.duration = duration
        transformAnim.timingFunction = expand ? openCurve : closeCurve

        let opacityAnim = CABasicAnimation(keyPath: "opacity")
        opacityAnim.fromValue = fromOpacity
        opacityAnim.toValue = toOpacity
        opacityAnim.duration = duration * 0.75
        opacityAnim.beginTime = expand ? 0 : CACurrentMediaTime() + duration * 0.25
        opacityAnim.fillMode = .backwards
        opacityAnim.timingFunction = CAMediaTimingFunction(name: expand ? .easeOut : .easeIn)

        layer.add(transformAnim, forKey: "ibatyou.transform")
        layer.add(opacityAnim, forKey: "ibatyou.opacity")
        CATransaction.commit()
    }

    private func setModel(layer: CALayer, transform: CATransform3D, opacity: Float) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = transform
        layer.opacity = opacity
        CATransaction.commit()
    }

    private func collapsedTransform() -> CATransform3D {
        let a = anchorInLayer
        let toOrigin = CATransform3DMakeTranslation(-a.x, -a.y, 0)
        let scale = CATransform3DMakeScale(collapsedScaleX, collapsedScaleY, 1)
        let back = CATransform3DMakeTranslation(a.x, a.y, 0)
        return CATransform3DConcat(CATransform3DConcat(toOrigin, scale), back)
    }

    private func positionPanelUnderStatusItem(totalSize: NSSize) {
        guard let panel,
              let host = glassHost,
              let animView,
              let rootView = panel.contentView else { return }

        let totalWidth = totalSize.width
        let totalHeight = totalSize.height
        let rect = NSRect(origin: .zero, size: totalSize)
        rootView.frame = rect
        animView.frame = rect

        let buttonScreenRect: NSRect
        if let button = statusItem?.button, let buttonWindow = button.window {
            buttonScreenRect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        } else {
            buttonScreenRect = NSRect(x: 800, y: 860, width: 80, height: 24)
        }
        let iconCenterX = buttonScreenRect.midX

        let screenFrame = statusItem?.button?.window?.screen?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        var originX = iconCenterX - totalWidth / 2
        let minX = screenFrame.minX - host.sideMargin + 8
        let maxX = screenFrame.maxX - totalWidth + host.sideMargin - 8
        originX = max(minX, min(originX, maxX))

        // Sit right underneath the menu bar with full bottom shadow room included
        let originY = buttonScreenRect.minY - totalHeight + 4
        panel.setFrame(NSRect(x: originX, y: originY, width: totalWidth, height: totalHeight), display: true)

        let cardLeft = originX + host.sideMargin
        let localX = max(host.cardWidth * 0.12, min(host.cardWidth * 0.88, iconCenterX - cardLeft))
        anchorInLayer = CGPoint(x: host.sideMargin + localX, y: totalHeight - host.topMargin)
    }

    // MARK: - Outside Click & Escape Dismissal

    private func installEventMonitors() {
        removeEventMonitors()

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isMouseOverStatusItem() else { return }
                self.closePanel()
            }
        }

        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown, event.keyCode == 53 {
                self.closePanel()
                return nil
            }
            if event.type == .leftMouseDown,
               let window = event.window,
               window !== self.panel,
               window !== self.statusItem?.button?.window,
               !self.isMouseOverStatusItem() {
                self.closePanel()
            }
            return event
        }
    }

    private func isMouseOverStatusItem() -> Bool {
        guard let button = statusItem?.button, let window = button.window else { return false }
        let rect = window.convertToScreen(button.convert(button.bounds, to: nil)).insetBy(dx: -2, dy: -2)
        return rect.contains(NSEvent.mouseLocation)
    }

    private func removeEventMonitors() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
    }
}
