import Foundation
import UIKit
import UserNotifications

enum AppTab: Hashable {
    case messages
    case notifications
    case calls
    case status
}

final class NotificationBridge: NSObject, UNUserNotificationCenterDelegate {
    static let categoryAndroidNotif = "ANDROID_NOTIF"
    static let categorySmsOtp = "SMS_OTP"
    static let categoryCallAlert = "CALL_ALERT"

    static let actionMarkReadDismiss = "MARK_READ_DISMISS"
    static let actionCopyOtp = "COPY_OTP"
    static let actionDismissCall = "DISMISS_CALL"

    var onDismissAndroidNotification: ((_ notifId: String, _ sbnKey: String, _ invokeMarkRead: Bool) async -> Void)?
    var onDismissCallNotification: ((_ callId: String, _ number: String) async -> Void)?
    var onOpenTab: ((_ tab: AppTab) -> Void)?

    override init() {
        super.init()
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        registerCategories()
    }

    func registerCategories() {
        let markReadAction = UNNotificationAction(
            identifier: Self.actionMarkReadDismiss,
            title: "Mark Read & Dismiss",
            options: []
        )
        let androidCategory = UNNotificationCategory(
            identifier: Self.categoryAndroidNotif,
            actions: [markReadAction],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )

        let copyOtpAction = UNNotificationAction(
            identifier: Self.actionCopyOtp,
            title: "Copy OTP",
            options: []
        )
        let smsCategory = UNNotificationCategory(
            identifier: Self.categorySmsOtp,
            actions: [copyOtpAction],
            intentIdentifiers: [],
            options: []
        )

        let dismissCallAction = UNNotificationAction(
            identifier: Self.actionDismissCall,
            title: "Dismiss",
            options: []
        )
        let callCategory = UNNotificationCategory(
            identifier: Self.categoryCallAlert,
            actions: [dismissCallAction],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )

        UNUserNotificationCenter.current().setNotificationCategories([
            androidCategory,
            smsCategory,
            callCategory,
        ])
    }

    func requestAuthorization() async -> UNAuthorizationStatus {
        let center = UNUserNotificationCenter.current()
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        return await currentAuthorizationStatus()
    }

    func currentAuthorizationStatus() async -> UNAuthorizationStatus {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return settings.authorizationStatus
    }

    func postSmsBanner(_ msg: SyncedMessage) {
        let content = UNMutableNotificationContent()
        content.title = msg.displaySender
        content.subtitle = msg.carrier.isEmpty ? "SMS" : "\(msg.carrier) SMS"
        content.body = msg.body
        content.sound = .default
        if !msg.otpCode.isEmpty {
            content.categoryIdentifier = Self.categorySmsOtp
            content.userInfo = [
                "tab": "messages",
                "otpCode": msg.otpCode,
            ]
        } else {
            content.userInfo = ["tab": "messages"]
        }
        let req = UNNotificationRequest(identifier: "sms_\(msg.id)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    func postCallBanner(_ call: SyncedCall) {
        let isRinging = call.state == "ringing"
        let isMissed = call.state == "missed"
        guard isRinging || isMissed else { return }

        let content = UNMutableNotificationContent()
        let carrierTag = call.carrier.isEmpty ? "SIM" : call.carrier
        content.title = isRinging ? "Incoming Call (\(carrierTag))" : "Missed Call (\(carrierTag))"
        content.body = call.displayCaller
        content.sound = isRinging ? .defaultRingtone : .default
        content.categoryIdentifier = Self.categoryCallAlert
        content.interruptionLevel = .timeSensitive
        content.userInfo = [
            "tab": "calls",
            "callId": call.callId,
            "number": call.number,
        ]

        let reqId = isRinging ? "call_ringing_active" : "call_\(call.callId)"
        let req = UNNotificationRequest(identifier: reqId, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    func clearRingingBanner() {
        removeBanner(identifier: "call_ringing_active")
    }

    func clearCallBanner(callId: String) {
        removeBanner(identifier: "call_\(callId)")
        if callId.hasPrefix("phone_") {
            clearRingingBanner()
        }
    }

    func postAndroidNotificationBanner(_ notif: SyncedNotification) {
        guard !notif.dismissed else {
            removeBanner(identifier: notif.notifId)
            return
        }
        let content = UNMutableNotificationContent()
        content.title = notif.title.isEmpty ? notif.appName : notif.title
        content.subtitle = notif.appName
        content.body = notif.text.isEmpty ? notif.appName : notif.text
        content.sound = .default
        content.categoryIdentifier = Self.categoryAndroidNotif
        content.userInfo = [
            "tab": "notifications",
            "notifId": notif.notifId,
            "sbnKey": notif.sbnKey,
        ]
        let req = UNNotificationRequest(identifier: notif.notifId, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    func removeBanner(identifier: String) {
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        let actionId = response.actionIdentifier
        let catId = response.notification.request.content.categoryIdentifier

        if actionId == Self.actionCopyOtp, let otp = info["otpCode"] as? String, !otp.isEmpty {
            DispatchQueue.main.async {
                UIPasteboard.general.string = otp
                completionHandler()
            }
            return
        }

        if catId == Self.categoryAndroidNotif,
           let notifId = info["notifId"] as? String,
           let sbnKey = info["sbnKey"] as? String,
           (actionId == Self.actionMarkReadDismiss || actionId == UNNotificationDismissActionIdentifier) {
            let markRead = (actionId == Self.actionMarkReadDismiss)
            let dismissCb = self.onDismissAndroidNotification
            Task { @MainActor in
                var bgId: UIBackgroundTaskIdentifier = .invalid
                bgId = UIApplication.shared.beginBackgroundTask(withName: "DismissAndroidNotif") {
                    if bgId != .invalid {
                        UIApplication.shared.endBackgroundTask(bgId)
                        bgId = .invalid
                    }
                }
                if let dismissCb {
                    await dismissCb(notifId, sbnKey, markRead)
                }
                if bgId != .invalid {
                    UIApplication.shared.endBackgroundTask(bgId)
                }
                completionHandler()
            }
            return
        }

        if catId == Self.categoryCallAlert,
           let callId = info["callId"] as? String,
           (actionId == Self.actionDismissCall || actionId == UNNotificationDismissActionIdentifier) {
            let number = (info["number"] as? String) ?? ""
            let dismissCallCb = self.onDismissCallNotification
            Task { @MainActor in
                var bgId: UIBackgroundTaskIdentifier = .invalid
                bgId = UIApplication.shared.beginBackgroundTask(withName: "DismissCallNotif") {
                    if bgId != .invalid {
                        UIApplication.shared.endBackgroundTask(bgId)
                        bgId = .invalid
                    }
                }
                if let dismissCallCb {
                    await dismissCallCb(callId, number)
                }
                if bgId != .invalid {
                    UIApplication.shared.endBackgroundTask(bgId)
                }
                completionHandler()
            }
            return
        }

        if actionId == UNNotificationDefaultActionIdentifier, let tabStr = info["tab"] as? String {
            let tab: AppTab = switch tabStr {
            case "notifications": .notifications
            case "calls": .calls
            default: .messages
            }
            let openTab = self.onOpenTab
            DispatchQueue.main.async {
                openTab?(tab)
                completionHandler()
            }
            return
        }

        completionHandler()
    }
}
