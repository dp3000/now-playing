import SwiftUI
import UserNotifications
// Use the property wrapper on toolchains without the newer SwiftUI macro plugin.
typealias ViewState<Value> = SwiftUI.State<Value>

struct RecapView: View {
    @ObservedObject var controller: RecapController
    @AppStorage("recapReminders") private var reminders = false
    @ViewState private var notificationDenied = false
    @ViewState private var confirmClear = false
    @Environment(\.colorScheme) private var scheme

    @ViewState private var period: RecapPeriod = .sinceShare
    @ViewState private var start = Calendar.current.startOfDay(for: Date())
    @ViewState private var end = Calendar.current.startOfDay(for: Date())
    @ObservedObject private var sources = PlaybackSources.shared

    private var status: String {
        guard controller.enabled else { return "Local listening history is off" }
        if sources.enabled.isEmpty { return "Select a player in Sources to start tracking" }
        guard controller.todayCount > 0 else { return "Waiting for a listen on this Mac" }
        let unit = controller.todayCount == 1 ? "play" : "plays"
        return "\(controller.todayCount) \(unit) today · Daily draft at 8 AM"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Sorbet(size: 46)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Listening Recap").font(.system(size: 23, weight: .bold, design: .rounded))
                    Text(status)
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Track listens", isOn: Binding(get: { controller.enabled }, set: controller.setEnabled))
                    .toggleStyle(.switch)
                Menu {
                    Toggle("Notify when ready", isOn: Binding(get: { reminders }, set: setReminder))
                        .disabled(!controller.enabled)
                    Divider()
                    Button("Clear Recap History…", role: .destructive) { confirmClear = true }
                        .disabled(controller.rendering)
                } label: { Image(systemName: "ellipsis.circle").font(.title2) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("Recap settings")
            }.padding(.horizontal, 22).padding(.vertical, 14)
            Divider()
            if let message = controller.failure ?? controller.renderError ?? controller.musicError {
                HStack {
                    Text(message).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if controller.renderError == nil || controller.failure != nil {
                        Button("Retry") { controller.retry() }
                    } else {
                        Button("Dismiss") { controller.dismissRenderError() }
                    }
                }.padding()
            }
            controls
            Divider()
            if let draft = controller.drafts.first(where: { $0.id == controller.selection }) {
                SinglePostReview(draft: draft, controller: controller).id(draft.id).disabled(controller.rendering)
            } else {
                Spacer()
                (NSImage(named: "SorbetRecord").map { Image(nsImage: $0) } ?? Image(systemName: "opticaldisc"))
                    .resizable().scaledToFit().frame(width: 164, height: 164)
                    .shadow(color: Color.purple.opacity(0.15), radius: 12, y: 6)
                Text(controller.todayCount > 0 ? "Ready to make your recap" :
                     controller.enabled ? "Ready after your first listen" : "What’s been on repeat?")
                    .font(.system(size: 24, weight: .bold, design: .rounded)).padding(.top, 15)
                Text(controller.enabled
                     ? "A play counts after 30 seconds or half its length. Choose a period and click Generate to make your card."
                     : "Turn on Track listens to make a recap from your selected players. Review your card and edit the caption before you share it.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    .frame(maxWidth: 395).fixedSize(horizontal: false, vertical: true).padding(.top, 9)
                Spacer()
            }
            Text("History stays on this Mac for today and the previous seven days. Nothing posts automatically.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(12)
        }
        .frame(minWidth: 772, minHeight: 570)
        .background(scheme == .dark ? Color(hex: 0x211b25) : Color(hex: 0xf8f6ff))
        .tint(scheme == .dark ? .pink : Color(hex: 0xb42551))
        .alert("Clear recap history?", isPresented: $confirmClear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear History", role: .destructive) { controller.clear() }
        } message: {
            Text("This removes all recorded listens and drafts from Now Playing. Copies you exported are kept. Turn off Track listens to stop recording new plays.")
        }
        .alert("Notifications are off", isPresented: $notificationDenied) {
            Button("OK") {}
        } message: {
            Text("Allow notifications for Now Playing in System Settings, then enable Notify when ready again.")
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Picker("Period", selection: $period) {
                    ForEach(RecapPeriod.allCases) { Text($0.rawValue).tag($0) }
                }.fixedSize()
                Button("Generate") { controller.preview(period, start: start, end: end) }
                    .disabled(controller.rendering || controller.failure != nil || (period == .custom && start > end))
                if controller.rendering { ProgressView().controlSize(.small) }
                Spacer()
                if !controller.drafts.isEmpty {
                    Picker("Review", selection: $controller.selection) {
                        if controller.selection == nil {
                            Text("Choose draft").tag(URL?.none)
                        }
                        ForEach(controller.drafts) { draft in
                            Text(draft.recap.shortDate + (draft.preview ? " · Snapshot" : " · Daily"))
                                .tag(Optional(draft.id))
                        }
                    }.fixedSize()
                }
            }
            if period == .custom {
                let today = Calendar.current.startOfDay(for: Date())
                let oldest = Calendar.current.date(byAdding: .day, value: -7, to: today)!
                HStack {
                    DatePicker("From", selection: $start, in: oldest...today, displayedComponents: .date)
                    DatePicker("Through", selection: $end, in: oldest...today, displayedComponents: .date)
                    if start > end { Text("Choose an earlier start date.").foregroundStyle(.secondary) }
                }.fixedSize()
            } else if period == .sinceShare {
                Text(controller.lastShare.map { "New plays after " + $0.formatted(date: .abbreviated, time: .shortened) }
                     ?? "Includes all saved plays until you mark a recap as shared.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }.padding(.horizontal, 22).padding(.vertical, 12)
    }

    private func setReminder(_ value: Bool) {
        guard value else {
            reminders = false
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["daily-recap"])
            return
        }
        Task {
            reminders = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) == true
            notificationDenied = !reminders
        }
    }
}
