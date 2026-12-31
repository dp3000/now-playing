import SwiftUI
import UniformTypeIdentifiers

struct SinglePostReview: View {
    let draft: RecapDraft
    @ObservedObject var controller: RecapController
    @AppStorage("copyGraphicOnXShare") private var includeGraphic = false
    @AppStorage("recapDestination") private var destination: ShareDestination = .x
    @ViewState private var error: String?
    @ViewState private var feedback = ""
    @ViewState private var caption: String
    @ViewState private var confirmShare = false
    @ViewState private var generating = false
    @ViewState private var setupHelp = false

    init(draft: RecapDraft, controller: RecapController) {
        self.draft = draft
        self.controller = controller
        _caption = ViewState(initialValue: draft.recap.shareText)
    }

    private var recap: Recap { draft.recap }
    private var graphic: URL { draft.file(recap.summaryImage) }
    private var marked: Bool { controller.lastShare.map { $0 >= recap.shareBoundary } ?? false }
    private var empty: Bool { caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 22) {
                card.frame(maxWidth: .infinity)
                editor.frame(maxWidth: .infinity)
            }.padding(22).frame(maxWidth: 1080).frame(maxWidth: .infinity)
        }
        .alert("Listening Recap", isPresented: Binding(get: { error != nil }, set: { _ in error = nil })) {
            Button("OK") {}
        } message: { Text(error ?? "") }
        .alert("Mark this recap as shared?", isPresented: $confirmShare) {
            Button("Cancel", role: .cancel) {}
            Button("Mark as Shared") { controller.markShared(draft) }
        } message: {
            Text("This sets Since last share for all destinations to the last play on this card. It won’t publish anything.")
        }
        .task(id: generating) {
            guard generating else { return }
            defer { generating = false }
            do {
                let suggestion = try await LocalCaption.generate(for: recap)
                try Task.checkCancellation()
                caption = suggestion
                feedback = "Local draft ready. Check it before sharing."
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text(recap.shortDate).font(.system(size: 18, weight: .bold, design: .rounded))
                Spacer()
                Button("Export…") { export() }
                    .help("Save the card, edited caption and complete listening history for this period.")
            }
            if let image = NSImage(contentsOf: graphic) {
                Image(nsImage: image).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .shadow(color: .black.opacity(0.08), radius: 6, y: 3)
                    .accessibilityLabel(recap.summaryImage.description)
                    .onTapGesture { NSWorkspace.shared.open(graphic) }
                    .onDrag { NSItemProvider(object: graphic as NSURL) }
                    .help("Click for full size or drag to attach")
            } else {
                Text("Graphic unavailable. You can still share the text.").foregroundStyle(.secondary)
            }
            HStack {
                Button("Save PNG…") { saveCard() }
                Button("Copy graphic") { copyGraphic() }
                Button("Copy alt text") { copy(recap.summaryImage.description, "Description copied") }
            }.controlSize(.small)
            Button(marked ? "✓ Included in last share" : "Mark as shared…") { confirmShare = true }
                .disabled(marked).help("Use after posting to start a new listening period.")
            if !feedback.isEmpty { Text(feedback).font(.callout).foregroundStyle(.secondary) }
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Share to", selection: $destination) {
                ForEach(ShareDestination.allCases) { Text($0.rawValue).tag($0) }
            }
            TextEditor(text: $caption).font(.system(size: 14))
                .scrollContentBackground(.hidden).padding(8).frame(height: 140)
                .background(.background, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.1)))
                .disabled(generating).accessibilityLabel("Editable post caption")
            HStack {
                Button("Copy text") { copy(caption, "Caption copied") }.disabled(empty)
                Button("Reset") { caption = recap.shareText }.disabled(generating)
                Spacer()
                Button(generating ? "Cancel" : "Draft locally") {
                    if generating { generating = false }
                    else if LocalCaption.isAvailable { generating = true }
                    else { setupHelp = true }
                }
                .popover(isPresented: $setupHelp) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Optional local writing model").font(.headline)
                        Text("Install the Apple silicon add-on from the project folder to try alternate captions. The regular summary works without a model.")
                        Text("./inference/setup.sh").font(.body.monospaced()).textSelection(.enabled)
                    }.frame(width: 260).padding()
                }
            }.controlSize(.small)
            if destination == .x {
                Toggle("Copy graphic when opening X", isOn: $includeGraphic).toggleStyle(.checkbox)
                if includeGraphic { Text("Paste with ⌘V to attach it.").font(.caption) }
            }
            Text(destination.hint).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if destination == .system {
                ShareLink(item: graphic, message: Text(caption), preview: SharePreview(recap.shortDate))
            } else {
                Button(action: share) { Label(destination.action, systemImage: "arrow.up.right") }
                    .buttonStyle(.borderedProminent).disabled(empty || generating)
            }
        }.onChange(of: destination) { _ in feedback = "" }
    }

    @discardableResult private func copy(_ value: String, _ message: String) -> Bool {
        NSPasteboard.general.clearContents()
        let copied = NSPasteboard.general.setString(value, forType: .string)
        feedback = copied ? message : "Couldn’t copy text"
        return copied
    }

    private func copyGraphic() {
        feedback = draft.copySummaryGraphic(to: .general) ? "Graphic copied" : "Couldn’t copy the graphic."
    }

    private func share() {
        feedback = ""
        if destination == .x {
            do {
                let copied = try draft.openInX(caption: caption, copyGraphic: includeGraphic,
                                               pasteboard: .general, open: NSWorkspace.shared.open)
                if includeGraphic { feedback = copied ? "Graphic copied" : "Couldn’t copy the graphic. Text sent to X." }
            } catch { self.error = error.localizedDescription }
        } else if let url = destination.url(caption: caption), copy(caption, "Caption copied") {
            if !NSWorkspace.shared.open(url) { error = "Couldn’t open \(destination.rawValue). The caption is on your clipboard." }
        }
    }

    private func saveCard() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Now Playing \(recap.day).png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try Data(contentsOf: graphic).write(to: url, options: .atomic) }
        catch { self.error = error.localizedDescription }
    }

    private func export() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Recap"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        do { NSWorkspace.shared.open(try draft.exportPost(to: folder, caption: caption)) }
        catch { self.error = error.localizedDescription }
    }
}
