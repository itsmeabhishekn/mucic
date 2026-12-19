import Foundation
import UserNotifications

/// A sideloaded app stops opening when its signature expires (after 7 days
/// with a free Apple ID). The expiry date is in the provisioning profile that
/// Sideloadly or SideStore puts inside the app when signing it.
enum AppExpiry {
    struct Info {
        let expires: Date
        let teamName: String?
    }

    /// nil when there is no profile, e.g. an App Store or simulator build.
    static let info: Info? = load()

    private static func load() -> Info? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex)
        else { return nil }
        let xml = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let plist = try? PropertyListSerialization.propertyList(from: xml, format: nil) as? [String: Any],
              let date = plist["ExpirationDate"] as? Date else { return nil }
        return Info(expires: date, teamName: plist["TeamName"] as? String)
    }

    static var secondsLeft: TimeInterval? { info.map { $0.expires.timeIntervalSinceNow } }

    /// "in 6 days", "in 5 hours", "in 20 minutes".
    static var remainingText: String {
        guard let left = secondsLeft else { return "" }
        if left <= 0 { return "expired" }
        let hours = Int(left / 3600)
        if hours >= 48 { return "in \(hours / 24) days" }
        if hours >= 1 { return hours == 1 ? "in 1 hour" : "in \(hours) hours" }
        return "in \(max(1, Int(left / 60))) min"
    }

    static var isSoon: Bool { (secondsLeft ?? .infinity) < 2 * 86400 }

    private static let reminderIDs = ["expiry.1day", "expiry.3hours"]

    /// Replaces the reminders with ones for the current expiry date. Runs at
    /// every launch, so a re-sign or SideStore refresh moves them along.
    @MainActor
    static func scheduleReminders() async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: reminderIDs)
        guard AppSettings.shared.expiryReminders, let info else { return }
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        guard granted else { return }

        let reminders: [(String, TimeInterval, String)] = [
            ("expiry.1day", 86400,
             "mucic stops opening in about a day. Re-sign it with Sideloadly to keep it working. Your songs and playlists are kept. (If SideStore already refreshed it, ignore this.)"),
            ("expiry.3hours", 3 * 3600,
             "mucic stops opening in about 3 hours. Re-sign it now with Sideloadly or SideStore. (If it was already refreshed, ignore this.)"),
        ]
        for (id, before, body) in reminders {
            let fire = info.expires.addingTimeInterval(-before)
            let wait = fire.timeIntervalSinceNow
            guard wait > 60 else { continue }
            let content = UNMutableNotificationContent()
            content.title = "Time to re-sign mucic"
            content.body = body
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        }
    }
}
