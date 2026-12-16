import CryptoKit
import Foundation
import SwiftUI

struct AppRelease: Decodable, Sendable {
    struct Asset: Decodable, Sendable {
        let name: String
        let size: Int
        let digest: String?
    }

    let tag_name: String
    let prerelease: Bool
    let draft: Bool
    let assets: [Asset]

    static let repository = "ShadowfetchStudio/streamshadows"
    static let latestURL = URL(string: "https://github.com/\(repository)/releases/latest")!
    var version: String { String(tag_name.dropFirst()) }
    var archive: String { "StreamShadows-\(version)-mac-arm64.zip" }

    static func components(_ string: String) -> [Int]? {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        let values = parts.compactMap { Int($0) }
        guard parts.count == 3, values.count == 3, values.allSatisfy({ $0 >= 0 }),
              values.map(String.init).joined(separator: ".") == string else { return nil }
        return values
    }

    func isNewer(than current: String) -> Bool {
        guard tag_name.first == "v", !draft, !prerelease, let next = Self.components(version),
              let installed = Self.components(current) else { return false }
        return installed.lexicographicallyPrecedes(next)
    }

    static func latest() async throws -> AppRelease {
        let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
        let bytes = try await request(url, limit: 2_000_000)
        return try JSONDecoder().decode(Self.self, from: bytes)
    }

    private static func request(_ url: URL, limit: Int) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        request.setValue("StreamShadows-macOS", forHTTPHeaderField: "User-Agent")
        // Do not load cookies, send account credentials or fill the user's
        // on-disk URL cache with a release archive. Enforce the size while reading.
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https",
              response.expectedContentLength <= Int64(limit) else { throw UpdateIssue.download }
        return try await collect(bytes, limit: limit)
    }

    /// Read in 64 KiB chunks instead of appending one byte at a time, and stop
    /// as soon as the body exceeds `limit`.
    static func collect<S: AsyncSequence>(_ bytes: S, limit: Int) async throws -> Data where S.Element == UInt8 {
        var data = Data()
        data.reserveCapacity(min(limit, 4_000_000))
        var chunk = [UInt8]()
        chunk.reserveCapacity(65_536)
        for try await byte in bytes {
            chunk.append(byte)
            if chunk.count == 65_536 {
                guard data.count + chunk.count <= limit else { throw UpdateIssue.download }
                data.append(contentsOf: chunk)
                chunk.removeAll(keepingCapacity: true)
            }
        }
        guard data.count + chunk.count <= limit else { throw UpdateIssue.download }
        data.append(contentsOf: chunk)
        return data
    }

    func verify(_ data: Data, checksum: Data) throws {
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let line = String(decoding: checksum, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let asset = assets.first(where: { $0.name == archive }),
              asset.size == data.count, asset.digest == "sha256:\(hash)",
              line == "\(hash)  \(archive)" else { throw UpdateIssue.invalid }
    }

    func stage(for current: URL, installed: String) async throws -> StagedUpdate {
        guard isNewer(than: installed), let asset = assets.first(where: { $0.name == archive }),
              asset.size > 0, asset.size <= 100_000_000, assets.contains(where: { $0.name == archive + ".sha256" })
        else { throw UpdateIssue.invalid }
        let download = "https://github.com/\(Self.repository)/releases/download/\(tag_name)/\(archive)"
        guard let url = URL(string: download) else { throw UpdateIssue.invalid }
        let checksum = try await Self.request(url.appendingPathExtension("sha256"), limit: 512)
        let data = try await Self.request(url, limit: asset.size)
        try verify(data, checksum: checksum)
        return try StagedUpdate.extract(data, for: current, version: version)
    }
}

enum UpdateIssue: LocalizedError {
    case invalid, download, installation
    var errorDescription: String? {
        switch self {
        case .invalid: "Could not verify this update. The current app was left in place."
        case .download: "Could not download the release from GitHub."
        case .installation: "Could not replace this app. Download the signed ZIP from the release page and update manually."
        }
    }
}

struct StagedUpdate: Sendable {
    let folder: URL
    let version: String
    var app: URL { folder.appendingPathComponent("StreamShadows.app") }

    static func validate(_ url: URL, version: String) throws {
        // Pin both identity and team. The digest alone only verifies transport.
        let requirement = #"anchor apple generic and certificate leaf[subject.OU] = "MJ53Q33F9P" and identifier "com.shadowfetch.streamshadows""#
        guard (try url.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else { throw UpdateIssue.invalid }
        try MediaCommand.run("/usr/bin/codesign", ["--verify", "--strict", "--deep", "-R=" + requirement, url.path], timeout: 30)
        let plist = try Data(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
        guard let info = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
              info["CFBundleShortVersionString"] as? String == version,
              info["CFBundleExecutable"] as? String == "StreamShadows",
              info["CFBundleIdentifier"] as? String == "com.shadowfetch.streamshadows" else { throw UpdateIssue.invalid }
    }

    static func extract(_ bytes: Data, for current: URL, version: String) throws -> Self {
        // Stage privately beside the app. A replacement stays on the same volume
        // and a read-only or translocated install fails before announcing success.
        let folder = current.deletingLastPathComponent().appendingPathComponent(".StreamShadows-update-\(UUID())", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { throw UpdateIssue.installation }
        let result = Self(folder: folder, version: version)
        do {
            let zip = folder.appendingPathComponent("update.zip")
            try bytes.write(to: zip, options: .withoutOverwriting)
            try MediaCommand.run("/usr/bin/ditto", ["-x", "-k", zip.path, folder.path], timeout: 60)
            try validate(result.app, version: version)
            return result
        } catch {
            result.discard()
            throw UpdateIssue.invalid
        }
    }

    func discard() { try? FileManager.default.removeItem(at: folder) }

    static let folderPrefix = ".StreamShadows-update-"

    /// Remove staging folders left by a crash between download and quit. Only
    /// folders named by `extract` (prefix plus a UUID) that hold nothing but the
    /// downloaded archive and the app are removed; anything else is left alone.
    @discardableResult
    static func removeOrphans(besides app: URL, keeping active: URL? = nil) -> [URL] {
        let manager = FileManager.default
        let parent = app.deletingLastPathComponent()
        guard let items = try? manager.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        else { return [] }
        var removed: [URL] = []
        for item in items {
            let name = item.lastPathComponent
            guard name.hasPrefix(folderPrefix), UUID(uuidString: String(name.dropFirst(folderPrefix.count))) != nil,
                  name != active?.lastPathComponent,
                  let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true, values.isSymbolicLink != true,
                  let contents = try? manager.contentsOfDirectory(atPath: item.path),
                  Set(contents).isSubset(of: ["update.zip", "StreamShadows.app", "__MACOSX"]) else { continue }
            if (try? manager.removeItem(at: item)) != nil { removed.append(item) }
        }
        return removed
    }

    func install(over current: URL, installed: String) throws {
        guard current.pathExtension == "app",
              let old = AppRelease.components(installed), let next = AppRelease.components(version),
              old.lexicographicallyPrecedes(next) else { throw UpdateIssue.invalid }
        try Self.validate(current, version: installed)
        try Self.validate(app, version: version)
        let backup = ".StreamShadows-\(installed)-\(UUID().uuidString).app"
        _ = try FileManager.default.replaceItemAt(current, withItemAt: app, backupItemName: backup,
                                                options: [.usingNewMetadataOnly, .withoutDeletingBackupItem])
    }
}

@MainActor
final class ReleaseUpdater: ObservableObject {
    static let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development"
    @Published private(set) var status = ""
    @Published private(set) var available: AppRelease?
    @Published private(set) var staged: StagedUpdate?
    @Published private(set) var busy = false
    @Published var automatic: Bool { didSet { defaults.set(automatic, forKey: "automaticUpdates") } }
    private let defaults: UserDefaults
    private var closing = false

    init(defaults: UserDefaults) {
        self.defaults = defaults
        automatic = defaults.bool(forKey: "automaticUpdates")
    }

    /// Clean up after an earlier crash. Runs off the main actor and only for an installed app bundle.
    func removeOrphanedStaging() async {
        let app = Bundle.main.bundleURL
        guard app.pathExtension == "app", staged == nil, !busy else { return }
        busy = true
        _ = await Task.detached(priority: .utility) { StagedUpdate.removeOrphans(besides: app) }.value
        busy = false
    }

    func check(onLaunch: Bool = false) async {
        if onLaunch { await removeOrphanedStaging() }
        guard !closing, !busy, staged == nil, !onLaunch || automatic else { return }
        busy = true
        available = nil
        status = "Checking GitHub…"
        do {
            let latest = try await AppRelease.latest()
            if latest.isNewer(than: Self.current) {
                available = latest
                status = "Version \(latest.version) is available."
            } else {
                available = nil
                status = "No newer stable release found."
            }
        } catch { status = "Could not check GitHub. \(error.localizedDescription)" }
        busy = false
        if automatic && available != nil && !closing { await prepare() }
    }

    func prepare() async {
        guard !closing, !busy, let available, staged == nil else { return }
        busy = true
        defer { busy = false }
        status = "Downloading and verifying \(available.version)…"
        do {
            let candidate = try await available.stage(for: Bundle.main.bundleURL, installed: Self.current)
            if closing { candidate.discard(); return }
            staged = candidate
            status = "Verified \(candidate.version). It will install when you quit."
        } catch { status = error.localizedDescription }
    }

    func cancel() {
        staged?.discard()
        staged = nil
        status = "Installation canceled."
    }

    func finishOnQuit() async {
        closing = true
        guard let staged else { return }
        let current = Bundle.main.bundleURL
        let version = Self.current
        do {
            try await Task.detached {
                try staged.install(over: current, installed: version)
            }.value
            staged.discard()
        } catch {
            staged.discard()
            let alert = NSAlert()
            alert.messageText = "Update could not be installed"
            alert.informativeText = UpdateIssue.installation.localizedDescription
            alert.runModal()
        }
    }
}

struct UpdateSettings: View {
    @ObservedObject var updater: ReleaseUpdater
    var body: some View {
        Form {
            Section("StreamShadows \(ReleaseUpdater.current)") {
                Toggle("Automatically update on quit", isOn: $updater.automatic)
                    .disabled(updater.busy)
                Text("On launch, check GitHub for a stable Apple silicon release. Verify its checksum and signing team before installing at the next quit. A backup of the previous app is kept beside it.")
                    .font(.callout).foregroundStyle(.secondary)
                if !updater.status.isEmpty { Text(updater.status).textSelection(.enabled) }
                HStack {
                    if updater.staged != nil {
                        Button("Cancel Installation", action: updater.cancel)
                    } else {
                        Button("Check Now") { Task { await updater.check() } }
                        if updater.available != nil {
                            Button("Download and Install on Quit") { Task { await updater.prepare() } }
                        }
                    }
                    if updater.busy {
                        ProgressView().controlSize(.small)
                            .accessibilityLabel("Checking or downloading update")
                    }
                }.disabled(updater.busy)
                Link("View latest release", destination: AppRelease.latestURL)
            }
        }.formStyle(.grouped)
    }
}
