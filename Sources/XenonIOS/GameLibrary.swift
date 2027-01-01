import Foundation
import Observation

public struct EarnedAchievement: Codable, Equatable, Sendable {
    public var id: UInt32
    public var gamerscore: UInt32
    public var name: String
    public var unlockedAt: Date
    /// The xenon-live server knows about it.
    public var isSynced = false

    public init(id: UInt32, gamerscore: UInt32, name: String, unlockedAt: Date) {
        self.id = id
        self.gamerscore = gamerscore
        self.name = name
        self.unlockedAt = unlockedAt
    }
}

/// Files of a title that the player added. They stay where they are; only the files in a package are copied out of it, and
/// only if the player asks for that.
public struct Game: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var titleID: UInt32
    public var name: String
    /// "Extracted disc", or the type of the package.
    public var kind: String
    public var bookmark: Data
    public var thumbnail: Data?
    public var addedAt = Date()
    public var lastPlayedAt: Date?
    public var earned: [EarnedAchievement] = []
    /// Where the files of a package are, below the content directory. Nil if it is not unpacked.
    public var unpackedPath: String?

    static let disc = "Extracted disc"
    public var isPackage: Bool { kind != Self.disc }

    public var gamerscore: Int { earned.reduce(0) { $0 + Int($1.gamerscore) } }
    public var titleIDText: String { String(format: "%08X", titleID) }

    /// The port that runs it, if one is linked into the app.
    public var port: xenon_port? {
        var port = xenon_port()
        return xenon_port_find(titleID, &port) ? port : nil
    }
}

public enum ImportError: LocalizedError, Equatable {
    case noExecutable
    case badExecutable
    case alreadyAdded(String)

    public var errorDescription: String? {
        switch self {
        case .noExecutable: "There is no default.xex in this folder. Choose the folder of the extracted disc."
        case .badExecutable: "The default.xex in this folder is damaged or is not an Xbox 360 executable."
        case .alreadyAdded(let name): "\(name) is in the library already."
        }
    }
}

@MainActor @Observable
public final class GameLibrary {
    public private(set) var games: [Game] = []

    @ObservationIgnored private let file: URL
    @ObservationIgnored private let content: URL

    /// Keeps the list in `directory`, by default in the app's support directory. `content` is where titles have their
    /// saves and add-ons.
    public init(directory: URL? = nil, content: URL = .documentsDirectory) {
        self.content = content
        let directory = directory ?? URL.applicationSupportDirectory.appending(path: "XenonIOS", directoryHint: .isDirectory)
        file = directory.appending(path: "library.json")
        if let data = try? Data(contentsOf: file) {
            if let games = try? JSONDecoder().decode([Game].self, from: data) {
                self.games = games
            } else {
                // Keep a list that cannot be read, instead of writing over it.
                try? FileManager.default.moveItem(at: file, to: file.appendingPathExtension("damaged-\(Int(Date().timeIntervalSince1970))"))
            }
        }
    }

    /// Reads what the player chose in the Files picker and adds it to the list.
    @discardableResult
    public func add(_ url: URL) throws -> Game {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        var game = try Self.inspect(url)
        if let known = games.first(where: { $0.titleID == game.titleID && $0.kind == game.kind && $0.name == game.name }) {
            throw ImportError.alreadyAdded(known.name)
        }
        if game.isPackage {
            let path = try ContentPackage(contentsOf: url).contentPath(fileName: url.lastPathComponent)
            if FileManager.default.fileExists(atPath: content.appending(path: path).path(percentEncoded: false)) {
                game.unpackedPath = path // from before it was removed from the list
            }
        }
        games.append(game)
        try save()
        return game
    }

    public func remove(_ id: Game.ID) throws {
        games.removeAll { $0.id == id }
        try save()
    }

    public func update(_ id: Game.ID, _ change: (inout Game) -> Void) throws {
        guard let at = games.firstIndex(where: { $0.id == id }) else { return }
        change(&games[at])
        try save()
    }

    /// Copies the files out of a package to where its title looks for them.
    public func unpack(_ id: Game.ID) async throws {
        guard let game = games.first(where: { $0.id == id }), game.isPackage, game.unpackedPath == nil else { return }
        let url = try Self.resolve(game)
        let content = content
        let path = try await Task.detached(priority: .userInitiated) { try Self.unpack(url, below: content) }.value
        try update(id) { $0.unpackedPath = path }
    }

    public func deleteUnpacked(_ id: Game.ID) throws {
        guard let path = games.first(where: { $0.id == id })?.unpackedPath else { return }
        let folder = content.appending(path: path)
        if FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: folder)
        }
        try update(id) { $0.unpackedPath = nil }
    }

    private nonisolated static func unpack(_ url: URL, below content: URL) throws -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        let path = try ContentPackage(contentsOf: url).contentPath(fileName: url.lastPathComponent)
        // The system needs some space too.
        let free = try content.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity ?? 0
        try ContentPackage.unpack(url, to: content.appending(path: path), maxBytes: UInt64(max(0, free - 500 << 20)))
        return path
    }

    private func save() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(games).write(to: file, options: .atomic)
    }

    /// Where a game's files are now.
    public static func resolve(_ game: Game) throws -> URL {
        var stale = false
        return try URL(resolvingBookmarkData: game.bookmark, bookmarkDataIsStale: &stale)
    }

    static func inspect(_ url: URL) throws -> Game {
        let isFolder = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        return isFolder ? try inspectFolder(url) : try inspectPackage(url)
    }

    private static func inspectFolder(_ url: URL) throws -> Game {
        let files = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
        guard let executable = files.first(where: { $0.lastPathComponent.lowercased() == "default.xex" }) else {
            throw ImportError.noExecutable
        }
        var info = xenon_xex_info()
        guard xenon_xex_inspect_file(executable.path(percentEncoded: false), &info) else { throw ImportError.badExecutable }
        var game = Game(titleID: info.title_id, name: url.lastPathComponent, kind: Game.disc,
                        bookmark: try url.bookmarkData())
        if let port = game.port {
            game.name = String(cString: port.name)
        }
        return game
    }

    private static func inspectPackage(_ url: URL) throws -> Game {
        let package = try ContentPackage(contentsOf: url)
        let name = [package.displayName, package.titleName, url.lastPathComponent].first { !$0.isEmpty }
        var thumbnail: Data?
        if let range = package.thumbnail, let file = try? FileHandle(forReadingFrom: url) {
            defer { try? file.close() }
            try? file.seek(toOffset: range.lowerBound)
            thumbnail = try? file.read(upToCount: range.count)
        }
        return Game(titleID: package.titleID, name: name ?? "", kind: package.contentTypeName,
                    bookmark: try url.bookmarkData(), thumbnail: thumbnail)
    }
}
