import AppKit
import ApplicationServices

/// Shows a small, nonactivating grip only over an exposed pair of windows.
@MainActor
final class WindowJunctionHandle {
    private weak var group: WindowSynchronizationGroup?
    private var panel: NSPanel?
    private var hoverTask: Task<Void, Never>?
    private var releasePending = false
    private var settlingUntil: ContinuousClock.Instant?
    private lazy var systemAccessibility = AXUIElementCreateSystemWide()

    private var isSettling: Bool {
        settlingUntil.map { ContinuousClock.now < $0 } == true
    }

    isolated deinit {
        hoverTask?.cancel()
        panel?.orderOut(nil)
    }

    func start(for group: WindowSynchronizationGroup) {
        self.group = group
        startHoverTask()
    }

    func refreshAfterResize() {
        // The window server's onscreen bounds can lag behind successful AX readback.
        // Poll briefly at frame cadence while those bounds catch up with the junction.
        settlingUntil = ContinuousClock.now.advanced(by: .milliseconds(150))
        startHoverTask()
    }

    private func startHoverTask() {
        hoverTask?.cancel()
        hoverTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.refresh()
                let interval: Duration = self?.isSettling == true ? .milliseconds(16) : .milliseconds(50)
                do { try await Task.sleep(for: interval) } catch { return }
            }
        }
    }

    func stop() {
        hoverTask?.cancel()
        hoverTask = nil
        panel?.orderOut(nil)
        panel = nil
        group = nil
        releasePending = false
        settlingUntil = nil
    }

    private func refresh(at mouse: CGPoint = NSEvent.mouseLocation) {
        if group?.isDraggingJunction == true {
            let released = NSEvent.pressedMouseButtons & 1 == 0
            // A system interruption can swallow mouseUp. Allow a polling interval
            // for a normal mouseUp to arrive before cancelling the gesture.
            if released, releasePending {
                (panel?.contentView as? WindowJunctionGripView)?.clearDrag()
                panel?.orderOut(nil)
                group?.endJunctionDrag(offset: 0, interrupted: true)
            }
            releasePending = released
            return
        }
        releasePending = false
        guard NSEvent.pressedMouseButtons == 0,
              let (frame, primaryTop) = exposedGrip(at: mouse) else {
            if let panel, panel.isVisible { panel.orderOut(nil) }
            return
        }
        let panel = panel ?? makePanel()
        let screenFrame = WindowGeometry.accessibilityRect(frame, primaryTop: primaryTop)
        if panel.frame != screenFrame { panel.setFrame(screenFrame, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func exposedGrip(at mouse: CGPoint) -> (CGRect, primaryTop: CGFloat)? {
        guard let pair = group?.junctionPair,
              let junction = WindowPairGeometry.junction(for: pair.frames),
              let primaryTop = NSScreen.screens.first?.frame.maxY else { return nil }
        let y = primaryTop - mouse.y
        let margin: CGFloat = 10
        let halfWidth: CGFloat = 14
        let hoverReach: CGFloat = panel?.isVisible == true || isSettling ? halfWidth : 8
        let height = min(44, junction.height - 2 * margin)
        guard height > 0, abs(mouse.x - junction.minX) < hoverReach,
              y >= junction.minY + margin, y < junction.maxY - margin else { return nil }
        // Keep the grip in place while the pointer is inside it.
        let originY = min(max(y - height / 2, junction.minY + margin), junction.maxY - margin - height)
        var grip = CGRect(x: junction.minX - halfWidth, y: originY, width: 2 * halfWidth, height: height)
        if let panel, panel.isVisible {
            let old = WindowGeometry.accessibilityRect(panel.frame, primaryTop: primaryTop)
            if old.midX == grip.midX, old.height == height,
               old.minY >= junction.minY + margin, old.maxY <= junction.maxY - margin,
               old.contains(CGPoint(x: mouse.x, y: y)) {
                grip = old
            }
        }
        let screens = NSScreen.screens.map { WindowGeometry.accessibilityRect($0.frame, primaryTop: primaryTop) }
        guard let screen = screens.first(where: { $0.contains(grip) }),
              isExposed(grip, on: screen, frames: pair.frames, members: pair.members) else { return nil }
        return (grip, primaryTop)
    }

    private func isExposed(_ grip: CGRect, on screen: CGRect, frames: [CGRect], members: [TrackedWindow]) -> Bool {
        // Window Server provides front-to-back bounds and PIDs. Inspect only the
        // narrow strip around the pointer and exclude our own floating grip.
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                        kCGNullWindowID) as? [[String: Any]] else { return false }
        var sides = Set(frames.indices)
        var requiresHitTest = false
        for window in windows {
            guard let id = window[kCGWindowNumber as String] as? Int, id != panel?.windowNumber,
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  let layer = window[kCGWindowLayer as String] as? Int, layer >= 0,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let value = window[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: value as CFDictionary),
                  bounds.intersects(grip) else { continue }
            // A display-sized system surface can be transparent and report alpha 1.
            if layer > 0, bounds.contains(screen) {
                requiresHitTest = true
                continue
            }
            // Probe each side separately. The three-point gap avoids counting a
            // small overlap between the two tracked windows as an obstruction.
            for index in frames.indices where sides.contains(index) {
                let x = index == 0 ? grip.minX : grip.midX + 3
                let side = CGRect(x: x, y: grip.minY, width: grip.width / 2 - 3, height: grip.height)
                guard bounds.intersects(side) else { continue }
                guard pid == members[index].pid,
                      abs(bounds.minX - frames[index].minX) <= 3,
                      abs(bounds.minY - frames[index].minY) <= 3,
                      abs(bounds.maxX - frames[index].maxX) <= 3,
                      abs(bounds.maxY - frames[index].maxY) <= 3 else { return false }
                sides.remove(index)
            }
            if sides.isEmpty {
                guard requiresHitTest else { return true }
                return windowAt(x: grip.minX - 2, y: grip.midY, matches: members[0]) &&
                    windowAt(x: grip.maxX + 2, y: grip.midY, matches: members[1])
            }
        }
        return false
    }

    private func windowAt(x: CGFloat, y: CGFloat, matches window: TrackedWindow) -> Bool {
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemAccessibility, Float(x), Float(y), &element) == .success,
              let element else { return false }
        if CFEqual(element, window.element) { return true }
        var containingWindow: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &containingWindow) == .success &&
            containingWindow.map { CFEqual($0, window.element) } == true
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        let view = WindowJunctionGripView()
        view.onBegin = { [weak self] point in
            guard let self, let group = self.group else { return false }
            guard self.exposedGrip(at: point) != nil else {
                group.rejectJunctionClick()
                return false
            }
            return group.beginJunctionDrag()
        }
        view.onDrag = { [weak self] offset in self?.group?.previewJunctionDrag(offset: offset) }
        view.onEnd = { [weak self] offset in
            self?.panel?.orderOut(nil)
            self?.group?.endJunctionDrag(offset: offset)
        }
        panel.contentView = view
        self.panel = panel
        return panel
    }
}

@MainActor
private final class WindowJunctionGripView: NSView {
    private static let horizontalArrows = NSImage(systemSymbolName: "arrow.left.and.right",
                                                   accessibilityDescription: "Redimensionner les deux fenêtres")?
        .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold)
            .applying(.init(paletteColors: [.white])))
    var onBegin: ((CGPoint) -> Bool)?
    var onDrag: ((CGFloat) -> Void)?
    var onEnd: ((CGFloat) -> Void)?
    private var startX: CGFloat?

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        if #available(macOS 15, *) {
            addCursorRect(bounds, cursor: .columnResize(directions: [.left, .right]))
        } else {
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = screenPoint(for: event)
        guard onBegin?(point) == true else { return }
        startX = point.x
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startX else { return }
        onDrag?(screenPoint(for: event).x - startX)
    }

    override func mouseUp(with event: NSEvent) {
        guard let startX else { return }
        clearDrag()
        onEnd?(screenPoint(for: event).x - startX)
    }

    func clearDrag() {
        startX = nil
        needsDisplay = true
    }

    private func screenPoint(for event: NSEvent) -> CGPoint {
        window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.01).setFill()
        dirtyRect.fill()
        guard startX == nil else { return }
        let height = min(24, bounds.height)
        let capsule = CGRect(x: bounds.minX, y: bounds.midY - height / 2, width: bounds.width, height: height)
        let grip = NSBezierPath(roundedRect: capsule.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
        NSColor.systemBlue.setFill()
        grip.fill()
        NSColor.white.withAlphaComponent(0.85).setStroke()
        grip.lineWidth = 1
        grip.stroke()
        if let arrows = Self.horizontalArrows {
            arrows.draw(in: CGRect(x: bounds.midX - arrows.size.width / 2,
                                   y: bounds.midY - arrows.size.height / 2,
                                   width: arrows.size.width, height: arrows.size.height))
        }
    }
}
