import SwiftUI

@main
struct CarryOneApp: App {
    @StateObject private var keepalive: BackgroundKeepalive
    @StateObject private var callKit: CallKitManager
    @StateObject private var store: SyncStore
    private let notificationBridge: NotificationBridge

    init() {
        let ka = BackgroundKeepalive()
        let ck = CallKitManager()
        let nb = NotificationBridge()
        let st = SyncStore(keepalive: ka, notificationBridge: nb, callKit: ck)
        _keepalive = StateObject(wrappedValue: ka)
        _callKit = StateObject(wrappedValue: ck)
        _store = StateObject(wrappedValue: st)
        self.notificationBridge = nb
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .environmentObject(keepalive)
                .environmentObject(callKit)
                .onAppear {
                    store.startupPermissionsAndKeepalive()
                }
        }
    }
}
