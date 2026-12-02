import SwiftUI

struct CallsView: View {
    @EnvironmentObject var store: SyncStore

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let active = store.activeLiveCall {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(active.state == "ringing" ? "Incoming Call" : "Call Active")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.white)
                                Text(active.carrier)
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.white.opacity(0.9))
                            }
                            Text(active.displayCaller)
                                .font(.headline)
                                .foregroundColor(.white)
                        }
                        Spacer()
                        HStack(spacing: 8) {
                            if active.state == "ringing" {
                                Button {
                                    Task {
                                        await store.rejectIncomingCall(callId: active.callId, number: active.number)
                                    }
                                } label: {
                                    Text("Reject")
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 12)
                                        .frame(minHeight: 36)
                                        .background(Color.black.opacity(0.28))
                                        .clipShape(RoundedRectangle(cornerRadius: 4))
                                }
                                .buttonStyle(.plain)
                            }
                            Button {
                                Task {
                                    await store.dismissCall(active)
                                }
                            } label: {
                                Text("Dismiss")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(AppTheme.alert)
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 36)
                                    .background(Color.white)
                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(14)
                    .background(AppTheme.alert)
                }

                if !store.isInitialHydrationComplete {
                    ScrollView {
                        VStack(spacing: 10) {
                            ForEach(0..<5, id: \.self) { _ in SkeletonCard() }
                        }
                        .padding(16)
                    }
                    .background(AppTheme.canvas)
                } else if store.sortedCalls.isEmpty {
                    ContentUnavailableView(
                        "No Call Activity",
                        systemImage: "phone",
                        description: Text("Recent Dual-SIM calls and live ring alerts appear here.")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppTheme.canvas)
                } else {
                    List(store.sortedCalls) { call in
                        CallRowView(
                            call: call,
                            onReject: call.state == "ringing" && !call.dismissed ? {
                                Task {
                                    await store.rejectIncomingCall(callId: call.callId, number: call.number)
                                }
                            } : nil,
                            onDismiss: {
                                Task {
                                    await store.dismissCall(call)
                                }
                            }
                        )
                        .flatCard(padding: 12)
                        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(AppTheme.canvas)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            if !call.dismissed && call.state == "ringing" {
                                Button("Reject") {
                                    Task {
                                        await store.rejectIncomingCall(callId: call.callId, number: call.number)
                                    }
                                }
                                .tint(AppTheme.alert)
                            }
                            if !call.dismissed && (call.state == "missed" || call.state == "ringing") {
                                Button("Dismiss") {
                                    Task {
                                        await store.dismissCall(call)
                                    }
                                }
                                .tint(AppTheme.accent)
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .background(AppTheme.canvas)
                }
            }
            .background(AppTheme.canvas)
            .navigationTitle("Calls")
        }
    }
}

private struct CallRowView: View {
    let call: SyncedCall
    let onReject: (() -> Void)?
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: iconName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(iconColor)
                    .frame(width: 36, height: 36)
                    .background(iconBgColor)
                    .overlay(
                        RoundedRectangle(cornerRadius: AppTheme.radius)
                            .stroke(AppTheme.border, lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: AppTheme.radius))

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(call.displayCaller)
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(AppTheme.ink)
                            .lineLimit(1)
                        CarrierBadge(carrier: call.carrier)
                    }

                    HStack(spacing: 8) {
                        Text(stateLabel)
                            .font(.caption.weight(.medium))
                            .foregroundColor(iconColor)
                        if call.durationSec > 0 {
                            Text(Formatters.duration(call.durationSec))
                                .font(.caption.monospacedDigit())
                                .foregroundColor(AppTheme.muted)
                        }
                        if call.dismissed {
                            Text(call.dismissedBy.isEmpty ? "Dismissed" : "Dismissed on \(call.dismissedBy)")
                                .font(.caption)
                                .foregroundColor(AppTheme.muted)
                        }
                    }
                }

                Spacer()

                Text(Formatters.shortTimestamp(ms: call.timestampMs))
                    .font(.caption.monospacedDigit())
                    .foregroundColor(AppTheme.muted)
            }

            if !call.dismissed && (call.state == "missed" || call.state == "ringing") {
                HStack(spacing: 8) {
                    Spacer()
                    if let onReject {
                        Button {
                            onReject()
                        } label: {
                            Text("Reject")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 34)
                                .background(AppTheme.alert)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain)
                    }
                    Button {
                        onDismiss()
                    } label: {
                        Text("Dismiss")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(AppTheme.ink)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 34)
                            .background(AppTheme.surfaceElevated)
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(AppTheme.border, lineWidth: 1)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var iconName: String {
        switch call.state {
        case "missed", "rejected":
            return "phone.down.fill"
        case "outgoing":
            return "phone.arrow.up.right"
        case "ringing":
            return "phone.badge.waveform"
        default:
            return "phone.arrow.down.left"
        }
    }

    private var iconColor: Color {
        switch call.state {
        case "missed", "rejected", "ringing":
            return call.dismissed ? AppTheme.muted : AppTheme.alert
        case "outgoing":
            return AppTheme.accentText
        default:
            return AppTheme.muted
        }
    }

    private var iconBgColor: Color {
        switch call.state {
        case "missed", "rejected", "ringing":
            return call.dismissed ? AppTheme.surfaceElevated : AppTheme.alertSoft
        case "outgoing":
            return AppTheme.accentSoft
        default:
            return AppTheme.surfaceElevated
        }
    }

    private var stateLabel: String {
        switch call.state {
        case "incoming_answered": return "Answered"
        case "outgoing": return "Outgoing"
        case "missed": return "Missed"
        case "rejected": return "Rejected"
        case "ringing": return "Ringing"
        case "offhook": return "In Call"
        case "idle": return "Ended"
        default: return call.state.capitalized
        }
    }
}
