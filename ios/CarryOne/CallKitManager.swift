import AVFoundation
import CallKit
import Combine
import Foundation
import UIKit
import os

@MainActor
final class CallKitManager: NSObject, ObservableObject, CXProviderDelegate {
    private static let enabledKey = "callkit_ring_enabled"
    private static let logger = Logger(subsystem: "app.carryone", category: "CallKit")

    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            if !isEnabled {
                endLocalCall(callId: nil, reason: .unanswered)
            }
        }
    }

    @Published private(set) var activeCallId: String?
    @Published private(set) var lastError: String = ""

    var hasActiveCall: Bool {
        activeUuid != nil
    }

    var onRejectCall: ((_ callId: String, _ number: String) async -> Void)?
    var onWillStartCallKit: (() -> Void)?
    var onDidEndCallKit: (() -> Void)?

    private let provider: CXProvider
    private var activeUuid: UUID?
    private var activeNumber: String = ""
    private var suppressedRejectUuids: Set<UUID> = []
    private var autoEndTask: Task<Void, Never>?
    private var resumeAudioTask: Task<Void, Never>?

    override init() {
        if UserDefaults.standard.object(forKey: Self.enabledKey) == nil {
            self.isEnabled = true
        } else {
            self.isEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        }

        let config = CXProviderConfiguration()
        config.supportsVideo = false
        config.maximumCallsPerCallGroup = 1
        config.maximumCallGroups = 1
        config.includesCallsInRecents = false
        config.supportedHandleTypes = [.phoneNumber, .generic]
        self.provider = CXProvider(configuration: config)

        super.init()
        self.provider.setDelegate(self, queue: .main)
    }

    func reportIncomingCall(_ call: SyncedCall) async -> Bool {
        guard isEnabled else { return false }

        if let existingUuid = activeUuid, activeCallId == call.callId {
            if !call.number.isEmpty {
                activeNumber = call.number
            }
            provider.reportCall(with: existingUuid, updated: buildUpdate(for: call))
            return true
        }

        if activeUuid != nil {
            endLocalCall(callId: nil, reason: .unanswered)
        }

        resumeAudioTask?.cancel()
        resumeAudioTask = nil
        onWillStartCallKit?()

        let uuid = UUID()
        activeUuid = uuid
        activeCallId = call.callId
        activeNumber = call.number

        do {
            try await provider.reportNewIncomingCall(with: uuid, update: buildUpdate(for: call))
            lastError = ""
            print("CallKit reportNewIncomingCall succeeded")
            if activeUuid == uuid {
                startAutoEndTimer(for: call.callId)
            }
            return true
        } catch {
            let nsErr = error as NSError
            let errMsg = Self.describeError(nsErr)
            lastError = errMsg
            print("CallKit reportNewIncomingCall failed: \(nsErr.domain) code=\(nsErr.code) \(errMsg)")
            Self.logger.warning("CallKit reportNewIncomingCall failed: \(errMsg, privacy: .public)")
            if activeUuid == uuid {
                activeUuid = nil
                activeCallId = nil
                activeNumber = ""
            }
            scheduleResumeAudio()
            return false
        }
    }

    func endLocalCall(callId: String?, reason: CXCallEndedReason) {
        guard let uuid = activeUuid else { return }
        if let target = callId, target != activeCallId {
            return
        }
        autoEndTask?.cancel()
        autoEndTask = nil
        if suppressedRejectUuids.count > 64 {
            suppressedRejectUuids.removeAll()
        }
        suppressedRejectUuids.insert(uuid)
        activeUuid = nil
        activeCallId = nil
        activeNumber = ""
        provider.reportCall(with: uuid, endedAt: Date(), reason: reason)
        scheduleResumeAudio()
    }

    nonisolated func providerDidReset(_ provider: CXProvider) {
        MainActor.assumeIsolated {
            autoEndTask?.cancel()
            autoEndTask = nil
            activeUuid = nil
            activeCallId = nil
            activeNumber = ""
            suppressedRejectUuids.removeAll()
            scheduleResumeAudio()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        MainActor.assumeIsolated {
            if suppressedRejectUuids.count > 64 {
                suppressedRejectUuids.removeAll()
            }
            suppressedRejectUuids.insert(action.callUUID)
            autoEndTask?.cancel()
            autoEndTask = nil
            if activeUuid == action.callUUID {
                activeUuid = nil
                activeCallId = nil
                activeNumber = ""
            }
            action.fulfill()
            // Alert-only mode: acknowledge ring on iPhone without bridging audio or declining Android.
            provider.reportCall(with: action.callUUID, endedAt: Date(), reason: .answeredElsewhere)
            scheduleResumeAudio()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        MainActor.assumeIsolated {
            let wasSuppressed = suppressedRejectUuids.remove(action.callUUID) != nil
            var rejectCallId: String?
            var rejectNumber = ""
            if activeUuid == action.callUUID {
                rejectCallId = activeCallId
                rejectNumber = activeNumber
                activeUuid = nil
                activeCallId = nil
                activeNumber = ""
            }
            autoEndTask?.cancel()
            autoEndTask = nil
            action.fulfill()
            scheduleResumeAudio()

            if !wasSuppressed, let cid = rejectCallId, let rejectCb = onRejectCall {
                Task { @MainActor in
                    var bgId: UIBackgroundTaskIdentifier = .invalid
                    bgId = UIApplication.shared.beginBackgroundTask(withName: "RejectAndroidCall") {
                        if bgId != .invalid {
                            UIApplication.shared.endBackgroundTask(bgId)
                            bgId = .invalid
                        }
                    }
                    await rejectCb(cid, rejectNumber)
                    if bgId != .invalid {
                        UIApplication.shared.endBackgroundTask(bgId)
                    }
                }
            }
        }
    }

    nonisolated func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        MainActor.assumeIsolated {
            if activeUuid == nil {
                scheduleResumeAudio()
            }
        }
    }

    private func buildUpdate(for call: SyncedCall) -> CXCallUpdate {
        let update = CXCallUpdate()
        if !call.number.isEmpty {
            update.remoteHandle = CXHandle(type: .phoneNumber, value: call.number)
        } else {
            update.remoteHandle = CXHandle(type: .generic, value: call.displayCaller)
        }
        update.localizedCallerName = call.carrier.isEmpty
            ? call.displayCaller
            : "\(call.displayCaller) (\(call.carrier))"
        update.hasVideo = false
        update.supportsHolding = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsDTMF = false
        return update
    }

    private func startAutoEndTimer(for callId: String) {
        autoEndTask?.cancel()
        autoEndTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 90_000_000_000)
            guard !Task.isCancelled else { return }
            self?.endLocalCall(callId: callId, reason: .unanswered)
        }
    }

    private func scheduleResumeAudio() {
        resumeAudioTask?.cancel()
        resumeAudioTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled, let self, self.activeUuid == nil else { return }
            self.onDidEndCallKit?()
        }
    }

    private static func describeError(_ err: NSError) -> String {
        if err.domain == CXErrorDomainIncomingCall {
            switch err.code {
            case CXErrorCodeIncomingCallError.filteredByDoNotDisturb.rawValue:
                return "Filtered by Focus / Do Not Disturb"
            case CXErrorCodeIncomingCallError.filteredByBlockList.rawValue:
                return "Filtered by Blocked Contacts"
            case CXErrorCodeIncomingCallError.unentitled.rawValue:
                return "CallKit unentitled"
            default:
                break
            }
        }
        return err.localizedDescription
    }
}
