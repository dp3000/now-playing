import SwiftUI

struct Panel: View {
    @ObservedObject var model: Model
    @ObservedObject var recaps: RecapController
    let showRecap: () -> Void
    @Environment(\.colorScheme) private var appearance

    private let accent = Color(hex: 0xb42551)
    private var signIn: Bool { model.workspace == nil || model.reconnect }
    var body: some View {
        VStack(spacing: 0) {
            if signIn {
                welcome
            } else {
                settings
            }
            if let message = model.error {
                Text(message).foregroundStyle(.secondary).font(.callout)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12).accessibilityLabel("Error. " + message)
            } else if let notice = model.notice {
                Text(notice).foregroundStyle(.secondary).font(.callout)
                    .multilineTextAlignment(.center).padding(.top, 10)
            }
            Spacer(minLength: 10)
            actions
            Divider().padding(.vertical, 12)
            Button(action: showRecap) {
                HStack(spacing: 9) {
                    Image(systemName: "opticaldisc").foregroundStyle(appearance == .dark ? Color.pink : accent)
                    Text("Daily Recap").fontWeight(.semibold)
                    Spacer()
                    Text(recapStatus).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }
                .font(.system(size: 13)).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        .frame(width: 336)
        .padding(.horizontal, 30)
        .padding(.top, 34)
        .padding(.bottom, 23)
        .frame(width: 396, height: 548)
        .background {
            let dark = appearance == .dark
            (dark ? Color(hex: 0x211b25) : Color(hex: 0xfdfcff))
                .overlay(RadialGradient(colors: [Color(hex: 0xa18bff).opacity(dark ? 0.21 : 0.17), .clear],
                                        center: .init(x: 0.46, y: 0.19), startRadius: 8, endRadius: 242))
        }
        .tint(accent)
        .alert("Delete local Slack data?", isPresented: $model.confirmErase) {
            Button("Cancel", role: .cancel) {}
            Button("Delete Local Data", role: .destructive) { model.eraseLocalData() }
        } message: {
            Text("This permanently removes the connection, settings and saved photo from this Mac. It can’t restore your photo or revoke Slack access. Use Disconnect first if possible.")
        }
        .alert("Disconnect from Slack?", isPresented: $model.confirmDisconnect) {
            Button("Cancel", role: .cancel) {}
            Button("Disconnect", role: .destructive) { model.disconnect() }
        } message: {
            Text("Now Playing will restore the profile changes it made and remove your Slack connection from this Mac.")
        }
        .alert("Restore the saved photo?", isPresented: $model.confirmRestore) {
            Button("Cancel", role: .cancel) {}
            Button("Restore Photo") { model.resolve(restore: true) }
        } message: {
            Text("This replaces your current Slack photo with the one saved before artwork sync.")
        }
    }

    private var recapStatus: String {
        if recaps.failure != nil || recaps.musicError != nil || recaps.renderError != nil { return "Needs attention" }
        if recaps.rendering { return "Preparing…" }
        if let latest = recaps.drafts.first(where: { !$0.preview }) { return "Review " + latest.recap.shortDate }
        return recaps.enabled ? "Tracking on" : "Set up"
    }

    private var welcome: some View {
        VStack(spacing: 0) {
            let compact = model.error != nil || model.notice != nil
            Sorbet(size: compact ? 182 : 228)
                .frame(height: compact ? 146 : 186)
            Text(model.reconnect ? "Reconnect Slack" : "Now Playing")
                .font(.system(size: 31, weight: .bold, design: .rounded)).padding(.top, 6)
            Text("Share Apple Music on Slack or create a daily listening recap on this Mac.")
                .font(.system(size: 16)).lineSpacing(3).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).frame(width: 300).fixedSize(horizontal: false, vertical: true)
                .padding(.top, 9)
        }
    }

    private var settings: some View {
        VStack(spacing: 0) {
            Sorbet(size: 116).frame(width: 130, height: 89)
            Text(model.started ? "Now Playing" : "What would you like to share?")
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .padding(.top, 7)
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("Connected to \(model.workspace ?? "Slack")").lineLimit(1)
            }.font(.system(size: 13)).foregroundStyle(.secondary).padding(.top, 5)
            VStack(spacing: 14) {
                row("music.note", "Song title", "Show in your Slack status", \.title)
                Divider()
                row("person.crop.square", "Album artwork", "Use as your Slack profile photo", \.art)
            }
            .padding(.vertical, 15).padding(.horizontal, 14)
            .background(.background.opacity(0.68), in: RoundedRectangle(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(.primary.opacity(0.09)))
            .padding(.top, 17)
            .disabled(model.busy || model.uncertain)
            if !model.uncertain && model.error == nil {
                if model.started {
                    if let song = model.song {
                        Text(song.title).font(.headline).lineLimit(1).padding(.top, 13)
                    }
                    Text(model.busy ? "Updating…" : model.note).font(.callout)
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .padding(.top, model.song == nil ? 16 : 3)
                } else {
                    Text(model.choices.art
                         ? "Your photo stays visible until this Mac restores it. Only share artwork you have permission to use."
                         : "Now Playing respects your existing Slack status and clears the song when playback stops.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 14)
                }
            }
        }
    }


    private func row(_ symbol: String, _ name: String, _ detail: String,
                     _ key: WritableKeyPath<Preferences, Bool>) -> some View {
        Toggle(isOn: Binding(get: { model.choices[keyPath: key] }, set: { value in
            var next = model.choices
            next[keyPath: key] = value
            if !model.started { model.choices = next }
            else if key == \.art && value { model.confirmArt = true }
            else { model.apply(next) }
        })) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 19, weight: .medium))
                    .frame(width: 25).foregroundStyle(appearance == .dark ? Color.pink : accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.system(size: 14, weight: .semibold))
                    Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        .toggleStyle(.switch)
    }

    @ViewBuilder private var actions: some View {
        if model.blocked {
            Button("Delete Local Slack Data…") { model.confirmErase = true }.disabled(!model.canErase)
            Button("Quit Now Playing") { NSApp.terminate(nil) }
        } else if signIn {
            Button {
                if model.waiting { model.cancel() } else { model.connect() }
            } label: {
                HStack(spacing: 8) {
                    if model.waiting || model.connecting { ProgressView().controlSize(.small) }
                    Text(model.waiting ? "Cancel Sign-In" : model.connecting ? "Connecting…" :
                            model.reconnect ? "Reconnect to Slack" : "Connect to Slack")
                    if !model.waiting && !model.connecting { Image(systemName: "arrow.up.right") }
                }
            }
            .buttonStyle(PrimaryStyle()).disabled(model.connecting || model.busy)
            if model.reconnect && model.canErase {
                Button("Delete Local Slack Data…") { model.confirmErase = true }.padding(.top, 6)
            }
            Label(model.waiting ? "Finish signing in with Slack in your browser." :
                    "Slack profile access only. You choose what to sync.",
                  systemImage: model.waiting ? "safari" : "lock")
                .font(.system(size: 12)).foregroundStyle(.secondary).padding(.top, 13)
        } else if model.uncertain {
            HStack {
                Button("Keep Current Photo") { model.resolve(restore: false) }
                Button("Restore Saved Photo…") { model.confirmRestore = true }
            }.disabled(model.busy)
        } else {
            if !model.started {
                Button("Start Syncing") { model.apply(model.choices) }
                    .buttonStyle(PrimaryStyle()).disabled(!model.choices.active || model.busy)
            }
            HStack {
                Button("Disconnect…") { model.confirmDisconnect = true }
                if model.started {
                    Spacer()
                    if model.error != nil {
                        Button("Retry") { model.refresh() }
                    } else {
                        Button("Quit Now Playing") { NSApp.terminate(nil) }
                    }
                }
            }
            .buttonStyle(.plain).foregroundStyle(.secondary).font(.system(size: 13, weight: .medium))
            .padding(.top, 11).disabled(model.busy)
            .alert("Use album art as your Slack photo?", isPresented: $model.confirmArt) {
                Button("Cancel", role: .cancel) {}
                Button("Enable Artwork") { var next = model.choices; next.art = true; model.apply(next) }
            } message: {
                Text("Your photo stays visible until this Mac restores it. Only share artwork you have permission to use.")
            }
        }
    }
}

private struct PrimaryStyle: ButtonStyle {
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity).frame(height: 46)
            .background(LinearGradient(colors: [Color(hex: 0x54214c), Color(hex: 0x371933)],
                                       startPoint: .top, endPoint: .bottom),
                        in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .shadow(color: Color.black.opacity(0.12), radius: 3, y: 2)
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
            .contentShape(Rectangle())
    }
}
