import SwiftUI
import UIKit

struct MessagesView: View {
    @EnvironmentObject var store: SyncStore
    @State private var selectedCarrier: String = "All"
    @State private var searchText: String = ""
    @State private var showCompose: Bool = false
    @State private var copiedBanner: String = ""

    private var carrierFilters: [String] {
        var names = ["All"]
        for sim in store.activeSims where !sim.carrier.isEmpty && !names.contains(sim.carrier) {
            names.append(sim.carrier)
        }
        return names
    }

    private var filteredThreads: [SmsThread] {
        store.sortedThreads.filter { thread in
            if selectedCarrier != "All" && !thread.messages.contains(where: { $0.carrier == selectedCarrier }) {
                return false
            }
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty else { return true }
            return thread.displayTitle.localizedCaseInsensitiveContains(q)
                || thread.address.localizedCaseInsensitiveContains(q)
                || thread.latestMessage.body.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Picker("SIM Carrier", selection: $selectedCarrier) {
                        ForEach(carrierFilters, id: \.self) { carrier in
                            Text(carrier).tag(carrier)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(AppTheme.canvas)

                if !copiedBanner.isEmpty {
                    Text(copiedBanner)
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundColor(AppTheme.accentText)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(AppTheme.accentSoft)
                }

                if !store.isInitialHydrationComplete {
                    ScrollView {
                        VStack(spacing: 10) {
                            ForEach(0..<5, id: \.self) { _ in SkeletonCard() }
                        }
                        .padding(16)
                    }
                    .background(AppTheme.canvas)
                } else if filteredThreads.isEmpty {
                    ContentUnavailableView(
                        "No Messages",
                        systemImage: "message",
                        description: Text("Synced Dual-SIM SMS conversations will appear here.")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppTheme.canvas)
                } else {
                    List(filteredThreads) { thread in
                        ZStack {
                            NavigationLink {
                                ThreadDetailView(thread: thread)
                            } label: {
                                EmptyView()
                            }
                            .opacity(0)

                            ThreadRowView(thread: thread) { otp in
                                UIPasteboard.general.string = otp
                                copiedBanner = "Copied OTP \(otp)"
                                Task {
                                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                                    copiedBanner = ""
                                }
                            }
                            .flatCard(padding: 12)
                        }
                        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(AppTheme.canvas)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .background(AppTheme.canvas)
                }
            }
            .background(AppTheme.canvas)
            .navigationTitle("Messages")
            .searchable(text: $searchText, prompt: "Search sender or text")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showCompose = true
                    } label: {
                        Image(systemName: "square.and.pencil")
                            .foregroundColor(AppTheme.accentText)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                }
            }
            .sheet(isPresented: $showCompose) {
                ComposeSmsSheet()
            }
        }
    }
}

private struct ThreadRowView: View {
    let thread: SmsThread
    let onCopyOtp: (String) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AvatarMonogram(
                title: thread.displayTitle,
                isAccent: CarrierBadge.usesPrimaryTint(thread.latestMessage.carrier)
            )

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(thread.displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(AppTheme.ink)
                        .lineLimit(1)
                    CarrierBadge(carrier: thread.latestMessage.carrier)
                    Spacer()
                    Text(Formatters.shortTimestamp(ms: thread.latestMessage.timestampMs))
                        .font(.caption.monospacedDigit())
                        .foregroundColor(AppTheme.muted)
                }

                Text(thread.latestMessage.body)
                    .font(.footnote)
                    .foregroundColor(AppTheme.muted)
                    .lineLimit(2)

                if let otp = thread.latestOtp {
                    Button {
                        onCopyOtp(otp)
                    } label: {
                        Text("Copy OTP \(otp)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundColor(AppTheme.accentText)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(AppTheme.accentSoft)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

private struct ThreadDetailView: View {
    @EnvironmentObject var store: SyncStore
    let thread: SmsThread

    @State private var draftBody: String = ""
    @State private var selectedSubId: Int = -1
    @State private var sendingCmdId: String?
    @State private var copiedOtp: String = ""

    private var chronologicalMessages: [SyncedMessage] {
        let live = store.sortedThreads.first(where: { $0.id == thread.id })?.messages ?? thread.messages
        return live.sorted { $0.timestampMs < $1.timestampMs }
    }

    private var activeSendStatus: CommandStatus? {
        guard let cmdId = sendingCmdId else { return nil }
        return store.commandsById[cmdId]
    }

    var body: some View {
        VStack(spacing: 0) {
            if !copiedOtp.isEmpty {
                Text("Copied OTP \(copiedOtp)")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundColor(AppTheme.accentText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(AppTheme.accentSoft)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(chronologicalMessages) { msg in
                            HStack {
                                if msg.isOutgoing { Spacer(minLength: 40) }
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(msg.body)
                                        .font(.subheadline)
                                        .foregroundColor(msg.isOutgoing ? .white : AppTheme.ink)
                                        .textSelection(.enabled)

                                    HStack(spacing: 6) {
                                        Text(msg.carrier)
                                            .font(.caption2.weight(.medium))
                                            .foregroundColor(msg.isOutgoing ? .white.opacity(0.85) : AppTheme.muted)
                                        Text(Formatters.shortTimestamp(ms: msg.timestampMs))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundColor(msg.isOutgoing ? .white.opacity(0.85) : AppTheme.muted)
                                        if !msg.otpCode.isEmpty {
                                            Button {
                                                UIPasteboard.general.string = msg.otpCode
                                                copiedOtp = msg.otpCode
                                            } label: {
                                                Text("OTP \(msg.otpCode)")
                                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                                    .foregroundColor(msg.isOutgoing ? .white : AppTheme.accentText)
                                                    .padding(.horizontal, 7)
                                                    .padding(.vertical, 3)
                                                    .background(msg.isOutgoing ? Color.white.opacity(0.20) : AppTheme.accentSoft)
                                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                                            }
                                        }
                                    }
                                }
                                .padding(11)
                                .background(msg.isOutgoing ? AppTheme.accent : AppTheme.surface)
                                .overlay(
                                    RoundedRectangle(cornerRadius: AppTheme.radius)
                                        .stroke(msg.isOutgoing ? AppTheme.accent : AppTheme.border, lineWidth: 1)
                                )
                                .clipShape(RoundedRectangle(cornerRadius: AppTheme.radius))
                                if !msg.isOutgoing { Spacer(minLength: 40) }
                            }
                            .id(msg.id)
                        }
                    }
                    .padding(16)
                }
                .background(AppTheme.canvas)
                .onAppear {
                    if let last = chronologicalMessages.last {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                    if selectedSubId <= 0 {
                        selectedSubId = thread.latestMessage.subId > 0
                            ? thread.latestMessage.subId
                            : (store.activeSims.first?.subId ?? -1)
                    }
                }
            }

            if let cmd = activeSendStatus {
                Text("SMS send status: \(cmd.status)\(cmd.error.isEmpty ? "" : " (\(cmd.error))")")
                    .font(.caption)
                    .foregroundColor(cmd.status == "failed" ? AppTheme.alert : AppTheme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(AppTheme.surface)
            }

            VStack(spacing: 8) {
                if !store.activeSims.isEmpty {
                    Picker("Send via SIM", selection: $selectedSubId) {
                        ForEach(store.activeSims) { sim in
                            Text("SIM \(sim.slotIndex + 1): \(sim.carrier)").tag(sim.subId)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                HStack(spacing: 8) {
                    TextField("Reply via Android...", text: $draftBody, axis: .vertical)
                        .foregroundColor(AppTheme.ink)
                        .lineLimit(1...4)
                        .padding(10)
                        .background(AppTheme.surfaceElevated)
                        .overlay(
                            RoundedRectangle(cornerRadius: AppTheme.radius)
                                .stroke(AppTheme.border, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: AppTheme.radius))

                    Button {
                        let text = draftBody.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty else { return }
                        let subId = selectedSubId > 0 ? selectedSubId : thread.latestMessage.subId
                        draftBody = ""
                        Task {
                            sendingCmdId = await store.sendSms(subId: subId, to: thread.address, body: text)
                        }
                    } label: {
                        Text("Send")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 16)
                            .frame(minHeight: 44)
                            .background(AppTheme.accent)
                            .clipShape(RoundedRectangle(cornerRadius: AppTheme.radius))
                    }
                    .disabled(draftBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(12)
            .background(AppTheme.surface)
            .overlay(Rectangle().frame(height: 1).foregroundColor(AppTheme.border), alignment: .top)
        }
        .background(AppTheme.canvas)
        .navigationTitle(thread.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ComposeSmsSheet: View {
    @EnvironmentObject var store: SyncStore
    @Environment(\.dismiss) private var dismiss

    @State private var recipient: String = ""
    @State private var bodyText: String = ""
    @State private var selectedSubId: Int = -1
    @State private var sending: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Recipient") {
                    TextField("Phone number", text: $recipient)
                        .foregroundColor(AppTheme.ink)
                        .keyboardType(.phonePad)
                }
                .listRowBackground(AppTheme.surface)

                if !store.activeSims.isEmpty {
                    Section("SIM Card") {
                        Picker("Send from", selection: $selectedSubId) {
                            ForEach(store.activeSims) { sim in
                                Text("SIM \(sim.slotIndex + 1): \(sim.carrier)").tag(sim.subId)
                            }
                        }
                        .foregroundColor(AppTheme.ink)
                    }
                    .listRowBackground(AppTheme.surface)
                }

                Section("Message") {
                    TextEditor(text: $bodyText)
                        .foregroundColor(AppTheme.ink)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 110)
                }
                .listRowBackground(AppTheme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(AppTheme.canvas)
            .navigationTitle("New SMS")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") {
                        let to = recipient.trimmingCharacters(in: .whitespacesAndNewlines)
                        let msg = bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !to.isEmpty, !msg.isEmpty else { return }
                        sending = true
                        Task {
                            let sub = selectedSubId > 0 ? selectedSubId : (store.activeSims.first?.subId ?? -1)
                            _ = await store.sendSms(subId: sub, to: to, body: msg)
                            sending = false
                            dismiss()
                        }
                    }
                    .disabled(sending || recipient.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                if selectedSubId <= 0 {
                    selectedSubId = store.activeSims.first?.subId ?? -1
                }
            }
        }
    }
}
