import SwiftUI

struct ContentView: View {
    @EnvironmentObject var store: SyncStore

    var body: some View {
        Group {
            if store.isProvisioned {
                TabView(selection: $store.selectedTab) {
                    MessagesView()
                        .tabItem {
                            Label("Messages", systemImage: "message")
                        }
                        .tag(AppTab.messages)

                    NotificationsView()
                        .tabItem {
                            Label("Alerts", systemImage: "bell")
                        }
                        .badge(store.activeNotificationsCount)
                        .tag(AppTab.notifications)

                    CallsView()
                        .tabItem {
                            Label("Calls", systemImage: "phone")
                        }
                        .tag(AppTab.calls)

                    StatusView()
                        .tabItem {
                            Label("Status", systemImage: "slider.horizontal.3")
                        }
                        .tag(AppTab.status)
                }
                .tint(AppTheme.accentText)
            } else {
                PairingView()
            }
        }
    }
}

private struct PairingView: View {
    @EnvironmentObject var store: SyncStore
    @State private var jsonInput: String = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Connect to CarryOne Cloud Sync")
                        .font(.title3.weight(.semibold))
                        .foregroundColor(AppTheme.ink)

                    Text("Run ./scripts/deploy-ios.sh from your Mac with this iPhone paired (USB or Wi-Fi) to provision credentials automatically, or paste Firebase pairing JSON below.")
                        .font(.subheadline)
                        .foregroundColor(AppTheme.muted)

                    TextEditor(text: $jsonInput)
                        .font(.caption.monospaced())
                        .foregroundColor(AppTheme.ink)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 150)
                        .padding(8)
                        .background(AppTheme.surface)
                        .overlay(
                            RoundedRectangle(cornerRadius: AppTheme.radius)
                                .stroke(AppTheme.border, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: AppTheme.radius))

                    if !store.bannerError.isEmpty {
                        Text(store.bannerError)
                            .font(.footnote)
                            .foregroundColor(AppTheme.alert)
                    }

                    Button {
                        store.saveManualConfig(jsonInput)
                    } label: {
                        Text("Save to iOS Keychain")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .background(AppTheme.accent)
                            .clipShape(RoundedRectangle(cornerRadius: AppTheme.radius))
                    }
                    .disabled(jsonInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(16)
            }
            .background(AppTheme.canvas)
            .navigationTitle("CarryOne")
        }
    }
}
