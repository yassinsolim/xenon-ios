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

/// Files of a title that the player added. They stay where they are; nothing is copied.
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

    /// Keeps the list in `directory`, by default in the app's support directory.
    public init(directory: URL? = nil) {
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
        let game = try Self.inspect(url)
        if let known = games.first(where: { $0.titleID == game.titleID && $0.kind == game.kind && $0.name == game.name }) {
            throw ImportError.alreadyAdded(known.name)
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
        var game = Game(titleID: info.title_id, name: url.lastPathComponent, kind: "Extracted disc",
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
