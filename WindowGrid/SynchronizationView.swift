import SwiftUI

struct SynchronizationView: View {
    let model: MenuModel

    var body: some View {
        @Bindable var synchronizer = model.synchronizer

        VStack(alignment: .leading, spacing: 8) {
            Toggle("Associer automatiquement les fenêtres voisines", isOn: $synchronizer.isAutomaticEnabled)
            Text(synchronizer.status)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            Text("Placez deux fenêtres ou plus côte à côte, avec le haut et le bas alignés.")
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(synchronizer.groups) { group in
                HStack {
                    Text(group.title)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Dissocier") { synchronizer.forgetGroup(group.id) }
                        .accessibilityLabel("Dissocier le groupe " + group.title)
                }
            }
            if synchronizer.isActive {
                Button("Dissocier tous les groupes") { synchronizer.forgetPair() }
            }
        }
    }
}
