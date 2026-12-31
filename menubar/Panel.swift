import SwiftUI

struct Panel: View {
    @ObservedObject var model: Model
    @ObservedObject var recaps: RecapController
    let showRecap: () -> Void
    @Environment(\.colorScheme) private var appearance

    private let accent = Color(hex: 0xb42551)
    private var signIn: Bool { model.workspace == nil || model.reconnect }
    @ObservedObject private var sources = PlaybackSources.shared
    @ViewState private var slack = false
    private var highlight: Color { appearance == .dark ? .pink : accent }

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                Sorbet(size: 68)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Now Playing").font(.system(size: 25, weight: .bold, design: .rounded))
                    if let song = model.song {
                        Text(song.title + " · " + song.artist).lineLimit(1)
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        Text(recaps.enabled ? "\(recaps.todayCount) " + (recaps.todayCount == 1 ? "play" : "plays") + " today" : "Listening history is off")
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            Picker("Settings", selection: $slack) {
                Text("Sources").tag(false)
                Text(model.error != nil ? "Slack •" : "Slack").tag(true)
            }.labelsHidden().pickerStyle(.segmented)
            ScrollView {
                if slack {
                    VStack(spacing: 12) {
                        if signIn { welcome } else { settings }
                        if let message = model.error ?? model.notice {
                            Text(message).foregroundStyle(.secondary).font(.callout)
                                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        }
                        actions
                    }.padding(.horizontal, 4).padding(.bottom, 8)
                } else { sourceList }
            }
            Button(action: showRecap) {
                HStack(spacing: 12) {
                    Image(systemName: "opticaldisc").font(.title)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Listening Recap").fontWeight(.semibold)
                        Text("Choose a period, edit and share").font(.caption).opacity(0.85)
                    }
                    Spacer()
                    Text(recapStatus).font(.callout)
                    Image(systemName: "chevron.right")
                }
                .padding(.horizontal, 15).contentShape(Rectangle())
            }.buttonStyle(PrimaryStyle())
        }
        .padding(.horizontal, 24).padding(.top, 34).padding(.bottom, 22)
        .frame(width: 432, height: 575)
        .background {
            let dark = appearance == .dark
            (dark ? Color(hex: 0x211b25) : Color(hex: 0xfdfcff))
                .overlay(RadialGradient(colors: [Color(hex: 0xa18bff).opacity(dark ? 0.21 : 0.17), .clear],
                                        center: .init(x: 0.25, y: 0), startRadius: 8, endRadius: 280))
        }
        .tint(highlight)
        .onAppear { if model.error != nil || model.workspace != nil { slack = true } }
        .onChange(of: model.error) { if $0 != nil { slack = true } }
        .onChange(of: model.uncertain) { if $0 { slack = true } }
        .onChange(of: model.workspace) { _ in slack = true }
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

    private var sourceList: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Choose players for recaps and Slack. If several play at once, the first active player below wins.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                ForEach(sources.all) { source in
                    if source.id != sources.all.first?.id { Divider() }
                    HStack(spacing: 11) {
                        Image(systemName: source.symbol).font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(highlight).frame(width: 35, height: 35)
                            .background(highlight.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(source.name).font(.system(size: 14, weight: .semibold))
                            if let url = source.settingsURL {
                                Link(source.detail + " ↗", destination: url)
                                    .help("Open permission settings").font(.caption)
                            } else { Text(source.detail).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        Toggle(source.name, isOn: Binding(get: { sources.enabled.contains(source.id) },
                            set: { sources.setEnabled($0, for: source.id) })).labelsHidden().toggleStyle(.switch)
                    }.padding(.vertical, 12)
                }
            }
            .padding(.horizontal, 14)
            .background(.background.opacity(0.75), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.09)))
            Text(sources.enabled.isEmpty ? "Select a player to resume tracking or sync." :
                 model.started && model.choices.active ? "Slack sync is on. New sources can change your profile. With artwork on, Apple may receive episode titles." :
                 "Choose what goes on your profile in Slack. Turn on history in Listening Recap.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(.horizontal, 2)
    }

    private var welcome: some View {
        VStack(spacing: 10) {
            Text(model.reconnect ? "Reconnect Slack" : "Share what’s playing")
                .font(.system(size: 21, weight: .bold, design: .rounded))
            Text("Connect one workspace to show the title, artwork or both on your profile. Your existing status takes priority.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }.padding(.vertical, 10)
    }

    private var settings: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("Connected to \(model.workspace ?? "Slack")").lineLimit(1)
            }.font(.system(size: 13)).foregroundStyle(.secondary).padding(.top, 5)
            VStack(spacing: 14) {
                row("music.note", "Track title", "Show in your Slack status", \.title)
                Divider()
                row("person.crop.square", "Cover artwork", "Use as your Slack profile photo", \.art)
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
                         ? "Your photo stays visible until this Mac restores it. Apple may receive song or episode titles for cover searches. Share only artwork you can use."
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
            .alert("Use cover art as your Slack photo?", isPresented: $model.confirmArt) {
                Button("Cancel", role: .cancel) {}
                Button("Enable Artwork") { var next = model.choices; next.art = true; model.apply(next) }
            } message: {
                Text("Your photo stays visible until this Mac restores it. Apple may receive song or episode titles for cover searches. Share only artwork you can use.")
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
            .frame(maxWidth: .infinity).frame(height: 56)
            .background(LinearGradient(colors: [Color(hex: 0x54214c), Color(hex: 0x371933)],
                                       startPoint: .top, endPoint: .bottom),
                        in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .shadow(color: Color.black.opacity(0.12), radius: 3, y: 2)
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
            .contentShape(Rectangle())
    }
}
