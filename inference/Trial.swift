import Foundation

@main
enum Trial {
    static func main() async throws {
        let root = URL(fileURLWithPath: ".build/inference/smol-135m-v1", isDirectory: true)
        let track = Listen(day: "2026-06-10", hour: 12, title: "Night Lights", artist: "Moth Arcade", seconds: 180)
        var episode = Listen(day: track.day, hour: 17, title: "Exploring Architecture",
                             artist: "Apple Podcasts", seconds: 2100)
        episode.source = Podcasts.id
        let artists = ["Jade River", "Solar Tape", "Fern", "Cedar Lane", "Echo Shore"]
        let mix = artists.map { Listen(day: track.day, hour: 13, title: "Song by " + $0, artist: $0, seconds: 210) }
        let fixtures = [Recap(Array(repeating: track, count: 6) + mix)!, Recap(mix)!, Recap([episode])!, Recap([track])!]
        let question = LocalCaption.Question(fixtures[0])
        precondition(!question.prompt.contains(track.title) && !question.prompt.contains(track.artist))
        for invalid in [" ", "your favorite song", "hear @someone?", "visit example.com?", "you want 8?",
                        "yes?\nanother line?", String(repeating: "x", count: 91) + "?"] {
            precondition((try? question.finish(invalid)) == nil)
        }
        let tail = try question.finish(" you're bored?")
        precondition(tail == "What song do you put on repeat when you're bored?")
        do {
            _ = try await LocalCaption.generate(for: fixtures[0], in: URL(fileURLWithPath: "inference"))
            fatalError("Unexpected runtime accepted")
        } catch {}
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await LocalCaption.generate(for: fixtures[0], in: root)
        }
        do {
            _ = try await cancelled.value
            fatalError("Cancelled request completed")
        } catch is CancellationError {}
        print("Prompt, output, package and cancellation checks passed")
        guard CommandLine.arguments.contains("--benchmark") else { return }

        var elapsed = [Double]()
        var successes = 0
        for seed: UInt32 in [42, 500, 7] {
            for recap in fixtures {
                let start = ProcessInfo.processInfo.systemUptime
                let result: String?
                do {
                    result = try await LocalCaption.generate(for: recap, in: root, seed: seed)
                } catch {
                    print("Seed \(seed) · \(recap.playCount) · \(error.localizedDescription)")
                    result = nil
                }
                let duration = ProcessInfo.processInfo.systemUptime - start
                elapsed.append(duration)
                guard let result else { continue }
                successes += 1
                precondition(result.contains(recap.playCount) && result.contains(recap.duration))
                precondition(result.unicodeScalars.reduce(0) { $0 + ($1.isASCII ? 1 : 2) } <= 280)
                print(String(format: "Seed %d · %.3f seconds\n%@\n", seed, duration, result))
            }
        }
        print("\(successes)/\(elapsed.count) accepted")
        guard successes > 0 else {
            print("No usable output. Run ./inference/setup.sh --trial.")
            exit(1)
        }
        let sorted = elapsed.sorted()
        let median = (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
        print(String(format: "Min %.3f / median %.3f / max %.3f seconds", sorted.first!, median, sorted.last!))
        for (name, pid) in [("Host harness", RUSAGE_SELF), ("Child", RUSAGE_CHILDREN)] {
            var info = rusage()
            precondition(getrusage(pid, &info) == 0)
            print(String(format: "%@ peak RSS %.1f MiB", name, Double(info.ru_maxrss) / 1048576))
        }
    }
}
