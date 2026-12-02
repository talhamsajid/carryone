import Combine
import SwiftUI
import UIKit

struct StatusView: View {
    @EnvironmentObject var store: SyncStore
    @EnvironmentObject var keepalive: BackgroundKeepalive
    @EnvironmentObject var callKit: CallKitManager

    @State private var now: Date = Date()
    @State private var copiedRenewCmd: Bool = false

    private let timer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    cloudCard
                    androidCard
                    keepaliveCard
                    otpCard
                    renewalCard
                    actionsCard
                }
                .padding(16)
            }
            .background(AppTheme.canvas)
            .navigationTitle("Status")
            .onReceive(timer) { tick in
                now = tick
            }
            .onAppear {
                store.refreshNotificationPermission()
            }
        }
    }

    private var cloudCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("CLOUD SYNC")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(AppTheme.muted)
                Spacer()
                Text(store.isConnected ? "Live" : "Offline")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(store.isConnected ? AppTheme.accentText : AppTheme.alert)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(store.isConnected ? AppTheme.accentSoft : AppTheme.alertSoft)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }

            statusRow(label: "Stream", value: store.connectionDetail, highlight: store.isConnected)
            statusRow(label: "Credentials", value: "Stored in iOS Keychain", highlight: false)
            if let last = store.lastEventDate {
                statusRow(label: "Last Event", value: last.formatted(date: .omitted, time: .standard), highlight: false)
            }
        }
        .flatCard()
    }

    private var androidCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("ANDROID COMPANION")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(AppTheme.muted)
                Spacer()
                if let dev = store.deviceStatus {
                    Text(dev.online ? "Online" : "Offline")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(dev.online ? AppTheme.accentText : AppTheme.alert)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(dev.online ? AppTheme.accentSoft : AppTheme.alertSoft)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
            }

            if let dev = store.deviceStatus {
                if dev.batteryPct >= 0 {
                    VStack(alignment: .leading, spacing: 6) {
                        statusRow(
                            label: "Battery",
                            value: "\(dev.batteryPct)% (\(dev.charging ? "Charging" : "Discharging"))",
                            highlight: false
                        )
                        GeometryReader { geo in
                            let ratio = max(0.0, min(1.0, Double(dev.batteryPct) / 100.0))
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(AppTheme.surfaceElevated)
                                    .frame(height: 6)
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(dev.batteryPct <= 20 ? AppTheme.alert : AppTheme.accentText)
                                    .frame(width: geo.size.width * ratio, height: 6)
                            }
                        }
                        .frame(height: 6)
                    }
                }
                if !dev.sims.isEmpty {
                    ForEach(dev.sims) { sim in
                        statusRow(
                            label: "SIM \(sim.slotIndex + 1)",
                            value: "\(sim.carrier) (subId \(sim.subId))",
                            highlight: false
                        )
                    }
                }
                if dev.lastHeartbeatMs > 0 {
                    statusRow(
                        label: "Heartbeat",
                        value: Formatters.shortTimestamp(ms: dev.lastHeartbeatMs),
                        highlight: false
                    )
                }
            } else {
                Text("Waiting for device status")
                    .font(.subheadline)
                    .foregroundColor(AppTheme.muted)
            }
        }
        .flatCard()
    }

    private var keepaliveCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("ALWAYS-WARM & NATIVE ALERTS")
                .font(.caption.weight(.semibold))
                .foregroundColor(AppTheme.muted)

            Toggle("Background SSE Keepalive", isOn: $keepalive.isEnabled)
                .tint(AppTheme.accentText)
                .foregroundColor(AppTheme.ink)

            Toggle("Ring iPhone via CallKit", isOn: $callKit.isEnabled)
                .tint(AppTheme.accentText)
                .foregroundColor(AppTheme.ink)

            Text("Decline on the iPhone call screen rejects the call on Android. Accept silences the iPhone alert without bridging audio.")
                .font(.caption)
                .foregroundColor(AppTheme.muted)

            statusRow(
                label: "CallKit",
                value: callKitStatusText,
                highlight: callKit.isEnabled && callKit.lastError.isEmpty
            )
            statusRow(
                label: "Audio Keepalive",
                value: keepalive.isActive ? "Active (Silent MixWithOthers)" : "Inactive",
                highlight: keepalive.isActive
            )
            statusRow(
                label: "iOS Banners",
                value: authStatusText,
                highlight: store.notificationAuthStatus == .authorized
            )
        }
        .flatCard()
    }

    private var otpCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("OTP AUTO-FILL & KEYBOARD")
                .font(.caption.weight(.semibold))
                .foregroundColor(AppTheme.muted)

            Toggle("Auto-Copy Incoming OTP", isOn: $store.autoCopyOtpEnabled)
                .tint(AppTheme.accentText)
                .foregroundColor(AppTheme.ink)

            if let copiedAt = store.lastAutoCopyDate {
                statusRow(
                    label: "Last Auto-Copy",
                    value: copiedAt.formatted(date: .omitted, time: .shortened),
                    highlight: true
                )
            }

            statusRow(
                label: "System AutoFill",
                value: store.autoFillEnabled ? "Enabled" : "Not Enabled",
                highlight: store.autoFillEnabled
            )

            Text("Enable CarryOne OTP in Settings > General > Keyboard > Keyboards (Allow Full Access) for one-tap OTP insertion in any app.")
                .font(.caption)
                .foregroundColor(AppTheme.muted)
        }
        .flatCard()
    }

    private var renewalCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("7-DAY PERSONAL SIDELOAD")
                .font(.caption.weight(.semibold))
                .foregroundColor(AppTheme.muted)

            if let info = store.provisioningInfo {
                let remaining = Formatters.countdown(until: info.expirationDate, now: now)
                let hoursLeft = info.expirationDate.timeIntervalSince(now) / 3600.0
                statusRow(label: "Time Left", value: remaining, highlight: hoursLeft > 24)
                statusRow(
                    label: "Expires",
                    value: info.expirationDate.formatted(date: .abbreviated, time: .shortened),
                    highlight: false
                )
                Text("Local reminder alerts are scheduled at 48h, 24h, and 6h before expiry.")
                    .font(.caption)
                    .foregroundColor(AppTheme.muted)
            } else {
                Text("Embedded provisioning profile not present in bundle.")
                    .font(.footnote)
                    .foregroundColor(AppTheme.muted)
            }

            Button {
                UIPasteboard.general.string = "./scripts/renew-ios.sh"
                copiedRenewCmd = true
            } label: {
                Text(copiedRenewCmd ? "Copied ./scripts/renew-ios.sh" : "Copy Mac Renewal Command")
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(AppTheme.accentText)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(AppTheme.accentSoft)
                    .clipShape(RoundedRectangle(cornerRadius: AppTheme.radius))
            }
        }
        .flatCard()
    }

    private var actionsCard: some View {
        VStack(spacing: 10) {
            Button {
                Task {
                    await store.requestSyncHistory()
                }
            } label: {
                Text("Sync History From Android")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .background(AppTheme.accent)
                    .clipShape(RoundedRectangle(cornerRadius: AppTheme.radius))
            }

            Button {
                store.reconnect()
            } label: {
                Text("Reconnect Stream")
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(AppTheme.ink)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(AppTheme.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: AppTheme.radius)
                            .stroke(AppTheme.border, lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: AppTheme.radius))
            }
        }
    }

    private var callKitStatusText: String {
        if !callKit.isEnabled {
            return "Disabled"
        }
        return callKit.lastError.isEmpty ? "Ready" : callKit.lastError
    }

    private var authStatusText: String {
        switch store.notificationAuthStatus {
        case .authorized, .provisional, .ephemeral:
            return "Authorized"
        case .denied:
            return "Denied in Settings"
        default:
            return "Not Determined"
        }
    }

    private func statusRow(label: String, value: String, highlight: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(.subheadline)
                .foregroundColor(AppTheme.muted)
            Spacer()
            Text(value)
                .font(.subheadline.monospacedDigit())
                .foregroundColor(highlight ? AppTheme.accentText : AppTheme.ink)
                .multilineTextAlignment(.trailing)
        }
    }
}
