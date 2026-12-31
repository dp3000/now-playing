import SwiftUI

struct SinglePostReview: View {
    let draft: RecapDraft
    @AppStorage("copyGraphicOnXShare") private var includeGraphic = false
    @ViewState private var error: String?
    @ViewState private var feedback = ""

    private var recap: Recap { draft.recap }
    private var graphic: URL { draft.file(recap.summaryImage) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Post preview").font(.system(size: 16, weight: .bold, design: .rounded))
                        Spacer()
                        Button("Copy text") { copy(recap.shareText, "Text copied") }
                        Button("Copy graphic") { copyGraphic() }
                    }.controlSize(.small)
                    Text(verbatim: recap.shareText).textSelection(.enabled)
                        .font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
                    LocalAIView(recap: recap)
                    if let image = NSImage(contentsOf: graphic) {
                        Image(nsImage: image).resizable().scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: 330)
                            .accessibilityLabel(recap.summaryImage.description)
                            .onTapGesture { NSWorkspace.shared.open(graphic) }
                            .onDrag { NSItemProvider(object: graphic as NSURL) }
                            .help("Click to view full size or drag into X")
                            .contextMenu {
                                Button("Copy graphic") { copyGraphic() }
                                Button("Copy image description") {
                                    copy(recap.summaryImage.description, "Description copied")
                                }
                            }
                    } else {
                        Text("Graphic unavailable. You can still share the text and website link.")
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(16).background(.background, in: RoundedRectangle(cornerRadius: 17))
                .padding(.horizontal, 20).padding(.vertical, 8)
                .frame(maxWidth: 720).frame(maxWidth: .infinity)
            }
            Divider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Copy graphic when opening X", isOn: $includeGraphic).toggleStyle(.checkbox)
                    Text(feedback.isEmpty
                         ? (includeGraphic ? "Paste with ⌘V in X to attach the graphic." : "Review the text and link in X before posting.")
                         : feedback)
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Export…") { export() }
                Button(action: openX) { Label("Open in X", systemImage: "arrow.up.right") }
                    .buttonStyle(.borderedProminent)
                    .help("Open the prefilled composer in your browser. Nothing is posted automatically.")
            }.padding(.horizontal, 20).padding(.vertical, 12)
        }
        .alert("Daily Recap", isPresented: Binding(get: { error != nil }, set: { _ in error = nil })) {
            Button("OK") {}
        } message: { Text(error ?? "") }
    }

    private func copy(_ value: String, _ message: String) {
        NSPasteboard.general.clearContents()
        feedback = NSPasteboard.general.setString(value, forType: .string) ? message : "Couldn’t copy text"
    }

    private func copyGraphic() {
        feedback = draft.copySummaryGraphic(to: .general) ? "Graphic copied. Paste with ⌘V in X." : "Couldn’t copy the graphic."
    }

    private func openX() {
        feedback = ""
        do {
            let copied = try draft.openInX(copyGraphic: includeGraphic, pasteboard: .general, open: NSWorkspace.shared.open)
            if includeGraphic {
                feedback = copied ? "Graphic copied. Paste with ⌘V in X." : "Couldn’t copy the graphic. Text and link sent to X."
            }
        } catch { self.error = error.localizedDescription }
    }

    private func export() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Recap"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        do { NSWorkspace.shared.open(try draft.exportPost(to: folder)) }
        catch { self.error = error.localizedDescription }
    }
}
