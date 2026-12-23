import AppKit
import ServiceManagement
import SwiftUI

struct ContentView: View {
    let model: MenuModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Gestionnaire de fenêtres").font(.headline)
            ShortcutPreferencesView(model: model)
            Text(model.hasPermission ? "Accessibilité autorisée" : "Accessibilité requise")
                .foregroundStyle(model.hasPermission ? .primary : .secondary)
            if !model.hasPermission {
                Button("Autoriser l’accès…") { model.requestPermission() }
                Text("Activez WindowGrid dans Réglages Système > Confidentialité et sécurité > Accessibilité, puis revenez ici.")
                    .font(.caption)
            }
            Divider()
            Text("Cible : \(model.targetName)")
            HStack {
                Button("Moitié gauche", systemImage: "rectangle.lefthalf.inset.filled") {
                    Task { await model.place(.left) }
                }
                Button("Moitié droite", systemImage: "rectangle.righthalf.inset.filled") {
                    Task { await model.place(.right) }
                }
            }
            .disabled(!model.hasPermission || model.isPlacing)
            Divider()
            LoginPreferencesView()
            Divider()
            GridPreferencesView()
            Divider()
            SynchronizationView(model: model)
            Text(model.message)
                .font(.caption)
                .textSelection(.enabled)
                .accessibilityLabel("Résultat : \(model.message)")
            Divider()
            Text("Dessinez sur la grille pour placer une fenêtre. Échap pour annuler.")
                .font(.caption)
            Text("Flèches : naviguer · Maj : étendre · ⌥←/→ : écran · Entrée : placer")
                .font(.caption)
        }
        .padding()
        .frame(width: 450)
        .onAppear { model.refresh() }
    }
}

private struct LoginPreferencesView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var status = SMAppService.mainApp.status
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Lancer WindowGrid à l’ouverture de session", isOn: Binding(
                get: { status == .enabled || status == .requiresApproval },
                set: { setLaunchAtLogin($0) }
            ))
            if status == .requiresApproval {
                Text("Autorisez WindowGrid dans les éléments d’ouverture de Réglages Système.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Ouvrir les réglages d’ouverture de session…") {
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        }
        .onAppear { status = SMAppService.mainApp.status }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                status = SMAppService.mainApp.status
            }
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        errorMessage = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            errorMessage = "Impossible de modifier le lancement à l’ouverture de session : \(error.localizedDescription)"
        }
        status = SMAppService.mainApp.status
    }
}

struct GridPreferencesView: View {
    @AppStorage("gridColumns") private var columns = 4
    @AppStorage("gridRows") private var rows = 3
    @AppStorage("gridWindowWidth") private var windowWidth = 900
    @AppStorage("gridWindowHeight") private var windowHeight = 560

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Grille", systemImage: "rectangle.split.3x3")
                .font(.headline)
            Stepper("Colonnes : \(columns)", value: $columns, in: 1...12)
            Stepper("Lignes : \(rows)", value: $rows, in: 1...12)
            Stepper("Largeur de la fenêtre : \(windowWidth) pt", value: $windowWidth, in: 400...2000, step: 50)
            Stepper("Hauteur de la fenêtre : \(windowHeight) pt", value: $windowHeight, in: 300...1400, step: 20)
            Text("Appliqué à la prochaine ouverture de la grille, dans la limite de l’écran.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
