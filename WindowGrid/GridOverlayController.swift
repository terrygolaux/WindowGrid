import AppKit
import Carbon
import OSLog
import SwiftUI

private final class GridPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private struct GridPreferencesButton: View {
    @Environment(\.openSettings) private var openSettings
    let onOpen: () -> Void

    var body: some View {
        Button {
            onOpen()
            openSettings()
            NSApplication.shared.activate(ignoringOtherApps: true)
        } label: {
            Label("Préférences…", systemImage: "gearshape")
                .labelStyle(.iconOnly)
        }
        .buttonStyle(.link)
        .help("Préférences…")
    }
}

/// Owns the public Carbon hot-key registration and a nonactivating AppKit panel.
@MainActor
final class GridOverlayController {
    private static let logger = Logger(subsystem: "dev.terry.WindowGrid", category: "GlobalShortcut")
    @AppStorage("gridWindowWidth") private var windowWidth = 900
    @AppStorage("gridWindowHeight") private var windowHeight = 560
    private weak var model: MenuModel?
    private var hotKey: EventHotKeyRef?
    private var nextHotKeyID: UInt32 = 1
    private var registeredShortcut: GridShortcut?
    private var eventHandler: EventHandlerRef?
    private var panel: NSPanel?
    private var keyMonitor: Any?
    private var outsideMonitor: Any?

    init(model: MenuModel) {
        self.model = model
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, context in
                guard let context else { return OSStatus(eventNotHandledErr) }
                // The application event target delivers this handler on the main event loop.
                MainActor.assumeIsolated {
                    Unmanaged<GridOverlayController>.fromOpaque(context).takeUnretainedValue().toggle()
                }
                return noErr
            },
            1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &eventHandler
        )
        guard status == noErr else {
            model.reportShortcutRegistration(status: status)
            return
        }
        model.reportShortcutRegistration(status: registerShortcut(model.shortcut))
    }

    func registerShortcut(_ shortcut: GridShortcut) -> OSStatus {
        if registeredShortcut == shortcut { return noErr }
        guard eventHandler != nil else { return OSStatus(eventNotHandledErr) }
        let identifier = EventHotKeyID(signature: 0x57475244, id: nextHotKeyID)
        nextHotKeyID &+= 1
        var candidate: EventHotKeyRef?
        let status = RegisterEventHotKey(
            shortcut.keyCode, shortcut.modifiers, identifier,
            GetApplicationEventTarget(), 0, &candidate
        )
        // Keep the previous registration until the replacement succeeds.
        if status == noErr {
            if let hotKey { UnregisterEventHotKey(hotKey) }
            hotKey = candidate
            registeredShortcut = shortcut
        }
        Self.logger.notice("Hot-key registration status: \(status)")
        return status
    }

    isolated deinit {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        panel?.orderOut(nil)
    }

    func toggle() {
        guard model?.isRecordingShortcut != true else { return }
        Self.logger.notice("Hot-key event received")
        model?.reportShortcutReceived()
        if panel != nil {
            dismiss()
            return
        }
        guard let model, !model.isPlacing else { return }
        let canSelect = model.beginGridSelection()
        let failureMessage = model.message
        if !canSelect {
            Self.logger.error("Grid unavailable: \(failureMessage, privacy: .public)")
        }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.screens.first else {
            model.endGridSelection()
            return
        }
        let visible = screen.visibleFrame
        let size = NSSize(
            width: min(CGFloat(min(2000, max(400, windowWidth))), visible.width),
            height: min(CGFloat(min(1400, max(300, windowHeight))), visible.height)
        )
        // Open beside the pointer, flipping near an edge and keeping the whole panel visible.
        let preferredX = mouse.x + 12 + size.width <= visible.maxX ? mouse.x + 12 : mouse.x - size.width - 12
        let preferredY = mouse.y - size.height - 12 >= visible.minY ? mouse.y - size.height - 12 : mouse.y + 12
        let origin = NSPoint(
            x: min(max(preferredX, visible.minX), visible.maxX - size.width),
            y: min(max(preferredY, visible.minY), visible.maxY - size.height)
        )
        let panel = GridPanel(
            contentRect: NSRect(origin: origin, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.contentView = NSHostingView(rootView:
            VStack(alignment: .leading, spacing: 8) {
                if canSelect {
                    GridPlacementView(model: model, onSelection: { [weak self] selection, columns, rows, screenID in
                        self?.apply(selection, columns: columns, rows: rows, screenID: screenID)
                    }, onCancel: { [weak self] in self?.dismiss() })
                } else {
                    Text("Placement indisponible").font(.headline)
                    Text(failureMessage)
                        .fixedSize(horizontal: false, vertical: true)
                    if !model.hasPermission {
                        Button("Ouvrir les réglages Accessibilité…") { [weak self] in
                            self?.dismiss()
                            model.requestPermission()
                        }
                    }
                    Text("Après correction, activez une fenêtre puis appuyez sur \(model.shortcut.label).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Fermer") { [weak self] in self?.dismiss() }
                }
                HStack {
                    Spacer()
                    GridPreferencesButton { [weak self] in self?.dismiss() }
                }
            }
            .padding()
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            .overlay {
                RoundedRectangle(cornerRadius: 20)
                    .strokeBorder(Color.primary.opacity(0.12))
            }
        )
        self.panel = panel
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            if event.type != .keyDown {
                MainActor.assumeIsolated {
                    if event.window !== self?.panel || event.type == .rightMouseDown {
                        self?.dismiss()
                    }
                }
                return event
            }
            if event.keyCode == UInt16(kVK_Escape) {
                MainActor.assumeIsolated { self?.dismiss() }
                return nil
            }
            return event
        }
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.dismiss() }
        }
        panel.makeKeyAndOrderFront(nil)
    }

    private func apply(_ selection: GridSelection, columns: Int, rows: Int, screenID: CGDirectDisplayID?) {
        guard panel != nil, let model, !model.isPlacing else { return }
        // Close immediately, keeping the captured target until placement finishes.
        dismiss(endSelection: false)
        Task { @MainActor in
            defer { model.endGridSelection(); model.refresh() }
            await model.place(selection, columns: columns, rows: rows, screenID: screenID, captureTarget: false)
        }
    }

    private func dismiss(endSelection: Bool = true) {
        panel?.orderOut(nil)
        panel = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        keyMonitor = nil
        outsideMonitor = nil
        if endSelection { model?.endGridSelection() }
    }
}
