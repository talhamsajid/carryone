import AuthenticationServices
import CallKit
import Combine
import Foundation
import UIKit
import UserNotifications

@MainActor
final class SyncStore: ObservableObject {
    private static let autoCopyOtpKey = "auto_copy_otp_enabled"

    @Published private(set) var isProvisioned: Bool = false
    @Published private(set) var isInitialHydrationComplete: Bool = false
    @Published private(set) var isConnected: Bool = false
    @Published private(set) var connectionDetail: String = "Initializing..."
    @Published private(set) var deviceStatus: DeviceStatus?
    @Published private(set) var messagesById: [String: SyncedMessage] = [:]
    @Published private(set) var callsById: [String: SyncedCall] = [:]
    @Published private(set) var notificationsById: [String: SyncedNotification] = [:]
    @Published private(set) var allowedAppsByKey: [String: AllowedAppEntry] = [:]
    @Published private(set) var commandsById: [String: CommandStatus] = [:]
    @Published var selectedTab: AppTab = .messages
    @Published private(set) var lastEventDate: Date?
    @Published private(set) var provisioningInfo: ProvisioningInfo?
    @Published private(set) var notificationAuthStatus: UNAuthorizationStatus = .notDetermined
    @Published var autoCopyOtpEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoCopyOtpEnabled, forKey: Self.autoCopyOtpKey)
        }
    }
    @Published private(set) var lastAutoCopyDate: Date?
    @Published private(set) var autoFillEnabled: Bool = false
    @Published var bannerError: String = ""

    let notificationBridge: NotificationBridge
    let keepalive: BackgroundKeepalive
    let callKit: CallKitManager

    private var client: FirebaseRTDBClient?
    private var streamTask: Task<Void, Never>?
    private var notifiedIds: Set<String> = []

    init(keepalive: BackgroundKeepalive, notificationBridge: NotificationBridge, callKit: CallKitManager) {
        self.keepalive = keepalive
        self.notificationBridge = notificationBridge
        self.callKit = callKit
        if UserDefaults.standard.object(forKey: Self.autoCopyOtpKey) == nil {
            self.autoCopyOtpEnabled = true
        } else {
            self.autoCopyOtpEnabled = UserDefaults.standard.bool(forKey: Self.autoCopyOtpKey)
        }

        self.notificationBridge.onOpenTab = { [weak self] tab in
            self?.selectedTab = tab
        }
        self.notificationBridge.onDismissAndroidNotification = { [weak self] notifId, sbnKey, markRead in
            await self?.dismissNotificationFromBanner(notifId: notifId, sbnKey: sbnKey, invokeMarkRead: markRead)
        }
        self.notificationBridge.onDismissCallNotification = { [weak self] callId, number in
            await self?.dismissCallNotification(callId: callId, number: number)
        }
        self.callKit.onRejectCall = { [weak self] callId, number in
            await self?.rejectIncomingCall(callId: callId, number: number)
        }
        self.callKit.onWillStartCallKit = { [weak keepalive] in
            keepalive?.pauseForCallKit()
        }
        self.callKit.onDidEndCallKit = { [weak keepalive] in
            keepalive?.resumeAfterCallKit()
        }
        self.keepalive.shouldAutoResume = { [weak callKit] in
            !(callKit?.hasActiveCall ?? false)
        }

        self.provisioningInfo = ProvisioningMonitor.loadEmbeddedProfile()
        if let info = self.provisioningInfo {
            ProvisioningMonitor.scheduleRenewalReminders(expirationDate: info.expirationDate)
        }
        loadAndConnectIfConfigured()
    }

    func startupPermissionsAndKeepalive() {
        keepalive.applyCurrentSetting()
        Task {
            let status = await notificationBridge.requestAuthorization()
            self.notificationAuthStatus = status
            if let info = self.provisioningInfo {
                ProvisioningMonitor.scheduleRenewalReminders(expirationDate: info.expirationDate)
            }
        }
    }

    func refreshNotificationPermission() {
        Task {
            self.notificationAuthStatus = await notificationBridge.currentAuthorizationStatus()
            let state = await ASCredentialIdentityStore.shared.state()
            self.autoFillEnabled = state.isEnabled
        }
    }

    func loadAndConnectIfConfigured() {
        guard let cfg = KeychainStore.loadOrProvision() else {
            isProvisioned = false
            connectionDetail = "Waiting for Firebase pairing"
            return
        }
        connect(with: cfg)
    }

    func saveManualConfig(_ jsonText: String) {
        guard let data = jsonText.data(using: .utf8),
              let cfg = try? JSONDecoder().decode(FirebaseConfig.self, from: data),
              cfg.isValid else {
            bannerError = "Invalid Firebase pairing JSON"
            return
        }
        do {
            try KeychainStore.save(cfg)
            bannerError = ""
            connect(with: cfg)
        } catch {
            bannerError = "Keychain save failed"
        }
    }

    func clearPairing() {
        streamTask?.cancel()
        streamTask = nil
        client = nil
        callKit.endLocalCall(callId: nil, reason: .unanswered)
        for cid in callsById.keys {
            notificationBridge.clearCallBanner(callId: cid)
        }
        KeychainStore.clear()
        isProvisioned = false
        isConnected = false
        isInitialHydrationComplete = false
        connectionDetail = "Unpaired"
        deviceStatus = nil
        messagesById = [:]
        callsById = [:]
        notificationsById = [:]
        allowedAppsByKey = [:]
        commandsById = [:]
    }

    func reconnect() {
        if let cfg = KeychainStore.loadFromKeychain() {
            connect(with: cfg)
        } else {
            loadAndConnectIfConfigured()
        }
    }

    private func connect(with cfg: FirebaseConfig) {
        streamTask?.cancel()
        isProvisioned = true
        isInitialHydrationComplete = false
        let newClient = FirebaseRTDBClient(config: cfg)
        self.client = newClient

        streamTask = Task { [weak self] in
            await newClient.streamEvents(
                onStatus: { [weak self] connected, detail in
                    self?.isConnected = connected
                    self?.connectionDetail = detail
                },
                onEvent: { [weak self] event in
                    self?.applySSEEvent(event)
                }
            )
        }
    }

    var sortedThreads: [SmsThread] {
        var grouped: [String: [SyncedMessage]] = [:]
        for msg in messagesById.values {
            let key = normalizeAddress(msg.address)
            grouped[key, default: []].append(msg)
        }
        var out: [SmsThread] = []
        out.reserveCapacity(grouped.count)
        for (key, rawList) in grouped {
            let deduped = deduplicateMessages(rawList)
            guard let latest = deduped.first else { continue }
            let contact = deduped.first(where: { !$0.contactName.isEmpty })?.contactName ?? ""
            out.append(SmsThread(
                addressKey: key,
                address: latest.address,
                contactName: contact,
                latestMessage: latest,
                messages: deduped
            ))
        }
        return out.sorted { $0.latestMessage.timestampMs > $1.latestMessage.timestampMs }
    }

    var sortedCalls: [SyncedCall] {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let logCalls = callsById.values.filter { $0.callId.hasPrefix("log_") }
        let filtered = callsById.values.filter { call in
            guard call.callId.hasPrefix("phone_") else { return true }
            if call.state == "ringing" || call.state == "offhook" {
                return (nowMs - call.timestampMs) < 180_000
            }
            if call.state == "idle" && (nowMs - call.timestampMs) > 10_000 {
                return false
            }
            let hasMatchingLog = logCalls.contains { abs($0.timestampMs - call.timestampMs) < 180_000 }
            return !hasMatchingLog
        }
        return filtered.sorted { $0.timestampMs > $1.timestampMs }
    }

    var activeLiveCall: SyncedCall? {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        return sortedCalls.first {
            !$0.dismissed
                && ($0.state == "ringing" || $0.state == "offhook")
                && (nowMs - $0.timestampMs) < 180_000
        }
    }

    var sortedNotifications: [SyncedNotification] {
        notificationsById.values.sorted { $0.postTimeMs > $1.postTimeMs }
    }

    var activeNotificationsCount: Int {
        notificationsById.values.filter { !$0.dismissed }.count
    }

    var sortedAllowedApps: [AllowedAppEntry] {
        allowedAppsByKey.values.sorted {
            if $0.enabled != $1.enabled { return $0.enabled && !$1.enabled }
            return $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedAscending
        }
    }

    var activeSims: [SimInfo] {
        deviceStatus?.sims ?? []
    }

    func sendSms(subId: Int, to: String, body: String) async -> String? {
        guard let client else {
            bannerError = "Not connected to Firebase"
            return nil
        }
        do {
            bannerError = ""
            return try await client.sendSms(subId: subId, to: to, body: body)
        } catch {
            bannerError = error.localizedDescription
            return nil
        }
    }

    func dismissNotification(_ notif: SyncedNotification, invokeMarkRead: Bool) async {
        notificationBridge.removeBanner(identifier: notif.notifId)
        if let existing = notificationsById[notif.notifId] {
            notificationsById[notif.notifId] = existing.applyingPatch([
                "dismissed": true,
                "dismissedBy": "ios",
            ])
        }
        guard let client else { return }
        do {
            _ = try await client.dismissNotification(
                notifId: notif.notifId,
                sbnKey: notif.sbnKey,
                invokeMarkRead: invokeMarkRead
            )
        } catch {
            bannerError = error.localizedDescription
        }
    }

    func dismissNotificationFromBanner(notifId: String, sbnKey: String, invokeMarkRead: Bool) async {
        if let existing = notificationsById[notifId] {
            await dismissNotification(existing, invokeMarkRead: invokeMarkRead)
            return
        }
        notificationBridge.removeBanner(identifier: notifId)
        guard let client else { return }
        _ = try? await client.dismissNotification(
            notifId: notifId,
            sbnKey: sbnKey,
            invokeMarkRead: invokeMarkRead
        )
    }

    func dismissCall(_ call: SyncedCall) async {
        await dismissCallNotification(callId: call.callId, number: call.number)
    }

    func rejectIncomingCall(callId: String, number: String) async {
        callKit.endLocalCall(callId: callId, reason: .declinedElsewhere)
        notificationBridge.clearCallBanner(callId: callId)
        if let existing = callsById[callId] {
            callsById[callId] = existing.applyingPatch([
                "state": "rejected",
                "dismissed": true,
                "dismissedBy": "ios",
            ])
        }
        guard let client else { return }
        do {
            _ = try await client.rejectCall(callId: callId, number: number)
        } catch {
            bannerError = error.localizedDescription
        }
    }

    func dismissCallNotification(callId: String, number: String) async {
        callKit.endLocalCall(callId: callId, reason: .unanswered)
        notificationBridge.clearCallBanner(callId: callId)
        if let existing = callsById[callId] {
            callsById[callId] = existing.applyingPatch([
                "dismissed": true,
                "dismissedBy": "ios",
            ])
        }
        guard let client else { return }
        do {
            _ = try await client.dismissCall(callId: callId, number: number)
        } catch {
            bannerError = error.localizedDescription
        }
    }

    func setAllowedApp(packageName: String, appName: String, enabled: Bool) async {
        guard let client else {
            bannerError = "Not connected to Firebase"
            return
        }
        do {
            _ = try await client.setAllowedApp(packageName: packageName, appName: appName, enabled: enabled)
        } catch {
            bannerError = error.localizedDescription
        }
    }

    func requestSyncHistory() async {
        guard let client else {
            bannerError = "Not connected to Firebase"
            return
        }
        do {
            _ = try await client.requestSyncHistory()
        } catch {
            bannerError = error.localizedDescription
        }
    }

    private func applySSEEvent(_ ev: RTDBEvent) {
        lastEventDate = Date()
        let parts = ev.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let isPatch = (ev.event == "patch")

        if parts.isEmpty {
            if let root = ev.data as? [String: Any] {
                hydrateRoot(root, isPatch: isPatch)
            } else if ev.data is NSNull {
                deviceStatus = nil
                messagesById = [:]
                callsById = [:]
                notificationsById = [:]
                allowedAppsByKey = [:]
                commandsById = [:]
            }
            isInitialHydrationComplete = true
            return
        }

        switch parts[0] {
        case "device":
            if parts.count == 1 {
                if let dict = ev.data as? [String: Any] {
                    deviceStatus = DeviceStatus.fromJSONDict(dict)
                } else if ev.data is NSNull {
                    deviceStatus = nil
                }
            }
        case "messages":
            applyMessages(parts: Array(parts.dropFirst()), data: ev.data, isPatch: isPatch)
        case "calls":
            applyCalls(parts: Array(parts.dropFirst()), data: ev.data, isPatch: isPatch)
        case "notifications":
            applyNotifications(parts: Array(parts.dropFirst()), data: ev.data, isPatch: isPatch)
        case "config":
            if parts.count >= 2, parts[1] == "allowedApps" {
                applyAllowedApps(parts: Array(parts.dropFirst(2)), data: ev.data, isPatch: isPatch)
            }
        case "commands":
            applyCommands(parts: Array(parts.dropFirst()), data: ev.data, isPatch: isPatch)
        default:
            break
        }
    }

    private func hydrateRoot(_ root: [String: Any], isPatch: Bool) {
        if let devDict = root["device"] as? [String: Any] {
            deviceStatus = DeviceStatus.fromJSONDict(devDict)
        } else if !isPatch {
            deviceStatus = nil
        }

        if let msgsDict = root["messages"] as? [String: Any] {
            var next = isPatch ? messagesById : [:]
            for (k, v) in msgsDict {
                if v is NSNull {
                    next.removeValue(forKey: k)
                } else if let obj = v as? [String: Any], let m = SyncedMessage.fromJSONDict(obj, id: k) {
                    next[k] = m
                    notifiedIds.insert("msg_\(k)")
                }
            }
            messagesById = next
            syncOtpCacheAndAutoFill()
        } else if !isPatch {
            messagesById = [:]
            syncOtpCacheAndAutoFill()
        }

        if let callsDict = root["calls"] as? [String: Any] {
            var next = isPatch ? callsById : [:]
            for (k, v) in callsDict {
                if v is NSNull {
                    next.removeValue(forKey: k)
                } else if let obj = v as? [String: Any], let c = SyncedCall.fromJSONDict(obj, id: k) {
                    next[k] = c
                    notifiedIds.insert("call_\(k)_\(c.state)")
                }
            }
            callsById = next
        } else if !isPatch {
            callsById = [:]
        }

        if let activeId = callKit.activeCallId {
            if let current = callsById[activeId] {
                if current.dismissed || current.state != "ringing" {
                    callKit.endLocalCall(callId: activeId, reason: endReason(forState: current.state))
                }
            } else {
                callKit.endLocalCall(callId: activeId, reason: .unanswered)
            }
        }

        if let notifsDict = root["notifications"] as? [String: Any] {
            var next = isPatch ? notificationsById : [:]
            for (k, v) in notifsDict {
                if v is NSNull {
                    next.removeValue(forKey: k)
                } else if let obj = v as? [String: Any], let n = SyncedNotification.fromJSONDict(obj, id: k) {
                    next[k] = n
                    notifiedIds.insert("notif_\(n.notifId)_\(n.postTimeMs)")
                }
            }
            notificationsById = next
        } else if !isPatch {
            notificationsById = [:]
        }

        if let cfgDict = root["config"] as? [String: Any],
           let appsDict = cfgDict["allowedApps"] as? [String: Any] {
            var next = isPatch ? allowedAppsByKey : [:]
            for (k, v) in appsDict {
                if v is NSNull {
                    next.removeValue(forKey: k)
                } else if let obj = v as? [String: Any], let app = AllowedAppEntry.fromJSONDict(obj, id: k) {
                    next[k] = app
                }
            }
            allowedAppsByKey = next
        } else if !isPatch {
            allowedAppsByKey = [:]
        }

        if let cmdsDict = root["commands"] as? [String: Any] {
            var next = isPatch ? commandsById : [:]
            for (k, v) in cmdsDict {
                if v is NSNull {
                    next.removeValue(forKey: k)
                } else if let obj = v as? [String: Any], let cmd = CommandStatus.fromJSONDict(obj, id: k) {
                    next[k] = cmd
                }
            }
            commandsById = next
        } else if !isPatch {
            commandsById = [:]
        }
    }

    private func applyMessages(parts: [String], data: Any?, isPatch: Bool) {
        if parts.isEmpty {
            if data is NSNull {
                messagesById = [:]
                syncOtpCacheAndAutoFill()
                return
            }
            guard let dict = data as? [String: Any] else { return }
            if !isPatch { messagesById = [:] }
            for (k, v) in dict {
                upsertMessage(id: k, raw: v)
            }
            syncOtpCacheAndAutoFill()
        } else if parts.count == 1 {
            upsertMessage(id: parts[0], raw: data)
            syncOtpCacheAndAutoFill()
        }
    }

    private func upsertMessage(id: String, raw: Any?) {
        if raw is NSNull || raw == nil {
            messagesById.removeValue(forKey: id)
            return
        }
        guard let dict = raw as? [String: Any], let msg = SyncedMessage.fromJSONDict(dict, id: id) else {
            return
        }
        let isNew = (messagesById[id] == nil)
        messagesById[id] = msg

        let ageMs = Int64(Date().timeIntervalSince1970 * 1000) - msg.timestampMs
        if isInitialHydrationComplete, isNew, msg.direction == "incoming", ageMs < 600_000 {
            let dedupKey = "msg_\(msg.address)_\(msg.timestampMs / 1000)"
            if notifiedIds.insert(dedupKey).inserted {
                notificationBridge.postSmsBanner(msg)
                if !msg.otpCode.isEmpty, ageMs < 300_000, autoCopyOtpEnabled {
                    copyOtpToClipboard(msg.otpCode)
                }
            }
        }
    }

    private func copyOtpToClipboard(_ code: String) {
        UIPasteboard.general.setItems(
            [[UIPasteboard.typeAutomatic: code]],
            options: [
                .localOnly: true,
                .expirationDate: Date().addingTimeInterval(300),
            ]
        )
        lastAutoCopyDate = Date()
    }

    private func syncOtpCacheAndAutoFill() {
        let sortedOtps = messagesById.values
            .filter { !$0.otpCode.isEmpty && $0.direction == "incoming" }
            .sorted { $0.timestampMs > $1.timestampMs }

        var unique: [CachedOtp] = []
        var seenCodes: Set<String> = []
        for msg in sortedOtps {
            let key = "\(msg.otpCode)|\(normalizeAddress(msg.address))"
            if seenCodes.insert(key).inserted {
                unique.append(CachedOtp(
                    id: msg.id,
                    code: msg.otpCode,
                    sender: msg.displaySender,
                    carrier: msg.carrier,
                    timestampMs: msg.timestampMs
                ))
            }
            if unique.count >= 10 { break }
        }

        SharedOtpStore.saveRecentOtps(unique)

        if #available(iOS 18.0, *) {
            let snapshot = unique
            Task {
                let state = await ASCredentialIdentityStore.shared.state()
                await MainActor.run {
                    self.autoFillEnabled = state.isEnabled
                }
                guard state.isEnabled else { return }
                let identities = snapshot.prefix(5).map { otp in
                    let sid = ASCredentialServiceIdentifier(identifier: otp.sender, type: .domain)
                    return ASOneTimeCodeCredentialIdentity(
                        serviceIdentifier: sid,
                        label: "\(otp.sender) (\(otp.carrier))",
                        recordIdentifier: otp.id
                    )
                }
                try? await ASCredentialIdentityStore.shared.replaceCredentialIdentities(identities)
            }
        }
    }

    private func applyCalls(parts: [String], data: Any?, isPatch: Bool) {
        if parts.isEmpty {
            if data is NSNull {
                callKit.endLocalCall(callId: nil, reason: .unanswered)
                for cid in callsById.keys {
                    notificationBridge.clearCallBanner(callId: cid)
                }
                callsById = [:]
                return
            }
            guard let dict = data as? [String: Any] else { return }
            if !isPatch { callsById = [:] }
            for (k, v) in dict {
                upsertCall(id: k, raw: v, isPatch: isPatch)
            }
        } else if parts.count == 1 {
            upsertCall(id: parts[0], raw: data, isPatch: isPatch)
        }
    }

    private func upsertCall(id: String, raw: Any?, isPatch: Bool) {
        if raw is NSNull || raw == nil {
            if let removed = callsById.removeValue(forKey: id) {
                notificationBridge.clearCallBanner(callId: removed.callId)
                callKit.endLocalCall(callId: removed.callId, reason: .unanswered)
            }
            return
        }
        guard let dict = raw as? [String: Any] else { return }

        let resolvedCall: SyncedCall
        let prevState: String?
        if let full = SyncedCall.fromJSONDict(dict, id: id) {
            prevState = callsById[id]?.state
            resolvedCall = full
            callsById[id] = full
        } else if isPatch, let existing = callsById[id] {
            prevState = existing.state
            resolvedCall = existing.applyingPatch(dict)
            callsById[id] = resolvedCall
        } else {
            return
        }

        if resolvedCall.dismissed {
            notificationBridge.clearRingingBanner()
            notificationBridge.clearCallBanner(callId: resolvedCall.callId)
            callKit.endLocalCall(
                callId: resolvedCall.callId,
                reason: resolvedCall.state == "rejected" ? .declinedElsewhere : .unanswered
            )
            return
        }

        guard isInitialHydrationComplete else { return }
        if resolvedCall.state == "idle"
            || resolvedCall.state == "offhook"
            || resolvedCall.state == "incoming_answered"
            || resolvedCall.state == "rejected" {
            notificationBridge.clearRingingBanner()
            notificationBridge.clearCallBanner(callId: resolvedCall.callId)
            callKit.endLocalCall(
                callId: resolvedCall.callId,
                reason: endReason(forState: resolvedCall.state)
            )
            return
        }

        if resolvedCall.callId.hasPrefix("log_") {
            let reason = endReason(forState: resolvedCall.state)
            for other in callsById.values where other.callId.hasPrefix("phone_")
                && abs(other.timestampMs - resolvedCall.timestampMs) < 120_000 {
                notificationBridge.clearCallBanner(callId: other.callId)
                callKit.endLocalCall(callId: other.callId, reason: reason)
            }
        }

        let ageMs = Int64(Date().timeIntervalSince1970 * 1000) - resolvedCall.timestampMs
        if resolvedCall.state == "ringing", ageMs < 90_000 {
            if callKit.isEnabled {
                if callKit.activeCallId == resolvedCall.callId {
                    let snap = resolvedCall
                    Task {
                        _ = await self.callKit.reportIncomingCall(snap)
                    }
                } else if prevState != "ringing",
                          notifiedIds.insert("call_\(id)_ringing").inserted {
                    let snap = resolvedCall
                    Task {
                        let ok = await self.callKit.reportIncomingCall(snap)
                        if !ok {
                            guard let current = self.callsById[snap.callId],
                                  current.state == "ringing",
                                  !current.dismissed else {
                                return
                            }
                            self.notificationBridge.postCallBanner(current)
                        }
                    }
                }
            } else if prevState != "ringing",
                      notifiedIds.insert("call_\(id)_ringing").inserted {
                notificationBridge.postCallBanner(resolvedCall)
            }
        } else if resolvedCall.state == "missed", prevState != "missed" {
            notificationBridge.clearRingingBanner()
            callKit.endLocalCall(callId: resolvedCall.callId, reason: .unanswered)
            let missedDedupKey = "missed_\(normalizeAddress(resolvedCall.number))_\(resolvedCall.timestampMs / 60_000)"
            if ageMs < 300_000,
               notifiedIds.insert("call_\(id)_missed").inserted,
               notifiedIds.insert(missedDedupKey).inserted {
                notificationBridge.postCallBanner(resolvedCall)
            }
        }
    }

    private func endReason(forState state: String) -> CXCallEndedReason {
        switch state {
        case "offhook", "incoming_answered":
            return .answeredElsewhere
        case "rejected":
            return .declinedElsewhere
        default:
            return .unanswered
        }
    }

    private func applyNotifications(parts: [String], data: Any?, isPatch: Bool) {
        if parts.isEmpty {
            if data is NSNull {
                for nid in notificationsById.keys {
                    notificationBridge.removeBanner(identifier: nid)
                }
                notificationsById = [:]
                return
            }
            guard let dict = data as? [String: Any] else { return }
            if !isPatch { notificationsById = [:] }
            for (k, v) in dict {
                upsertNotification(id: k, raw: v, isPatch: isPatch)
            }
        } else if parts.count == 1 {
            upsertNotification(id: parts[0], raw: data, isPatch: isPatch)
        }
    }

    private func upsertNotification(id: String, raw: Any?, isPatch: Bool) {
        if raw is NSNull || raw == nil {
            notificationsById.removeValue(forKey: id)
            notificationBridge.removeBanner(identifier: id)
            return
        }
        guard let dict = raw as? [String: Any] else { return }

        if let full = SyncedNotification.fromJSONDict(dict, id: id) {
            let prev = notificationsById[id]
            notificationsById[id] = full
            if full.dismissed {
                notificationBridge.removeBanner(identifier: full.notifId)
            } else if isInitialHydrationComplete,
                      (prev == nil || prev?.postTimeMs != full.postTimeMs || prev?.text != full.text),
                      notifiedIds.insert("notif_\(full.notifId)_\(full.postTimeMs)").inserted {
                notificationBridge.postAndroidNotificationBanner(full)
            }
        } else if isPatch, let existing = notificationsById[id] {
            let updated = existing.applyingPatch(dict)
            notificationsById[id] = updated
            if updated.dismissed {
                notificationBridge.removeBanner(identifier: updated.notifId)
            }
        }
    }

    private func applyAllowedApps(parts: [String], data: Any?, isPatch: Bool) {
        if parts.isEmpty {
            if data is NSNull {
                allowedAppsByKey = [:]
                return
            }
            guard let dict = data as? [String: Any] else { return }
            if !isPatch { allowedAppsByKey = [:] }
            for (k, v) in dict {
                upsertAllowedApp(key: k, raw: v)
            }
        } else if parts.count == 1 {
            upsertAllowedApp(key: parts[0], raw: data)
        }
    }

    private func upsertAllowedApp(key: String, raw: Any?) {
        if raw is NSNull || raw == nil {
            allowedAppsByKey.removeValue(forKey: key)
            return
        }
        guard let dict = raw as? [String: Any], let entry = AllowedAppEntry.fromJSONDict(dict, id: key) else {
            return
        }
        allowedAppsByKey[key] = entry
    }

    private func applyCommands(parts: [String], data: Any?, isPatch: Bool) {
        if parts.isEmpty {
            if data is NSNull {
                commandsById = [:]
                return
            }
            guard let dict = data as? [String: Any] else { return }
            if !isPatch { commandsById = [:] }
            for (k, v) in dict {
                upsertCommand(id: k, raw: v)
            }
        } else if parts.count == 1 {
            upsertCommand(id: parts[0], raw: data)
        }
    }

    private func upsertCommand(id: String, raw: Any?) {
        if raw is NSNull || raw == nil {
            commandsById.removeValue(forKey: id)
            return
        }
        guard let dict = raw as? [String: Any], let cmd = CommandStatus.fromJSONDict(dict, id: id) else {
            return
        }
        commandsById[id] = cmd
    }

    private func normalizeAddress(_ raw: String) -> String {
        let digits = raw.filter(\.isNumber)
        if digits.count >= 10 {
            return String(digits.suffix(10))
        }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func deduplicateMessages(_ list: [SyncedMessage]) -> [SyncedMessage] {
        let sorted = list.sorted { a, b in
            if a.timestampMs != b.timestampMs { return a.timestampMs > b.timestampMs }
            return a.id > b.id
        }
        var kept: [SyncedMessage] = []
        for candidate in sorted {
            if let existingIdx = kept.firstIndex(where: {
                $0.body == candidate.body && abs($0.timestampMs - candidate.timestampMs) < 30_000
            }) {
                if kept[existingIdx].id.hasPrefix("live_") && candidate.id.hasPrefix("sms_") {
                    kept[existingIdx] = candidate
                }
            } else {
                kept.append(candidate)
            }
        }
        return kept
    }
}
