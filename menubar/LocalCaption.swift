import CryptoKit
import Foundation

/// Optional, one-shot completion. The model writes the end of a question.
/// Only the app handles titles, artist names, counts and sharing destinations.
enum LocalCaption {
    static let directory: URL = {
        let package = "Captions/smol-135m-v1"
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent(package),
           FileManager.default.fileExists(atPath: bundled.path) { return bundled }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/io.github.dp3000.nowplaying/" + package)
    }()

    static var isAvailable: Bool {
        #if arch(arm64)
        if #available(macOS 13.3, *) {
            return FileManager.default.isExecutableFile(atPath: directory.appendingPathComponent("llama-completion").path)
                && FileManager.default.isReadableFile(atPath: directory.appendingPathComponent("model.gguf").path)
        }
        #endif
        return false
    }

    struct Question {
        let topic: String
        let start: String

        init(_ recap: Recap) {
            if recap.includesPodcasts {
                topic = "podcasts"
                start = "What podcast do you listen to when"
            } else if recap.repeats > 1 {
                topic = "repeat listening"
                start = "What song do you put on repeat when"
            } else if recap.artists > 2 {
                topic = "discovering artists"
                start = "Whose music would you recommend to someone who"
            } else {
                topic = "a first song"
                start = "What song would you play to start a"
            }
        }

        var prompt: String {
            """
            <|im_start|>system
            Write one short, playful question for listeners.<|im_end|>
            <|im_start|>user
            Ask about \(topic).<|im_end|>
            <|im_start|>assistant
            \(start)

            """
        }

        func finish(_ raw: String) throws -> String {
            var tail = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let marker = " [end of text]"
            if tail.hasSuffix(marker) { tail.removeLast(marker.count) }
            let text = start + " " + tail
            guard text.count <= 90,
                  tail.range(of: #"^[a-z]+(?:[' -][a-z]+)*\?$"#, options: .regularExpression) != nil else {
                throw Problem("The model didn’t finish a short question. Try again or use the original summary.")
            }
            return text
        }
    }

    // The package lives outside the signed app. Pin the executable, each library
    // and the weights together. Hash in chunks to avoid a model-sized allocation.
    private static func verify(_ folder: URL) throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        var package = SHA256()
        for name in files where !["LICENSE", "Apache-2.0.txt", ".DS_Store"].contains(name) {
            let url = folder.appendingPathComponent(name)
            let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard attributes.isRegularFile == true, attributes.isSymbolicLink == false else { throw invalid }
            let input = try FileHandle(forReadingFrom: url)
            defer { try? input.close() }
            var hash = SHA256()
            while true {
                try Task.checkCancellation()
                let more = try autoreleasepool {
                    guard let data = try input.read(upToCount: 512 * 1024) else { return false }
                    hash.update(data: data)
                    return true
                }
                if !more { break }
            }
            package.update(data: Data(name.utf8))
            package.update(data: Data(hash.finalize()))
        }
        let checksum = package.finalize().map { String(format: "%02x", $0) }.joined()
        guard checksum == "2aa7c4e5b48b9e466113a94225b967758edf2ed01e3ee9d6a99cc3635bf5c2e9" else { throw invalid }
    }

    private static let invalid = Problem("Couldn’t verify the local model. Reinstall the optional caption package.")

    static func generate(for recap: Recap, in folder: URL = directory, seed: UInt32 = .random(in: 0..<UInt32.max)) async throws -> String {
        try Task.checkCancellation()
        try verify(folder)
        let question = Question(recap)
        let child = Process()
        child.executableURL = folder.appendingPathComponent("llama-completion")
        child.currentDirectoryURL = folder
        child.environment = ["LC_ALL": "C"]
        child.arguments = [
            "--offline", "-m", "model.gguf", "-ngl", "0", "--device", "none", "--no-op-offload",
            "--no-kv-offload", "--no-display-prompt", "--no-warmup", "-c", "512", "-b", "128",
            "-t", "4", "-n", "24", "--seed", String(seed), "--temp", "0.8", "-no-cnv",
            "-f", "/dev/stdin", "--grammar", #"root ::= " " [a-z] [a-z '-]+ "?""#
        ]
        // The prompt is a few hundred bytes, entirely chosen by the app. Keep it
        // off the command line. The 24-token response fits in a pipe as well.
        let input = Pipe(), output = Pipe()
        try input.fileHandleForWriting.write(contentsOf: Data(question.prompt.utf8))
        try input.fileHandleForWriting.close()
        child.standardInput = input.fileHandleForReading
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        child.qualityOfService = .utility
        try Task.checkCancellation()
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        let deadline = ContinuousClock.now + .seconds(12)
        while child.isRunning {
            guard ContinuousClock.now < deadline else { throw Problem("Local drafting timed out. Try again later.") }
            try await Task.sleep(for: .milliseconds(25))
        }
        try Task.checkCancellation()
        guard child.terminationStatus == 0, let data = try output.fileHandleForReading.readToEnd(),
              let result = String(data: data, encoding: .utf8) else {
            throw Problem("The local model couldn’t generate a draft. Try again or use the original summary.")
        }
        return recap.shareText(question: try question.finish(result))
    }
}
