import AppKit
import ApplicationServices

enum WindowEngineError: LocalizedError {
    case permission, noWindow, noScreen, unsupported(String), ax(String, AXError), invalidValue(String)
    case constrained

    var errorDescription: String? {
        switch self {
        case .permission: return "Autorisez WindowGrid dans Réglages Système > Confidentialité et sécurité > Accessibilité."
        case .noWindow: return "Aucune fenêtre externe active disponible."
        case .noScreen: return "La fenêtre ne se trouve sur aucun écran connecté."
        case .unsupported(let attribute): return "La fenêtre ne permet pas de modifier \(attribute)."
        case .ax(let operation, let code): return "\(operation) : erreur Accessibility \(code.rawValue)."
        case .invalidValue(let attribute): return "Valeur Accessibility invalide : \(attribute)."
        case .constrained: return "L’application impose une taille ou une position différente. Le placement peut être partiel."
        }
    }
}

struct TrackedWindow {
    let element: AXUIElement
    let pid: pid_t
    let name: String
}

/// All AppKit and AX access stays on the main actor. No SwiftUI dependency.
@MainActor
final class WindowEngine {
    private var lastWindow: AXUIElement?
    private var lastPID: pid_t?
    private(set) var targetName = "Aucune fenêtre"
    var isTrusted: Bool { AXIsProcessTrusted() }

    func requestPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)

        // Open the permission pane explicitly, even if macOS has already shown its prompt.
        if let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            if !NSWorkspace.shared.open(settingsURL) {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
            }
        }
    }

    func captureFrontmost() throws {
        guard isTrusted else {
            lastWindow = nil
            lastPID = nil
            throw WindowEngineError.permission
        }
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        // Clear first: never silently act on an older app when the new app has no window.
        lastWindow = nil
        lastPID = nil
        targetName = "Aucune fenêtre"
        let application = AXUIElementCreateApplication(app.processIdentifier)
        try check(AXUIElementSetMessagingTimeout(application, 0.3), "Configuration du délai AX")
        let value = try attribute(application, kAXFocusedWindowAttribute)
        guard CFGetTypeID(value) == AXUIElementGetTypeID() else {
            throw WindowEngineError.invalidValue(kAXFocusedWindowAttribute)
        }
        let window = unsafeDowncast(value, to: AXUIElement.self)
        try check(AXUIElementSetMessagingTimeout(window, 0.3), "Configuration du délai AX")
        lastWindow = window
        lastPID = app.processIdentifier
        targetName = app.localizedName ?? "Application externe"
    }

    func capturedWindow(captureTarget: Bool = true) throws -> TrackedWindow {
        if captureTarget { try captureFrontmost() }
        guard let element = lastWindow, let pid = lastPID else { throw WindowEngineError.noWindow }
        return TrackedWindow(element: element, pid: pid, name: targetName)
    }

    func validate(_ window: AXUIElement) throws {
        guard isTrusted else { throw WindowEngineError.permission }
        if (try attribute(window, kAXMinimizedAttribute) as? Bool) == true {
            throw WindowEngineError.noWindow
        }
        // Full-screen windows must never be resized as part of a pair.
        var fullscreen: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &fullscreen)
        if result == .success, (fullscreen as? Bool) == true {
            throw WindowEngineError.unsupported("le plein écran")
        }
        for key in [kAXPositionAttribute, kAXSizeAttribute] {
            var settable = DarwinBoolean(false)
            try check(AXUIElementIsAttributeSettable(window, key as CFString, &settable), key)
            guard settable.boolValue else { throw WindowEngineError.unsupported(key) }
        }
    }

    func place(_ side: WindowHalf, beforeWriting: (TrackedWindow) -> Void) async throws -> TrackedWindow {
        try await place(beforeWriting: beforeWriting) { WindowGeometry.half(side, of: $0) }
    }

    func place(_ selection: GridSelection, columns: Int, rows: Int, screenID: CGDirectDisplayID? = nil,
               captureTarget: Bool = true, beforeWriting: (TrackedWindow) -> Void) async throws -> TrackedWindow {
        try await place(captureTarget: captureTarget, screenID: screenID, beforeWriting: beforeWriting) { usable in
            guard let target = WindowGeometry.gridRect(selection, columns: columns, rows: rows, in: usable) else {
                throw WindowEngineError.invalidValue("sélection de grille")
            }
            return target
        }
    }

    private func place(captureTarget: Bool = true, screenID: CGDirectDisplayID? = nil,
                       beforeWriting: (TrackedWindow) -> Void,
                       targetFrame: (CGRect) throws -> CGRect) async throws -> TrackedWindow {
        guard isTrusted else { throw WindowEngineError.permission }
        let placedWindow = try capturedWindow(captureTarget: captureTarget)
        let window = placedWindow.element
        guard let app = NSRunningApplication(processIdentifier: placedWindow.pid), !app.isTerminated else {
            throw WindowEngineError.noWindow
        }
        let minimized = try attribute(window, kAXMinimizedAttribute)
        if (minimized as? Bool) == true { throw WindowEngineError.noWindow }
        let current = try frame(window)
        let screens = NSScreen.screens
        guard let primary = screens.first else { throw WindowEngineError.noScreen }
        let frames = screens.map { WindowGeometry.accessibilityRect($0.frame, primaryTop: primary.frame.maxY) }
        let destinationIndex: Int?
        if let screenID {
            // Resolve the display again at placement time in case a monitor was disconnected.
            destinationIndex = screens.firstIndex {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == screenID
            }
        } else {
            destinationIndex = WindowGeometry.screenIndex(for: current, screens: frames)
        }
        guard let index = destinationIndex else { throw WindowEngineError.noScreen }
        let usable = WindowGeometry.accessibilityRect(screens[index].visibleFrame, primaryTop: primary.frame.maxY)
        let target = try targetFrame(usable)
        try setFrame(target, of: window) { beforeWriting(placedWindow) }
        try await Task.sleep(for: .milliseconds(150))
        let actual = try frame(window)
        guard abs(actual.minX - target.minX) <= 2, abs(actual.minY - target.minY) <= 2,
              abs(actual.width - target.width) <= 2, abs(actual.height - target.height) <= 2 else {
            throw WindowEngineError.constrained
        }
        return placedWindow
    }

    func setFrame(_ target: CGRect, of window: AXUIElement, from current: CGRect? = nil,
                  beforeWriting: () -> Void = {}) throws {
        try validate(window)
        var position = target.origin
        var size = target.size
        guard let point = AXValueCreate(.cgPoint, &position),
              let dimensions = AXValueCreate(.cgSize, &size) else {
            throw WindowEngineError.invalidValue("géométrie")
        }
        beforeWriting()
        func writeSize(_ operation: String = "Redimensionnement") throws {
            try check(AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, dimensions), operation)
        }
        func writePosition() throws {
            try check(AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, point), "Déplacement")
        }

        if let current {
            // Shrink before moving, or move before growing, so the intermediate
            // frame stays within the old and new horizontal bounds.
            let sizeChanges = current.size != target.size
            let shrinks = target.width < current.width
            if sizeChanges, shrinks { try writeSize() }
            if current.origin != target.origin { try writePosition() }
            if sizeChanges, !shrinks { try writeSize() }
        } else {
            // General placement can cross displays and needs a size write after the move.
            try writeSize()
            try writePosition()
            try writeSize("Redimensionnement final")
        }
    }

    private func attribute(_ element: AXUIElement, _ key: String) throws -> CFTypeRef {
        var value: CFTypeRef?
        try check(AXUIElementCopyAttributeValue(element, key as CFString, &value), "Lecture \(key)")
        guard let value else { throw WindowEngineError.invalidValue(key) }
        return value
    }

    func frame(_ window: AXUIElement) throws -> CGRect {
        let position = try attribute(window, kAXPositionAttribute)
        let size = try attribute(window, kAXSizeAttribute)
        guard CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else {
            throw WindowEngineError.invalidValue("géométrie")
        }
        let pointValue = unsafeDowncast(position, to: AXValue.self)
        let sizeValue = unsafeDowncast(size, to: AXValue.self)
        var point = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(pointValue, .cgPoint, &point), AXValueGetValue(sizeValue, .cgSize, &dimensions) else {
            throw WindowEngineError.invalidValue("géométrie")
        }
        return CGRect(origin: point, size: dimensions)
    }

    private func check(_ code: AXError, _ operation: String) throws {
        guard code == .success else { throw WindowEngineError.ax(operation, code) }
    }
}
