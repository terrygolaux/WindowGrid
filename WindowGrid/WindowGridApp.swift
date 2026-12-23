import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = MenuModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.startGlobalShortcut()
    }
}

@main
struct WindowGrid: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            Button("Afficher la grille") { appDelegate.model.showGrid() }
            SettingsLink {
                Text("Préférences…")
            }
            Divider()
            Button("Quitter") { NSApplication.shared.terminate(nil) }
        } label: {
            Image(nsImage: MenuBarIcon.image)
                .accessibilityLabel("Gestionnaire de fenêtres")
        }
        .menuBarExtraStyle(.menu)

        Settings {
            ContentView(model: appDelegate.model)
        }
    }
}
