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

    private var status: String {
        guard controller.enabled else { return "Local Apple Music history is off" }
        guard controller.todayCount > 0 else { return "Waiting for a listen on this Mac" }
        let unit = controller.todayCount == 1 ? "play" : "plays"
        return "\(controller.todayCount) \(unit) today · Ready tomorrow at 8 AM"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Sorbet(size: 46)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Daily Recap").font(.system(size: 23, weight: .bold, design: .rounded))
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
                    Button("Retry") { controller.retry() }
                }.padding()
            }
            if !controller.drafts.isEmpty || controller.todayCount > 0 || controller.rendering {
                HStack {
                    if !controller.drafts.isEmpty {
                        Picker("Recap", selection: $controller.selection) {
                            ForEach(controller.drafts) { draft in
                                Text(draft.recap.date + (draft.preview ? " · Preview" : ""))
                                    .tag(Optional(draft.id))
                            }
                        }.labelsHidden().fixedSize()
                    }
                    Spacer()
                    if controller.rendering {
                        ProgressView().controlSize(.small)
                        Text("Drawing recap…").foregroundStyle(.secondary)
                    } else if controller.todayCount > 0 {
                        Button("Preview Today") { controller.previewToday() }
                    }
                }.padding(.horizontal, 22).padding(.vertical, 10)
            }
            if let draft = controller.drafts.first(where: { $0.id == controller.selection }) {
                SinglePostReview(draft: draft).id(draft.id).disabled(controller.rendering)
            } else {
                Spacer()
                Image("SorbetRecord").resizable().scaledToFit().frame(width: 158, height: 158)
                    .shadow(color: Color.purple.opacity(0.15), radius: 12, y: 6)
                Text(controller.enabled ? "Your day in music" : "Create a daily listening recap")
                    .font(.system(size: 24, weight: .bold, design: .rounded)).padding(.top, 20)
                Text(controller.enabled
                     ? "Listen in Music on this Mac. A song counts after 30 seconds or half its length, whichever comes first."
                     : "Turn on Track listens to save the songs you play on this Mac. You can review and share your recap, with or without Slack.")
                    .font(.body).multilineTextAlignment(.center).foregroundStyle(.secondary)
                    .frame(maxWidth: 375).fixedSize(horizontal: false, vertical: true).padding(.top, 9)
                Spacer()
                Text("Now Playing keeps today and seven previous days on this Mac. Nothing posts automatically.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(20)
            }
        }
        .frame(minWidth: 540, minHeight: 520)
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
