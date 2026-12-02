import Foundation

struct FirebaseConfig: Codable, Equatable {
    let apiKey: String
    let databaseUrl: String
    let uid: String
    let email: String
    let refreshToken: String

    var normalizedDatabaseUrl: String {
        var trimmed = databaseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }

    var isValid: Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !normalizedDatabaseUrl.isEmpty
            && !uid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !refreshToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct SimInfo: Identifiable, Hashable {
    var id: Int { subId }
    let subId: Int
    let slotIndex: Int
    let carrier: String
    let displayName: String

    static func fromJSONDict(_ dict: [String: Any]) -> SimInfo {
        let subId = JSONParse.int(dict["subId"], fallback: -1)
        let slotIndex = JSONParse.int(dict["slotIndex"], fallback: -1)
        let carrier = JSONParse.string(dict["carrier"], fallback: "SIM")
        let displayName = JSONParse.string(dict["displayName"], fallback: carrier)
        return SimInfo(subId: subId, slotIndex: slotIndex, carrier: carrier, displayName: displayName)
    }
}

struct DeviceStatus: Equatable {
    let online: Bool
    let lastHeartbeatMs: Int64
    let batteryPct: Int
    let charging: Bool
    let sims: [SimInfo]

    static func fromJSONDict(_ dict: [String: Any]) -> DeviceStatus {
        let online = JSONParse.bool(dict["online"], fallback: false)
        let lastHeartbeatMs = JSONParse.int64(dict["lastHeartbeatMs"], fallback: 0)
        let batteryPct = JSONParse.int(dict["batteryPct"], fallback: -1)
        let charging = JSONParse.bool(dict["charging"], fallback: false)
        var sims: [SimInfo] = []
        if let arr = dict["sims"] as? [[String: Any]] {
            sims = arr.map { SimInfo.fromJSONDict($0) }
        }
        return DeviceStatus(
            online: online,
            lastHeartbeatMs: lastHeartbeatMs,
            batteryPct: batteryPct,
            charging: charging,
            sims: sims
        )
    }
}

struct SyncedMessage: Identifiable, Hashable {
    let id: String
    let androidId: Int64
    let subId: Int
    let slotIndex: Int
    let carrier: String
    let address: String
    let contactName: String
    let body: String
    let otpCode: String
    let direction: String
    let read: Bool
    let timestampMs: Int64

    var displaySender: String {
        contactName.isEmpty ? address : contactName
    }

    var isOutgoing: Bool {
        direction == "outgoing"
    }

    static func fromJSONDict(_ dict: [String: Any], id: String) -> SyncedMessage? {
        let address = JSONParse.string(dict["address"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let body = JSONParse.string(dict["body"])
        let ts = JSONParse.int64(dict["timestampMs"], fallback: 0)
        guard !address.isEmpty, ts > 0 else { return nil }
        return SyncedMessage(
            id: id,
            androidId: JSONParse.int64(dict["androidId"], fallback: 0),
            subId: JSONParse.int(dict["subId"], fallback: -1),
            slotIndex: JSONParse.int(dict["slotIndex"], fallback: -1),
            carrier: JSONParse.string(dict["carrier"], fallback: "SIM"),
            address: address,
            contactName: JSONParse.string(dict["contactName"]),
            body: body,
            otpCode: JSONParse.string(dict["otpCode"]),
            direction: JSONParse.string(dict["direction"], fallback: "incoming"),
            read: JSONParse.bool(dict["read"], fallback: false),
            timestampMs: ts
        )
    }
}

struct SmsThread: Identifiable, Hashable {
    var id: String { addressKey }
    let addressKey: String
    let address: String
    let contactName: String
    let latestMessage: SyncedMessage
    let messages: [SyncedMessage]

    var displayTitle: String {
        contactName.isEmpty ? address : contactName
    }

    var latestOtp: String? {
        messages.first(where: { !$0.otpCode.isEmpty })?.otpCode
    }
}

struct SyncedCall: Identifiable, Hashable {
    let id: String
    let callId: String
    let subId: Int
    let slotIndex: Int
    let carrier: String
    let number: String
    let contactName: String
    let state: String
    let timestampMs: Int64
    let durationSec: Int64
    let dismissed: Bool
    let dismissedBy: String

    var displayCaller: String {
        if !contactName.isEmpty { return contactName }
        return number.isEmpty ? "Unknown Caller" : number
    }

    static func fromJSONDict(_ dict: [String: Any], id: String) -> SyncedCall? {
        let callId = JSONParse.string(dict["callId"], fallback: id)
        let state = JSONParse.string(dict["state"])
        let ts = JSONParse.int64(dict["timestampMs"], fallback: 0)
        guard !state.isEmpty else { return nil }
        return SyncedCall(
            id: id,
            callId: callId,
            subId: JSONParse.int(dict["subId"], fallback: -1),
            slotIndex: JSONParse.int(dict["slotIndex"], fallback: -1),
            carrier: JSONParse.string(dict["carrier"], fallback: "SIM"),
            number: JSONParse.string(dict["number"]),
            contactName: JSONParse.string(dict["contactName"]),
            state: state,
            timestampMs: ts,
            durationSec: JSONParse.int64(dict["durationSec"], fallback: 0),
            dismissed: JSONParse.bool(dict["dismissed"], fallback: false),
            dismissedBy: JSONParse.string(dict["dismissedBy"])
        )
    }

    func applyingPatch(_ dict: [String: Any]) -> SyncedCall {
        SyncedCall(
            id: id,
            callId: JSONParse.string(dict["callId"], fallback: callId),
            subId: dict["subId"] != nil ? JSONParse.int(dict["subId"], fallback: subId) : subId,
            slotIndex: dict["slotIndex"] != nil ? JSONParse.int(dict["slotIndex"], fallback: slotIndex) : slotIndex,
            carrier: dict["carrier"] != nil ? JSONParse.string(dict["carrier"], fallback: carrier) : carrier,
            number: dict["number"] != nil ? JSONParse.string(dict["number"]) : number,
            contactName: dict["contactName"] != nil ? JSONParse.string(dict["contactName"]) : contactName,
            state: dict["state"] != nil ? JSONParse.string(dict["state"], fallback: state) : state,
            timestampMs: dict["timestampMs"] != nil ? JSONParse.int64(dict["timestampMs"], fallback: timestampMs) : timestampMs,
            durationSec: dict["durationSec"] != nil ? JSONParse.int64(dict["durationSec"], fallback: durationSec) : durationSec,
            dismissed: dict["dismissed"] != nil ? JSONParse.bool(dict["dismissed"], fallback: dismissed) : dismissed,
            dismissedBy: dict["dismissedBy"] != nil ? JSONParse.string(dict["dismissedBy"]) : dismissedBy
        )
    }
}

struct SyncedNotification: Identifiable, Hashable {
    var id: String { notifId }
    let notifId: String
    let sbnKey: String
    let packageName: String
    let appName: String
    let title: String
    let text: String
    let postTimeMs: Int64
    let dismissed: Bool
    let dismissedBy: String
    let hasMarkReadAction: Bool

    static func fromJSONDict(_ dict: [String: Any], id: String) -> SyncedNotification? {
        let sbnKey = JSONParse.string(dict["sbnKey"])
        let packageName = JSONParse.string(dict["packageName"])
        guard !sbnKey.isEmpty, !packageName.isEmpty else { return nil }
        return SyncedNotification(
            notifId: JSONParse.string(dict["notifId"], fallback: id),
            sbnKey: sbnKey,
            packageName: packageName,
            appName: JSONParse.string(dict["appName"], fallback: packageName),
            title: JSONParse.string(dict["title"]),
            text: JSONParse.string(dict["text"]),
            postTimeMs: JSONParse.int64(dict["postTimeMs"], fallback: 0),
            dismissed: JSONParse.bool(dict["dismissed"], fallback: false),
            dismissedBy: JSONParse.string(dict["dismissedBy"]),
            hasMarkReadAction: JSONParse.bool(dict["hasMarkReadAction"], fallback: false)
        )
    }

    func applyingPatch(_ dict: [String: Any]) -> SyncedNotification {
        SyncedNotification(
            notifId: JSONParse.string(dict["notifId"], fallback: notifId),
            sbnKey: JSONParse.string(dict["sbnKey"], fallback: sbnKey),
            packageName: JSONParse.string(dict["packageName"], fallback: packageName),
            appName: JSONParse.string(dict["appName"], fallback: appName),
            title: dict["title"] != nil ? JSONParse.string(dict["title"]) : title,
            text: dict["text"] != nil ? JSONParse.string(dict["text"]) : text,
            postTimeMs: dict["postTimeMs"] != nil ? JSONParse.int64(dict["postTimeMs"], fallback: postTimeMs) : postTimeMs,
            dismissed: dict["dismissed"] != nil ? JSONParse.bool(dict["dismissed"], fallback: dismissed) : dismissed,
            dismissedBy: dict["dismissedBy"] != nil ? JSONParse.string(dict["dismissedBy"]) : dismissedBy,
            hasMarkReadAction: dict["hasMarkReadAction"] != nil
                ? JSONParse.bool(dict["hasMarkReadAction"], fallback: hasMarkReadAction)
                : hasMarkReadAction
        )
    }
}

struct AllowedAppEntry: Identifiable, Hashable {
    let id: String
    let packageName: String
    let appName: String
    let enabled: Bool

    static func fromJSONDict(_ dict: [String: Any], id: String) -> AllowedAppEntry? {
        let pkg = JSONParse.string(dict["packageName"]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pkg.isEmpty else { return nil }
        let name = JSONParse.string(dict["appName"], fallback: pkg)
        return AllowedAppEntry(
            id: id,
            packageName: pkg,
            appName: name.isEmpty ? pkg : name,
            enabled: JSONParse.bool(dict["enabled"], fallback: true)
        )
    }
}

struct CommandStatus: Identifiable, Hashable {
    let id: String
    let type: String
    let status: String
    let error: String
    let createdAtMs: Int64

    static func fromJSONDict(_ dict: [String: Any], id: String) -> CommandStatus? {
        let type = JSONParse.string(dict["type"])
        let status = JSONParse.string(dict["status"])
        guard !type.isEmpty, !status.isEmpty else { return nil }
        return CommandStatus(
            id: id,
            type: type,
            status: status,
            error: JSONParse.string(dict["error"]),
            createdAtMs: JSONParse.int64(dict["createdAtMs"], fallback: 0)
        )
    }
}

enum JSONParse {
    static func string(_ value: Any?, fallback: String = "") -> String {
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return fallback
    }

    static func int(_ value: Any?, fallback: Int = 0) -> Int {
        if let i = value as? Int { return i }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String, let parsed = Int(s) { return parsed }
        return fallback
    }

    static func int64(_ value: Any?, fallback: Int64 = 0) -> Int64 {
        if let i = value as? Int64 { return i }
        if let i = value as? Int { return Int64(i) }
        if let d = value as? Double { return Int64(d) }
        if let n = value as? NSNumber { return n.int64Value }
        if let s = value as? String, let parsed = Int64(s) { return parsed }
        return fallback
    }

    static func bool(_ value: Any?, fallback: Bool = false) -> Bool {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        if let s = value as? String { return s.lowercased() == "true" }
        return fallback
    }
}
