import SwiftUI
import UIKit

enum AppTheme {
    private static func dynamic(lightHex: UInt32, darkHex: UInt32, alpha: CGFloat = 1.0) -> Color {
        Color(UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? darkHex : lightHex
            let r = CGFloat((hex >> 16) & 0xFF) / 255.0
            let g = CGFloat((hex >> 8) & 0xFF) / 255.0
            let b = CGFloat(hex & 0xFF) / 255.0
            return UIColor(red: r, green: g, blue: b, alpha: alpha)
        })
    }

    static let canvas = dynamic(lightHex: 0xF7F5F0, darkHex: 0x121210)
    static let surface = dynamic(lightHex: 0xFFFFFF, darkHex: 0x1C1B19)
    static let surfaceElevated = dynamic(lightHex: 0xEFECE5, darkHex: 0x262522)
    static let border = dynamic(lightHex: 0xDDD9D0, darkHex: 0x32302C)
    static let ink = dynamic(lightHex: 0x1C1B18, darkHex: 0xF2EFE9)
    static let muted = dynamic(lightHex: 0x5A5751, darkHex: 0xA6A29A)

    // Deep fill for white button text; bright foreground tint for text and icons.
    static let accent = dynamic(lightHex: 0x1F5C5B, darkHex: 0x2E7D7B)
    static let accentText = dynamic(lightHex: 0x1F5C5B, darkHex: 0x5BC0BE)
    static let accentSoft = dynamic(lightHex: 0x1F5C5B, darkHex: 0x5BC0BE, alpha: 0.14)

    static let simSecondary = dynamic(lightHex: 0x7C5810, darkHex: 0xE5B55C)
    static let simSecondarySoft = dynamic(lightHex: 0x7C5810, darkHex: 0xE5B55C, alpha: 0.14)

    static let alert = dynamic(lightHex: 0xB43E2E, darkHex: 0xE05A47)
    static let alertSoft = dynamic(lightHex: 0xB43E2E, darkHex: 0xE05A47, alpha: 0.14)

    static let radius: CGFloat = 6
}

struct FlatCardModifier: ViewModifier {
    var padding: CGFloat = 14

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(AppTheme.surface)
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.radius)
                    .stroke(AppTheme.border, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.radius))
    }
}

extension View {
    func flatCard(padding: CGFloat = 14) -> some View {
        modifier(FlatCardModifier(padding: padding))
    }
}

struct AvatarMonogram: View {
    let title: String
    let isAccent: Bool

    var body: some View {
        let initial = title.trimmingCharacters(in: .whitespacesAndNewlines)
            .first
            .map { String($0).uppercased() } ?? "#"
        Text(initial)
            .font(.subheadline.weight(.semibold))
            .foregroundColor(isAccent ? AppTheme.accentText : AppTheme.ink)
            .frame(width: 36, height: 36)
            .background(isAccent ? AppTheme.accentSoft : AppTheme.surfaceElevated)
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.radius)
                    .stroke(AppTheme.border, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.radius))
    }
}

struct CarrierBadge: View {
    let carrier: String

    static func usesPrimaryTint(_ label: String) -> Bool {
        let sum = label.utf8.reduce(0) { $0 &+ Int($1) }
        return (sum % 2) == 0
    }

    var body: some View {
        let label = carrier.isEmpty ? "SIM" : carrier
        let usePrimary = Self.usesPrimaryTint(label)
        Text(label)
            .font(.caption2.weight(.semibold))
            .foregroundColor(usePrimary ? AppTheme.accentText : AppTheme.simSecondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(usePrimary ? AppTheme.accentSoft : AppTheme.simSecondarySoft)
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke((usePrimary ? AppTheme.accentText : AppTheme.simSecondary).opacity(0.35), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

struct SkeletonCard: View {
    @State private var faded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: 3)
                .fill(AppTheme.border)
                .frame(width: 140, height: 12)
            RoundedRectangle(cornerRadius: 3)
                .fill(AppTheme.border.opacity(0.7))
                .frame(maxWidth: .infinity, minHeight: 10, maxHeight: 10)
        }
        .flatCard()
        .opacity(faded ? 0.55 : 1.0)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                faded = true
            }
        }
    }
}

enum Formatters {
    private static let timeFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()

    private static let dateTimeFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    static func shortTimestamp(ms: Int64) -> String {
        guard ms > 0 else { return "" }
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
        if Calendar.current.isDateInToday(date) {
            return timeFmt.string(from: date)
        }
        return dateTimeFmt.string(from: date)
    }

    static func duration(_ sec: Int64) -> String {
        guard sec > 0 else { return "0s" }
        let m = sec / 60
        let s = sec % 60
        if m > 0 {
            return "\(m)m \(s)s"
        }
        return "\(s)s"
    }

    static func countdown(until target: Date, now: Date = Date()) -> String {
        let diff = Int(target.timeIntervalSince(now))
        if diff <= 0 {
            return "Expired"
        }
        let days = diff / 86400
        let hours = (diff % 86400) / 3600
        let mins = (diff % 3600) / 60
        return "\(days)d \(hours)h \(mins)m"
    }
}
