import AppKit
import Carbon
import SwiftUI

struct GridShortcut: Codable, Equatable {
    let keyCode: UInt32
    let modifiers: UInt32
    let keyLabel: String

    static let standard = GridShortcut(
        keyCode: UInt32(kVK_ANSI_G),
        modifiers: UInt32(controlKey | optionKey),
        keyLabel: "G"
    )

    var label: String {
        var prefix = ""
        if modifiers & UInt32(controlKey) != 0 { prefix += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { prefix += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { prefix += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { prefix += "⌘" }
        return prefix + keyLabel
    }

    static func load() -> GridShortcut {
        guard let data = UserDefaults.standard.data(forKey: "gridShortcut"),
              let shortcut = try? JSONDecoder().decode(GridShortcut.self, from: data),
              shortcut.keyCode <= 127,
              shortcut.modifiers & UInt32(controlKey | optionKey | cmdKey) != 0,
              shortcut.modifiers & ~UInt32(controlKey | optionKey | cmdKey | shiftKey) == 0,
              !shortcut.keyLabel.isEmpty else { return .standard }
        return shortcut
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: "gridShortcut")
        }
    }

    init(keyCode: UInt32, modifiers: UInt32, keyLabel: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyLabel = keyLabel
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard !flags.intersection([.command, .control, .option]).isEmpty,
              let characters = event.charactersIgnoringModifiers, !characters.isEmpty else { return nil }
        var modifiers: UInt32 = 0
        if flags.contains(.control) { modifiers |= UInt32(controlKey) }
        if flags.contains(.option) { modifiers |= UInt32(optionKey) }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
        let label: String
        switch Int(event.keyCode) {
        case kVK_Space: label = "Espace"
        case kVK_Return: label = "↩"
        case kVK_Tab: label = "⇥"
        case kVK_Delete: label = "⌫"
        case kVK_ForwardDelete: label = "⌦"
        case kVK_LeftArrow: label = "←"
        case kVK_RightArrow: label = "→"
        case kVK_UpArrow: label = "↑"
        case kVK_DownArrow: label = "↓"
        case kVK_F1: label = "F1"
        case kVK_F2: label = "F2"
        case kVK_F3: label = "F3"
        case kVK_F4: label = "F4"
        case kVK_F5: label = "F5"
        case kVK_F6: label = "F6"
        case kVK_F7: label = "F7"
        case kVK_F8: label = "F8"
        case kVK_F9: label = "F9"
        case kVK_F10: label = "F10"
        case kVK_F11: label = "F11"
        case kVK_F12: label = "F12"
        default:
            guard !characters.unicodeScalars.contains(where: { $0.value < 32 || (0xF700...0xF8FF).contains($0.value) }) else { return nil }
            label = characters.uppercased()
        }
        self.init(keyCode: UInt32(event.keyCode), modifiers: modifiers, keyLabel: label)
    }
}

struct ShortcutPreferencesView: View {
    let model: MenuModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var keyMonitor: Any?
    @State private var hint: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Raccourci de la grille").font(.headline)
            HStack {
                Button(model.isRecordingShortcut ? "Tapez une combinaison…" : model.shortcut.label) {
                    startRecording()
                }
                .accessibilityLabel("Modifier le raccourci de la grille")
                .accessibilityValue(model.shortcut.label)
                if model.isRecordingShortcut {
                    Button("Annuler") { stopRecording() }
                } else {
                    Button("Par défaut") { model.updateShortcut(.standard) }
                        .disabled(model.shortcut == .standard)
                }
            }
            Text(hint ?? "Utilisez ⌘, ⌃ ou ⌥ avec une touche. Échap pour annuler.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(model.shortcutStatus)
                .font(.caption)
                .foregroundStyle(model.shortcutRegistrationFailed ? .red : .secondary)
            Text("Certaines combinaisons réservées par macOS ou d’autres apps ne peuvent pas être détectées.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onDisappear { stopRecording() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { stopRecording() }
        }
    }

    private func startRecording() {
        guard keyMonitor == nil else { return }
        hint = nil
        model.isRecordingShortcut = true
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                if event.keyCode == UInt16(kVK_Escape) {
                    stopRecording()
                } else if let shortcut = GridShortcut(event: event) {
                    stopRecording()
                    model.updateShortcut(shortcut)
                } else {
                    hint = "Choisissez une touche accompagnée de ⌘, ⌃ ou ⌥."
                }
            }
            return nil
        }
    }

    private func stopRecording() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        model.isRecordingShortcut = false
    }
}
