import SwiftUI

struct LocalAIView: View {
    let recap: Recap
    @ViewState private var task: Task<Void, Never>?
    @ViewState private var requestID: UUID?
    @ViewState private var mode: LocalAI.Mode = .summary
    @ViewState private var result = ""
    @ViewState private var error: String?
    @ViewState private var copied = false

    var body: some View {
        if LocalAI.available {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label("Local AI · Experimental", systemImage: "sparkles")
                        .font(.headline)
                    Spacer()
                    if task != nil {
                        ProgressView().controlSize(.small)
                        Button("Cancel") { cancel() }
                    }
                }
                Text("Uses only the recorded track titles, artists and play counts. It doesn't listen to audio. Review for accuracy before sharing.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Summarize tracks") { generate(.summary) }
                    Button("Draft tweet") { generate(.tweet) }
                }.disabled(task != nil)
                if !result.isEmpty {
                    Text(mode == .summary ? "Track summary" : "Tweet draft")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: result)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button(copied ? "Copied" : "Copy draft") {
                            NSPasteboard.general.clearContents()
                            copied = NSPasteboard.general.setString(result, forType: .string)
                        }
                        Spacer()
                        if mode == .tweet {
                            Text("\(result.unicodeScalars.reduce(0) { $0 + ($1.isASCII ? 1 : 2) })/280")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if let error {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.top, 8)
            .onDisappear { cancel() }
        }
    }

    private func cancel() {
        task?.cancel()
        task = nil
        requestID = nil
    }

    private func generate(_ next: LocalAI.Mode) {
        cancel()
        let id = UUID()
        requestID = id
        mode = next
        error = nil
        result = ""
        copied = false
        task = Task { @MainActor in
            do {
                let text = try await LocalAI.generate(recap, mode: next)
                guard requestID == id, !Task.isCancelled else { return }
                result = text
            } catch {
                guard requestID == id, !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            if requestID == id {
                task = nil
                requestID = nil
            }
        }
    }
}
