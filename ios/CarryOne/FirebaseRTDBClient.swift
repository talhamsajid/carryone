import Foundation
import os

struct RTDBEvent {
    let event: String
    let path: String
    let data: Any?
}

enum FirebaseClientError: LocalizedError {
    case httpError(Int)
    case missingAuthData
    case cancelled

    var errorDescription: String? {
        switch self {
        case .httpError(let code):
            return "Firebase request failed with HTTP \(code)"
        case .missingAuthData:
            return "Unable to authenticate Firebase session"
        case .cancelled:
            return "Stream cancelled"
        }
    }
}

private actor AuthCoordinator {
    private let config: FirebaseConfig
    private let session: URLSession
    private var idToken: String?
    private var expiresAt: Date = .distantPast

    init(config: FirebaseConfig, session: URLSession) {
        self.config = config
        self.session = session
    }

    func validIdToken(forceRefresh: Bool) async throws -> String {
        if !forceRefresh, let current = idToken, Date() < expiresAt.addingTimeInterval(-300) {
            return current
        }
        guard let encodedKey = config.apiKey.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://securetoken.googleapis.com/v1/token?key=\(encodedKey)") else {
            throw FirebaseClientError.missingAuthData
        }
        var allowedChars = CharacterSet.alphanumerics
        allowedChars.insert(charactersIn: "-._~")
        let encodedRefresh = config.refreshToken.addingPercentEncoding(withAllowedCharacters: allowedChars) ?? config.refreshToken
        let bodyString = "grant_type=refresh_token&refresh_token=\(encodedRefresh)"

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(bodyString.utf8)

        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            throw FirebaseClientError.httpError(code)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FirebaseClientError.missingAuthData
        }
        let next = (json["id_token"] as? String) ?? (json["access_token"] as? String) ?? ""
        guard !next.isEmpty else {
            throw FirebaseClientError.missingAuthData
        }
        let expSec = TimeInterval(Int((json["expires_in"] as? String) ?? "") ?? 3600)
        self.idToken = next
        self.expiresAt = Date().addingTimeInterval(expSec)
        return next
    }
}

private final class SSERedirectDelegate: NSObject, URLSessionTaskDelegate {
    // URLSession strips Accept on 301/302/307 redirects unless reapplied.
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        var redirected = request
        redirected.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        redirected.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        completionHandler(redirected)
    }
}

final class FirebaseRTDBClient {
    private static let logger = Logger(subsystem: "app.carryone", category: "FirebaseRTDB")

    private let config: FirebaseConfig
    private let restSession: URLSession
    private let sseSession: URLSession
    private let redirectDelegate: SSERedirectDelegate
    private let auth: AuthCoordinator

    init(config: FirebaseConfig) {
        self.config = config
        let restCfg = URLSessionConfiguration.default
        restCfg.timeoutIntervalForRequest = 20
        restCfg.timeoutIntervalForResource = 30
        self.restSession = URLSession(configuration: restCfg)

        let sseCfg = URLSessionConfiguration.default
        sseCfg.timeoutIntervalForRequest = 75
        sseCfg.timeoutIntervalForResource = 86400
        self.redirectDelegate = SSERedirectDelegate()
        self.sseSession = URLSession(configuration: sseCfg, delegate: self.redirectDelegate, delegateQueue: nil)
        self.auth = AuthCoordinator(config: config, session: self.restSession)
    }

    func streamEvents(
        onStatus: @escaping @MainActor @Sendable (_ connected: Bool, _ detail: String) -> Void,
        onEvent: @escaping @MainActor @Sendable (_ event: RTDBEvent) -> Void
    ) async {
        var backoffSec: Double = 1.0
        while !Task.isCancelled {
            do {
                await onStatus(false, "Connecting to Firebase...")
                let idVal = try await auth.validIdToken(forceRefresh: false)
                guard let url = buildStreamURL(idValue: idVal) else {
                    await onStatus(false, "Invalid Firebase URL")
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    continue
                }
                var req = URLRequest(url: url)
                req.httpMethod = "GET"
                req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")

                let (bytes, resp) = try await sseSession.bytes(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 401 || code == 403 {
                    _ = try? await auth.validIdToken(forceRefresh: true)
                    throw FirebaseClientError.httpError(code)
                }
                guard (200..<300).contains(code) else {
                    throw FirebaseClientError.httpError(code)
                }

                backoffSec = 1.0
                await onStatus(true, "Connected")

                var currentEvent: String?
                var dataLines: [String] = []
                var lineBytes: [UInt8] = []
                lineBytes.reserveCapacity(1024)

                for try await byte in bytes {
                    if Task.isCancelled { break }
                    if byte == 0x0A {
                        if lineBytes.last == 0x0D {
                            lineBytes.removeLast()
                        }
                        let line = String(decoding: lineBytes, as: UTF8.self)
                        lineBytes.removeAll(keepingCapacity: true)

                        if line.isEmpty {
                            if let evName = currentEvent {
                                let joined = dataLines.joined(separator: "\n")
                                currentEvent = nil
                                dataLines.removeAll(keepingCapacity: true)
                                if evName == "auth_revoked" || evName == "cancel" {
                                    _ = try? await auth.validIdToken(forceRefresh: true)
                                    throw FirebaseClientError.cancelled
                                }
                                if (evName == "put" || evName == "patch"),
                                   let parsed = parseSSEPayload(event: evName, rawData: joined) {
                                    await onEvent(parsed)
                                }
                            }
                        } else if line.hasPrefix("event:") {
                            currentEvent = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                        } else if line.hasPrefix("data:") {
                            dataLines.append(String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces))
                        }
                    } else {
                        lineBytes.append(byte)
                    }
                }
            } catch {
                if Task.isCancelled { break }
                Self.logger.warning("SSE reconnect: \(error.localizedDescription, privacy: .public)")
                await onStatus(false, "Reconnecting...")
            }

            if !Task.isCancelled {
                let ns = UInt64(backoffSec * 1_000_000_000)
                try? await Task.sleep(nanoseconds: ns)
                backoffSec = min(backoffSec * 2.0, 15.0)
            }
        }
        sseSession.invalidateAndCancel()
        restSession.invalidateAndCancel()
    }

    func sendSms(subId: Int, to: String, body: String) async throws -> String {
        try await submitCommand(type: "send_sms", extra: [
            "subId": subId,
            "to": to,
            "body": body,
        ])
    }

    func dismissNotification(notifId: String, sbnKey: String, invokeMarkRead: Bool) async throws -> String {
        try await submitCommand(type: "dismiss_notification", extra: [
            "notifId": notifId,
            "sbnKey": sbnKey,
            "invokeMarkRead": invokeMarkRead,
        ])
    }

    func dismissCall(callId: String, number: String) async throws -> String {
        try await submitCommand(type: "dismiss_call", extra: [
            "callId": callId,
            "number": number,
        ])
    }

    func rejectCall(callId: String, number: String) async throws -> String {
        try await submitCommand(type: "reject_call", extra: [
            "callId": callId,
            "number": number,
        ])
    }

    func setAllowedApp(packageName: String, appName: String, enabled: Bool) async throws -> String {
        try await submitCommand(type: "set_allowed_app", extra: [
            "packageName": packageName,
            "appName": appName,
            "enabled": enabled,
        ])
    }

    func requestSyncHistory() async throws -> String {
        try await submitCommand(type: "sync_history", extra: [
            "smsLimit": 100,
            "callLimit": 50,
        ])
    }

    private func submitCommand(type: String, extra: [String: Any]) async throws -> String {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let cmdId = "ios_\(nowMs)_\(UUID().uuidString.prefix(8).lowercased())"
        var payload = extra
        payload["type"] = type
        payload["status"] = "pending"
        payload["createdAtMs"] = nowMs
        try await putCommand(cmdId: cmdId, payload: payload)
        return cmdId
    }

    private func putCommand(cmdId: String, payload: [String: Any]) async throws {
        let jsonData = try JSONSerialization.data(withJSONObject: payload)
        try await request(method: "PUT", relativePath: "commands/\(cmdId)", body: jsonData)
    }

    private func request(method: String, relativePath: String, body: Data?) async throws {
        for attempt in 0..<2 {
            let idVal = try await auth.validIdToken(forceRefresh: attempt > 0)
            guard let url = buildNodeURL(relativePath: relativePath, idValue: idVal) else {
                throw FirebaseClientError.missingAuthData
            }
            var req = URLRequest(url: url)
            req.httpMethod = method
            req.timeoutInterval = 15
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = body

            let (_, resp) = try await restSession.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if (code == 401 || code == 403) && attempt == 0 {
                continue
            }
            guard (200..<300).contains(code) else {
                Self.logger.warning("RTDB \(method, privacy: .public) \(relativePath, privacy: .public) HTTP \(code)")
                throw FirebaseClientError.httpError(code)
            }
            return
        }
    }

    private func buildStreamURL(idValue: String) -> URL? {
        let encodedUid = config.uid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? config.uid
        var comps = URLComponents(string: "\(config.normalizedDatabaseUrl)/users/\(encodedUid).json")
        comps?.queryItems = [URLQueryItem(name: "auth", value: idValue)]
        return comps?.url
    }

    private func buildNodeURL(relativePath: String, idValue: String) -> URL? {
        let encodedUid = config.uid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? config.uid
        let cleanRel = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var comps = URLComponents(string: "\(config.normalizedDatabaseUrl)/users/\(encodedUid)/\(cleanRel).json")
        comps?.queryItems = [URLQueryItem(name: "auth", value: idValue)]
        return comps?.url
    }

    private func parseSSEPayload(event: String, rawData: String) -> RTDBEvent? {
        guard !rawData.isEmpty, rawData != "null",
              let data = rawData.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let path = json["path"] as? String else {
            return nil
        }
        return RTDBEvent(event: event, path: path, data: json["data"])
    }
}
