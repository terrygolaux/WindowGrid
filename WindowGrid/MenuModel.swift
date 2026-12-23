import AppKit
import Observation

struct GridScreen: Identifiable, Equatable {
    let id: CGDirectDisplayID
    let name: String
    let frame: CGRect
}

@MainActor
@Observable
final class MenuModel {
    private let engine = WindowEngine()
    private(set) var screens: [GridScreen] = []
    let synchronizer = WindowSynchronizer()
    private(set) var hasPermission = false
    private(set) var targetName = "Aucune fenêtre"
    private(set) var message = "Activez une fenêtre externe, puis ouvrez ce menu."
    private(set) var isPlacing = false
    private(set) var placementFailed = false
    private(set) var isChoosingGrid = false
    private(set) var shortcutStatus = "Raccourci non initialisé"
    private(set) var shortcut = GridShortcut.load()
    private(set) var shortcutRegistrationFailed = false
    var isRecordingShortcut = false
    private var gridOverlay: GridOverlayController?
    private var monitoringTask: Task<Void, Never>?

    init() {
        // Modest polling for the PoC also catches focus changes inside the same app.
        // Weak capture prevents the monitoring task from retaining its owner.
        monitoringTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.refresh()
                do { try await Task.sleep(for: .milliseconds(500)) }
                catch { break }
            }
        }
    }

    isolated deinit { monitoringTask?.cancel() }

    func refresh() {
        synchronizer.checkEnvironment()
        screens = NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return GridScreen(id: number.uint32Value, name: screen.localizedName, frame: screen.frame)
        }
        guard !isChoosingGrid else { return }
        hasPermission = engine.isTrusted
        if !hasPermission, synchronizer.isActive {
            synchronizer.stop(reason: "Permission Accessibilité révoquée. Synchronisation arrêtée.")
        }
        do {
            try engine.captureFrontmost()
            targetName = engine.targetName
        } catch {
            targetName = "Aucune fenêtre"
            // Missing focus is normal for apps without a window; show details on demand.
        }
    }

    func requestPermission() {
        engine.requestPermission()
        refresh()
    }

    func place(_ half: WindowHalf) async {
        await performPlacement {
            try await self.engine.place(half, beforeWriting: self.synchronizer.preparePlacement)
        }
    }

    func place(_ selection: GridSelection, columns: Int, rows: Int, screenID: CGDirectDisplayID? = nil, captureTarget: Bool = true) async {
        await performPlacement {
            try await self.engine.place(selection, columns: columns, rows: rows, screenID: screenID,
                                        captureTarget: captureTarget, beforeWriting: self.synchronizer.preparePlacement)
        }
    }

    func beginGridSelection() -> Bool {
        guard !isPlacing, !isChoosingGrid else { return false }
        hasPermission = engine.isTrusted
        do {
            try engine.captureFrontmost()
            guard engine.targetName != "Aucune fenêtre" else { throw WindowEngineError.noWindow }
            targetName = engine.targetName
            hasPermission = engine.isTrusted
            isChoosingGrid = true
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    func endGridSelection() {
        isChoosingGrid = false
    }

    func showGrid() {
        gridOverlay?.toggle()
    }

    func startGlobalShortcut() {
        guard gridOverlay == nil else { return }
        gridOverlay = GridOverlayController(model: self)
    }

    func updateShortcut(_ candidate: GridShortcut) {
        guard let gridOverlay else { return }
        if candidate == shortcut, !shortcutRegistrationFailed { return }
        let status = gridOverlay.registerShortcut(candidate)
        if status == 0 {
            shortcut = candidate
            candidate.save()
        }
        reportShortcutRegistration(status: status, candidate: candidate)
    }

    func reportShortcutRegistration(status: Int32, candidate: GridShortcut? = nil) {
        shortcutRegistrationFailed = status != 0
        let label = (candidate ?? shortcut).label
        if status == 0 {
            shortcutStatus = "\(label) : raccourci enregistré"
        } else if status == -9878 {
            shortcutStatus = "\(label) : combinaison déjà utilisée. Choisissez un autre raccourci."
        } else {
            shortcutStatus = "\(label) : raccourci indisponible (erreur \(status))."
        }
    }

    func reportShortcutReceived() {
        if !shortcutRegistrationFailed {
            shortcutStatus = "\(shortcut.label) : activation reçue"
        }
    }

    private func performPlacement(_ action: () async throws -> TrackedWindow) async {
        guard !isPlacing else { return }
        isPlacing = true
        placementFailed = false
        defer { isPlacing = false }
        do {
            let placedWindow = try await action()
            synchronizer.registerPlacement(placedWindow)
            message = "Fenêtre placée."
        } catch {
            placementFailed = true
            message = error.localizedDescription
        }
        refresh()
    }
}
