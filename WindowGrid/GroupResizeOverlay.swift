import AppKit

/// A click-through preview: it never takes focus away from the window being resized.
@MainActor
final class GroupResizeOverlay {
    private var panel: NSPanel?
    private var dismissalTask: Task<Void, Never>?
    private var lastUpdate = ContinuousClock.now

    isolated deinit {
        dismissalTask?.cancel()
        panel?.orderOut(nil)
    }

    func show(frames: [CGRect], sharedEdges: [CGFloat]) {
        guard let primary = NSScreen.screens.first, !frames.isEmpty else { return }
        let appKitFrames = frames.map {
            WindowGeometry.accessibilityRect($0, primaryTop: primary.frame.maxY)
        }
        let bounds = appKitFrames.reduce(CGRect.null) { $0.union($1) }
        let panel: NSPanel
        let isNew = self.panel == nil
        if let existing = self.panel {
            panel = existing
        } else {
            panel = NSPanel(contentRect: bounds,
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.setAccessibilityElement(false)
            panel.contentView = GroupResizePreviewView()
            self.panel = panel
        }
        panel.setFrame(bounds, display: false)
        if let view = panel.contentView as? GroupResizePreviewView {
            view.regions = appKitFrames.map { $0.offsetBy(dx: -bounds.minX, dy: -bounds.minY) }
            view.sharedEdges = sharedEdges.map { $0 - bounds.minX }
            view.needsDisplay = true
            view.displayIfNeeded()
        }
        if isNew {
            panel.alphaValue = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.04
                panel.animator().alphaValue = 1
            }
        }
        lastUpdate = .now
        guard dismissalTask == nil else { return }
        dismissalTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                guard let self else { return }
                // AX has no resize-ended event. Mouse state covers pauses during a drag;
                // an idle timeout also handles keyboard and programmatic resizes.
                if NSEvent.pressedMouseButtons & 1 == 0,
                   self.lastUpdate.duration(to: .now) >= .milliseconds(120) {
                    self.hide()
                    return
                }
            }
        }
    }

    func hide() {
        dismissalTask?.cancel()
        dismissalTask = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

@MainActor
private final class GroupResizePreviewView: NSView {
    var regions: [CGRect] = []
    var sharedEdges: [CGFloat] = []

    override func draw(_ dirtyRect: NSRect) {
        let color = NSColor.systemBlue
        let increasedContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        for region in regions {
            let path = NSBezierPath(roundedRect: region.insetBy(dx: 2, dy: 2), xRadius: 8, yRadius: 8)
            if !reduceTransparency {
                color.withAlphaComponent(0.1).setFill()
                path.fill()
            }
            color.withAlphaComponent(increasedContrast ? 1 : 0.75).setStroke()
            path.lineWidth = increasedContrast ? 3 : 2
            path.stroke()
        }
        color.setFill()
        for edge in sharedEdges {
            let divider = CGRect(x: edge - 2, y: 8, width: 4, height: max(0, bounds.height - 16))
            NSBezierPath(roundedRect: divider, xRadius: 2, yRadius: 2).fill()
        }
    }
}
