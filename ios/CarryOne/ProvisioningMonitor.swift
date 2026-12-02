import Foundation
import UserNotifications

struct ProvisioningInfo: Equatable {
    let expirationDate: Date
    let creationDate: Date?
    let teamName: String
}

enum ProvisioningMonitor {
    private static let reminderOffsets: [(id: String, hoursBefore: Double, label: String)] = [
        ("renewal_48h", 48, "48 hours"),
        ("renewal_24h", 24, "24 hours"),
        ("renewal_6h", 6, "6 hours"),
    ]

    static func loadEmbeddedProfile() -> ProvisioningInfo? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let rawData = try? Data(contentsOf: url) else {
            return nil
        }
        guard let startTag = "<plist".data(using: .utf8),
              let endTag = "</plist>".data(using: .utf8),
              let startRange = rawData.range(of: startTag),
              let endRange = rawData.range(of: endTag, in: startRange.lowerBound..<rawData.endIndex) else {
            return nil
        }
        let plistData = rawData.subdata(in: startRange.lowerBound..<endRange.upperBound)
        guard let plist = try? PropertyListSerialization.propertyList(
            from: plistData,
            options: [],
            format: nil
        ) as? [String: Any],
              let expirationDate = plist["ExpirationDate"] as? Date else {
            return nil
        }
        let creationDate = plist["CreationDate"] as? Date
        let teamName = (plist["TeamName"] as? String) ?? "Personal Team"
        return ProvisioningInfo(
            expirationDate: expirationDate,
            creationDate: creationDate,
            teamName: teamName
        )
    }

    static func scheduleRenewalReminders(expirationDate: Date) {
        let center = UNUserNotificationCenter.current()
        let ids = reminderOffsets.map(\.id)
        center.removePendingNotificationRequests(withIdentifiers: ids)

        let now = Date()
        for item in reminderOffsets {
            let fireDate = expirationDate.addingTimeInterval(-item.hoursBefore * 3600)
            guard fireDate > now else { continue }

            let content = UNMutableNotificationContent()
            content.title = "Sideload Profile Expires in \(item.label)"
            content.body = "Run ./scripts/renew-ios.sh on your Mac to refresh your 7-day CarryOne signature."
            content.sound = .default

            let comps = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute, .second],
                from: fireDate
            )
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            let req = UNNotificationRequest(identifier: item.id, content: content, trigger: trigger)
            center.add(req)
        }
    }
}
