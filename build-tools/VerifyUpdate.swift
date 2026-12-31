import CryptoKit
import Foundation

// Check exactly the public key and identity an existing installation will use.
// Never consult the release signing key or require it on a verification machine.
struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

func require(_ assertion: Bool, _ message: String) throws {
    if !assertion { throw Failure(message) }
}

func info(_ app: URL) throws -> [String: Any] {
    let bytes = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
    guard let values = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any]
    else { throw Failure("Unable to read app metadata") }
    return values
}

func field(_ key: String, _ info: [String: Any]) throws -> String {
    guard let value = info[key] as? String, !value.isEmpty else { throw Failure("Missing \(key)") }
    return value
}

func decode(_ string: String) throws -> Data {
    guard let bytes = Data(base64Encoded: string) else { throw Failure("Invalid signature encoding") }
    return bytes
}

let folder = URL(fileURLWithPath: "dist", isDirectory: true)
let old = try info(URL(fileURLWithPath: CommandLine.arguments[1]))
let new = try info(folder.appendingPathComponent("Now Playing.app"))
for key in ["SUPublicEDKey", "CFBundleIdentifier", "SUFeedURL"] {
    try require(field(key, old) == field(key, new), "Changed \(key)")
}
for key in ["SUVerifyUpdateBeforeExtraction", "SURequireSignedFeed", "SURequireFeedBundleIdentifier"] {
    try require(new[key] as? Bool == true, "Missing \(key)")
}
let version = try field("CFBundleShortVersionString", new)
let build = try field("CFBundleVersion", new)
try require(Int(build) ?? 0 > (Int(try field("CFBundleVersion", old)) ?? Int.max), "Build must increase")
let trustedKey = try Curve25519.Signing.PublicKey(rawRepresentation: decode(field("SUPublicEDKey", old)))
let feed = try Data(contentsOf: folder.appendingPathComponent("appcast.xml"))
let archive = try Data(contentsOf: folder.appendingPathComponent("Now-Playing.zip"))
let pieces = String(decoding: feed, as: UTF8.self).components(separatedBy: "<!-- sparkle-signatures:")
try require(pieces.count == 2, "Missing or ambiguous appcast signature")
let signed = Data(pieces[0].utf8)
let fields = pieces[1].split(separator: "\n")
guard fields.count == 3, fields[0].hasPrefix("edSignature: "), fields[1].hasPrefix("length: "),
      fields[2] == "-->", let signature = fields[0].split(separator: " ").last,
      let count = fields[1].split(separator: " ").last, Int(count) == signed.count
else { throw Failure("Malformed Sparkle signature block") }
try require(trustedKey.isValidSignature(decode(String(signature)), for: signed), "Invalid appcast signature")
let document = try XMLDocument(data: signed, options: [.nodeLoadExternalEntitiesNever])
func read(_ path: String) throws -> String {
    let nodes = try document.nodes(forXPath: path)
    guard nodes.count == 1, let value = nodes.first?.stringValue else { throw Failure("Missing or ambiguous \(path)") }
    return value
}
try require(read("/rss/channel/sparkle:bundleIdentifier") == field("CFBundleIdentifier", old), "Incorrect identity")
try require(read("//item/sparkle:version") == build && read("//item/sparkle:shortVersionString") == version, "Incorrect version")
try require(read("//item/sparkle:minimumSystemVersion") == field("LSMinimumSystemVersion", new), "Incorrect macOS minimum")
let releases = "https://github.com/dp3000/now-playing/releases"
try require(read("//enclosure/@url") == "\(releases)/download/v\(version)/Now-Playing.zip", "Incorrect update URL")
try require(read("//item/sparkle:fullReleaseNotesLink") == "\(releases)/tag/v\(version)", "Incorrect release notes URL")
try require(Int(read("//enclosure/@length")) == archive.count, "Incorrect ZIP length")
try require(trustedKey.isValidSignature(decode(read("//enclosure/@sparkle:edSignature")), for: archive), "Invalid ZIP signature")
print("Verified signed feed and ZIP against \(try field("CFBundleShortVersionString", old)) → \(version) (\(build))")
