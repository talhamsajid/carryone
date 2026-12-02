import SwiftUI

struct NotificationsView: View {
    @EnvironmentObject var store: SyncStore
    @State private var activeOnly: Bool = true
    @State private var showAppFilters: Bool = false

    private var visibleNotifications: [SyncedNotification] {
        store.sortedNotifications.filter { activeOnly ? !$0.dismissed : true }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Filter", selection: $activeOnly) {
                    Text("Active (\(store.activeNotificationsCount))").tag(true)
                    Text("All History").tag(false)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(AppTheme.canvas)

                if !store.isInitialHydrationComplete {
                    ScrollView {
                        VStack(spacing: 10) {
                            ForEach(0..<4, id: \.self) { _ in SkeletonCard() }
                        }
                        .padding(16)
                    }
                    .background(AppTheme.canvas)
                } else if visibleNotifications.isEmpty {
                    ContentUnavailableView(
                        activeOnly ? "No Active Alerts" : "No Mirrored Alerts",
                        systemImage: "bell.slash",
                        description: Text("Select Android apps in Apps or on your Android device to mirror notifications here.")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppTheme.canvas)
                } else {
                    List {
                        ForEach(visibleNotifications) { notif in
                            NotificationCardRow(notif: notif) { markRead in
                                Task {
                                    await store.dismissNotification(notif, invokeMarkRead: markRead)
                                }
                            }
                            .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(AppTheme.canvas)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                if !notif.dismissed {
                                    Button("Dismiss") {
                                        Task {
                                            await store.dismissNotification(notif, invokeMarkRead: false)
                                        }
                                    }
                                    .tint(AppTheme.accent)
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .background(AppTheme.canvas)
                }
            }
            .background(AppTheme.canvas)
            .navigationTitle("Notifications")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Apps") {
                        showAppFilters = true
                    }
                    .foregroundColor(AppTheme.accentText)
                    .frame(minHeight: 44)
                }
            }
            .sheet(isPresented: $showAppFilters) {
                AppFilterSheet()
            }
        }
    }
}

private struct NotificationCardRow: View {
    let notif: SyncedNotification
    let onDismiss: (_ markRead: Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                AvatarMonogram(title: notif.appName, isAccent: !notif.dismissed)
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(notif.appName)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(AppTheme.accentText)
                        Spacer()
                        Text(Formatters.shortTimestamp(ms: notif.postTimeMs))
                            .font(.caption.monospacedDigit())
                            .foregroundColor(AppTheme.muted)
                    }
                    if !notif.title.isEmpty {
                        Text(notif.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(AppTheme.ink)
                    }
                }
            }

            if !notif.text.isEmpty {
                Text(notif.text)
                    .font(.footnote)
                    .foregroundColor(AppTheme.muted)
                    .lineLimit(4)
            }

            if notif.dismissed {
                Text("Dismissed\(notif.dismissedBy.isEmpty ? "" : " on \(notif.dismissedBy)")")
                    .font(.caption)
                    .foregroundColor(AppTheme.muted)
            } else {
                HStack(spacing: 10) {
                    if notif.hasMarkReadAction {
                        Button {
                            onDismiss(true)
                        } label: {
                            Text("Mark Read & Dismiss")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 38)
                                .background(AppTheme.accent)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        onDismiss(false)
                    } label: {
                        Text("Dismiss on Android")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(AppTheme.ink)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 38)
                            .background(AppTheme.surfaceElevated)
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(AppTheme.border, lineWidth: 1)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 2)
            }
        }
        .flatCard(padding: 12)
    }
}

private struct AppFilterSheet: View {
    @EnvironmentObject var store: SyncStore
    @Environment(\.dismiss) private var dismiss

    @State private var newPackage: String = ""
    @State private var newAppName: String = ""

    var body: some View {
        NavigationStack {
            List {
                Section("Whitelisted on Android") {
                    if store.sortedAllowedApps.isEmpty {
                        Text("No apps enabled yet. Select apps directly on the Android companion or add a package below.")
                            .font(.footnote)
                            .foregroundColor(AppTheme.muted)
                            .listRowBackground(AppTheme.surface)
                    } else {
                        ForEach(store.sortedAllowedApps) { entry in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.appName)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundColor(AppTheme.ink)
                                    Text(entry.packageName)
                                        .font(.caption)
                                        .foregroundColor(AppTheme.muted)
                                }
                                Spacer()
                                Toggle("", isOn: Binding(
                                    get: { entry.enabled },
                                    set: { nextVal in
                                        Task {
                                            await store.setAllowedApp(
                                                packageName: entry.packageName,
                                                appName: entry.appName,
                                                enabled: nextVal
                                            )
                                        }
                                    }
                                ))
                                .labelsHidden()
                                .tint(AppTheme.accentText)
                            }
                            .listRowBackground(AppTheme.surface)
                        }
                    }
                }

                Section("Add Package Remotely") {
                    TextField("Package name (e.g. com.whatsapp)", text: $newPackage)
                        .foregroundColor(AppTheme.ink)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .listRowBackground(AppTheme.surface)
                    TextField("Display label (optional)", text: $newAppName)
                        .foregroundColor(AppTheme.ink)
                        .listRowBackground(AppTheme.surface)
                    Button("Enable App Mirroring") {
                        let pkg = newPackage.trimmingCharacters(in: .whitespacesAndNewlines)
                        let label = newAppName.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !pkg.isEmpty else { return }
                        newPackage = ""
                        newAppName = ""
                        Task {
                            await store.setAllowedApp(
                                packageName: pkg,
                                appName: label.isEmpty ? pkg : label,
                                enabled: true
                            )
                        }
                    }
                    .foregroundColor(AppTheme.accentText)
                    .disabled(newPackage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .listRowBackground(AppTheme.surface)
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppTheme.canvas)
            .navigationTitle("Allowed Android Apps")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
