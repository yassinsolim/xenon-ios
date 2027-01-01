import CryptoKit
import Foundation

/// A save as it is encrypted and sent: all files of its folder.
struct SaveBundle: Codable, Equatable {
    var name: String
    /// By path below the folder, with "/".
    var files: [String: Data]

    /// The same for the same files, in whatever order they were read.
    var fingerprint: String {
        var hash = SHA256()
        for (path, data) in files.sorted(by: { $0.key < $1.key }) {
            hash.update(data: Data(SHA256.hash(data: Data(path.utf8))))
            hash.update(data: Data(SHA256.hash(data: data)))
        }
        return hash.finalize().hex
    }

    /// Names that stay in the folder. A bundle can only come from someone with the key, but may be from a later version.
    var isSafe: Bool {
        func isPlain(_ part: some StringProtocol) -> Bool {
            !part.isEmpty && part != "." && part != ".." && !part.contains { $0 == "/" || $0 == "\0" }
        }
        return isPlain(name) && files.keys.allSatisfy { $0.split(separator: "/", omittingEmptySubsequences: false).allSatisfy(isPlain) }
    }
}

/// One save of a title: on this device, on the server, or both.
public struct SaveSlot: Identifiable, Equatable, Sendable {
    public struct Local: Equatable, Sendable {
        public var size: Int
        public var modifiedAt: Date
    }

    public enum Status: Equatable, Sendable {
        case notUploaded, onlyInCloud, synced, changedHere, changedInCloud, changedInBoth
        /// On both sides, but this device never compared them.
        case unverified
        case tooLarge
    }

    public var titleID: UInt32
    /// The name on the server.
    public var slot: String
    /// The folder's name, or the slot if the save is not on this device.
    public var name: String
    public var local: Local?
    public var cloud: LiveSave?
    public var status: Status
    public var id: String { SaveSync.key(titleID, slot) }
}

/// Keeps the saves in a content directory and those on a xenon-live server apart and together. Nothing is sent or
/// replaced by itself: the player decides.
public actor SaveSync {
    public enum Check: Equatable, Sendable {
        case same, different
        /// Can be read, and there is none on this device to compare it with.
        case intact
    }

    public enum Failure: LocalizedError, Equatable {
        case tooLarge, otherKey, otherFormat, gone

        public var errorDescription: String? {
            switch self {
            case .tooLarge: "This save is larger than the 2 MB a server takes."
            case .otherKey: "This save was encrypted with the key of another device."
            case .otherFormat: "This save was not uploaded by this app, or by a newer version of it."
            case .gone: "This save is not there anymore."
            }
        }
    }

    public static let sizeLimit = 2 << 20
    private static let savedGame = "00000001"

    private struct Record: Codable {
        var version: Int
        var fingerprint: String
    }

    private let client: XenonLiveClient
    private let cipher: SaveCipher
    private let titles: URL
    private let file: URL
    /// What was the same on both sides the last time.
    private var records: [String: Record]

    /// `content` is the directory given to `Xam.setContentRoot`. `records` is a file for each account.
    public init(client: XenonLiveClient, cipher: SaveCipher, content: URL, records file: URL) {
        self.client = client
        self.cipher = cipher
        titles = content.appending(path: "Content", directoryHint: .isDirectory)
        self.file = file
        records = (try? JSONDecoder().decode([String: Record].self, from: Data(contentsOf: file))) ?? [:]
    }

    public func slots() async throws -> (slots: [SaveSlot], cloud: LiveSaves) {
        let cloud = try await client.saves()
        var slots: [String: SaveSlot] = [:]
        for save in cloud.saves {
            guard let title = UInt32(save.titleId, radix: 16) else { continue }
            let slot = SaveSlot(titleID: title, slot: save.slot, name: save.slot, local: nil, cloud: save, status: .onlyInCloud)
            slots[slot.id] = slot
        }
        for (title, name) in localSaves() {
            var slot = SaveSlot(titleID: title, slot: Self.slot(for: name), name: name, local: nil, cloud: nil,
                                status: .notUploaded)
            slot.cloud = slots[slot.id]?.cloud
            let folder = folder(title, name)
            let files = try Self.files(in: folder)
            slot.local = SaveSlot.Local(size: files.reduce(0) { $0 + $1.size }, modifiedAt: files.map(\.modifiedAt).max() ?? .distantPast)
            do {
                slot.status = Self.status(try Self.read(folder).fingerprint, slot.cloud, records[slot.id])
            } catch Failure.tooLarge {
                slot.status = .tooLarge
            }
            slots[slot.id] = slot
        }
        return (slots.values.sorted { ($0.titleID, $0.name) < ($1.titleID, $1.name) }, cloud)
    }

    /// Replaces the version the player saw. If there is a newer one, the error's code is `version_conflict`.
    public func upload(_ slot: SaveSlot) async throws {
        let bundle = try Self.read(folder(slot.titleID, slot.name))
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(bundle)
        guard data.count + 16 <= Self.sizeLimit else { throw Failure.tooLarge }
        let stored = try await client.putSave(data, title: slot.titleID, slot: slot.slot,
                                              replacing: slot.cloud?.version ?? 0, cipher: cipher)
        try remember(slot, stored.version, bundle)
    }

    /// Replaces the save on this device.
    public func download(_ slot: SaveSlot) async throws {
        let (bundle, version) = try await fetch(slot)
        let manager = FileManager.default
        let target = folder(slot.titleID, bundle.name)
        try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Written next to it and put in place at once, so that there is never half a save.
        let temporary = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        defer { try? manager.removeItem(at: temporary) }
        let new = temporary.appending(path: "save", directoryHint: .isDirectory)
        try manager.createDirectory(at: new, withIntermediateDirectories: true)
        for (path, data) in bundle.files {
            let file = new.appending(path: path)
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
        }
        if manager.fileExists(atPath: target.path(percentEncoded: false)) {
            _ = try manager.replaceItemAt(target, withItemAt: new)
        } else {
            try manager.moveItem(at: new, to: target)
        }
        try remember(slot, version, bundle)
    }

    /// Downloads and decrypts the save on the server, and compares it with the one here.
    public func verify(_ slot: SaveSlot) async throws -> Check {
        let (bundle, version) = try await fetch(slot)
        guard slot.local != nil else { return .intact }
        guard try Self.read(folder(slot.titleID, slot.name)).fingerprint == bundle.fingerprint else { return .different }
        try remember(slot, version, bundle)
        return .same
    }

    private func fetch(_ slot: SaveSlot) async throws -> (SaveBundle, Int) {
        let data: Data, version: Int
        do {
            (data, version) = try await client.save(title: slot.titleID, slot: slot.slot, cipher: cipher)
        } catch is CryptoKitError {
            throw Failure.otherKey
        }
        guard let bundle = try? PropertyListDecoder().decode(SaveBundle.self, from: data), bundle.isSafe,
              Self.slot(for: bundle.name) == slot.slot else { throw Failure.otherFormat }
        return (bundle, version)
    }

    private func remember(_ slot: SaveSlot, _ version: Int, _ bundle: SaveBundle) throws {
        records[slot.id] = Record(version: version, fingerprint: bundle.fingerprint)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(records).write(to: file, options: .atomic)
    }

    private static func status(_ fingerprint: String, _ cloud: LiveSave?, _ record: Record?) -> SaveSlot.Status {
        guard let cloud else { return .notUploaded }
        guard let record else { return .unverified }
        return switch (record.fingerprint == fingerprint, record.version == cloud.version) {
        case (true, true): .synced
        case (false, true): .changedHere
        case (true, false): .changedInCloud
        case (false, false): .changedInBoth
        }
    }

    static func key(_ title: UInt32, _ slot: String) -> String { "\(XenonLiveClient.hex(title))/\(slot)" }

    /// A server takes 1 to 32 of a-z, 0-9, "_", "-" and ".". Other names keep what they can, and get a hash so that no
    /// two are the same.
    static func slot(for name: String) -> String {
        func isAllowed(_ c: Character) -> Bool { c.isASCII && (c.isLowercase || c.isNumber || "_-.".contains(c)) }
        if (1...32).contains(name.count), name.allSatisfy(isAllowed), name.first != "." {
            return name
        }
        let readable = String(name.lowercased().map { isAllowed($0) && $0 != "." ? $0 : "-" }.prefix(23))
        return readable + "-" + SHA256.hash(data: Data(name.utf8)).prefix(4).hex
    }

    // MARK: Files

    private func folder(_ title: UInt32, _ name: String) -> URL {
        titles.appending(path: String(format: "%08X", title)).appending(path: Self.savedGame)
            .appending(path: name, directoryHint: .isDirectory)
    }

    private func localSaves() -> [(title: UInt32, name: String)] {
        let manager = FileManager.default
        func folders(_ url: URL) -> [String] {
            let all = try? manager.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey])
            return (all ?? []).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                .map(\.lastPathComponent)
        }
        return folders(titles).flatMap { title -> [(UInt32, String)] in
            guard title.count == 8, let id = UInt32(title, radix: 16) else { return [] }
            return folders(titles.appending(path: title).appending(path: Self.savedGame)).map { (id, $0) }
        }
    }

    private static func files(in folder: URL) throws -> [(path: String, size: Int, modifiedAt: Date)] {
        guard let paths = try? FileManager.default.subpathsOfDirectory(atPath: folder.path(percentEncoded: false)) else {
            throw Failure.gone
        }
        return try paths.compactMap { path in
            let values = try folder.appending(path: path)
                .resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
            guard values.isRegularFile == true, !path.hasSuffix(".DS_Store") else { return nil }
            return (path, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
    }

    private static func read(_ folder: URL) throws -> SaveBundle {
        let files = try files(in: folder)
        guard files.reduce(0, { $0 + $1.size }) < sizeLimit else { throw Failure.tooLarge }
        return SaveBundle(name: folder.lastPathComponent, files: try Dictionary(uniqueKeysWithValues: files.map {
            ($0.path, try Data(contentsOf: folder.appending(path: $0.path)))
        }))
    }
}
