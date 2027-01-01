import Foundation

// The answers of a xenon-live server, protocol v1. Fields it may add later are ignored.

public struct LivePresence: Codable, Equatable, Sendable {
    public var titleId: String
    public var networkVersion: Int
    public var state: String
    public var richPresence: String?
    public var joinable: Bool
}

public struct LiveUser: Codable, Equatable, Sendable, Identifiable {
    public var xuid: String
    public var gamertag: String
    public var friendCode: String
    public var id: String { xuid }
}

public struct LivePlayer: Codable, Equatable, Sendable, Identifiable {
    public var xuid: String
    public var gamertag: String
    public var friendCode: String
    public var online: Bool
    public var status: String
    public var avatarId: Int
    public var presence: LivePresence?
    public var id: String { xuid }
}

public struct LiveFriends: Codable, Equatable, Sendable {
    public var friends: [LivePlayer]
    public var incoming: [LiveUser]
    public var outgoing: [LiveUser]
    public var blocked: [LiveUser]
}

public struct LiveGamerCard: Codable, Equatable, Sendable, Identifiable {
    public struct Game: Codable, Equatable, Sendable, Identifiable {
        public var titleId: String
        public var titleName: String?
        public var lastPlayedAt: Int
        public var unlockedCount: Int
        public var gamerscore: Int
        public var id: String { titleId }
    }

    public var xuid: String
    public var gamertag: String
    public var friendCode: String
    public var online: Bool
    public var status: String
    public var avatarId: Int
    public var presence: LivePresence?
    public var motto: String
    public var bio: String
    public var zone: String
    public var createdAt: Int?
    public var gamerscore: Int
    public var isFriend: Bool
    public var recentGames: [Game]
    public var id: String { xuid }
}

/// Only what is not nil is changed.
public struct LiveProfileChange: Codable, Equatable, Sendable {
    public var gamertag: String?
    public var motto: String?
    public var bio: String?
    public var avatarId: Int?
    public var zone: String?
    public var appearance: String?

    public init(gamertag: String? = nil, motto: String? = nil, bio: String? = nil, avatarId: Int? = nil,
                zone: String? = nil, appearance: String? = nil) {
        self.gamertag = gamertag
        self.motto = motto
        self.bio = bio
        self.avatarId = avatarId
        self.zone = zone
        self.appearance = appearance
    }
}

public struct LiveUnlock: Codable, Equatable, Sendable {
    public var titleId: String
    public var id: UInt32
    public var gamerscore: UInt32?
    public var unlockedAt: Int?

    public init(titleId: String, id: UInt32, gamerscore: UInt32? = nil, unlockedAt: Int? = nil) {
        self.titleId = titleId
        self.id = id
        self.gamerscore = gamerscore
        self.unlockedAt = unlockedAt
    }
}

public struct LiveUnlockResults: Codable, Equatable, Sendable {
    public struct Result: Codable, Equatable, Sendable {
        public var titleId: String?
        public var id: UInt32?
        public var alreadyUnlocked: Bool?
        public var awarded: Int?
        public var rarityPct: Double?
        public var error: LiveErrorBody?
    }

    public var results: [Result]
    public var gamerscore: Int
}

public struct LiveErrorBody: Codable, Equatable, Sendable {
    public var code: String
    public var message: String
}

public struct LiveAchievements: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable, Identifiable {
        public var id: UInt32
        public var name: String?
        public var description: String?
        public var gamerscore: Int
        public var secret: Bool
        public var rarityPct: Double
        public var unlocked: Bool
        public var unlockedAt: Int?
    }

    public var titleId: String
    public var titleName: String?
    public var registered: Bool
    public var players: Int
    public var unlockedCount: Int
    public var totalCount: Int?
    public var gamerscore: Int
    public var totalGamerscore: Int?
    public var achievements: [Entry]
}

public struct LiveComparison: Codable, Equatable, Sendable {
    public struct Side: Codable, Equatable, Sendable {
        public var gamertag: String?
        public var unlockedCount: Int
        public var gamerscore: Int
    }

    public struct Entry: Codable, Equatable, Sendable, Identifiable {
        public var id: UInt32
        public var name: String?
        public var gamerscore: Int
        /// When each of the two unlocked it.
        public var me: Int?
        public var other: Int?
    }

    public var titleId: String
    public var titleName: String?
    public var totalCount: Int?
    public var totalGamerscore: Int?
    public var me: Side
    public var other: Side
    public var achievements: [Entry]
}

public enum LiveScoreMode: String, Codable, Sendable {
    case bestHigh = "best_high", bestLow = "best_low", replace, increment
}

public enum LiveLeaderboardScope: Equatable, Sendable {
    case global, friends, around
    case players([String])
}

public struct LiveScoreResult: Codable, Equatable, Sendable {
    public var mode: LiveScoreMode
    public var updated: Bool
    public var score: Int
    public var rank: Int
    public var totalEntries: Int
}

public struct LiveLeaderboard: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable, Identifiable {
        public var rank: Int
        public var xuid: String
        public var gamertag: String
        public var friendCode: String
        public var avatarId: Int
        public var score: Int
        public var stats: [String: JSONValue]?
        public var updatedAt: Int
        public var id: String { xuid }
    }

    public var titleId: String
    public var titleName: String?
    public var boardId: String
    public var mode: LiveScoreMode?
    public var scope: String
    public var totalEntries: Int
    public var myRank: Int?
    public var entries: [Entry]
}

public struct LiveLobby: Codable, Equatable, Sendable, Identifiable {
    public var lobbyId: String
    public var lobbyCode: String
    public var host: LiveUser
    public var hostAvatarId: Int?
    public var titleId: String
    public var titleName: String?
    public var networkVersion: Int
    public var mode: String?
    public var map: String?
    public var region: String?
    public var label: String?
    public var players: Int
    public var maxPlayers: Int
    public var joinable: Bool
    public var joinToken: String?
    public var xsessionInfo: String?
    public var expiresInS: Int
    public var id: String { lobbyId }
}

/// A lobby to open. Exactly one of `joinToken` and `xsessionInfo` says how to join; never put an IP address there.
public struct LiveLobbyOffer: Codable, Equatable, Sendable {
    public var titleId: String
    public var networkVersion: Int
    public var mode: String?
    public var map: String?
    public var region: String?
    public var label: String?
    public var players: Int
    public var maxPlayers: Int
    public var joinable = true
    public var `private` = false
    public var joinToken: String?
    public var xsessionInfo: String?

    public init(titleId: String, networkVersion: Int, players: Int, maxPlayers: Int, joinToken: String? = nil,
                xsessionInfo: String? = nil) {
        self.titleId = titleId
        self.networkVersion = networkVersion
        self.players = players
        self.maxPlayers = maxPlayers
        self.joinToken = joinToken
        self.xsessionInfo = xsessionInfo
    }
}

/// What changed in a lobby. Empty, it only says that the host is still there.
public struct LiveLobbyChange: Codable, Equatable, Sendable {
    public var mode: String?
    public var map: String?
    public var players: Int?
    public var joinable: Bool?

    public init(mode: String? = nil, map: String? = nil, players: Int? = nil, joinable: Bool? = nil) {
        self.mode = mode
        self.map = map
        self.players = players
        self.joinable = joinable
    }
}

public struct LiveRecentPlayer: Codable, Equatable, Sendable, Identifiable {
    public var xuid: String
    public var gamertag: String
    public var friendCode: String
    public var online: Bool
    public var avatarId: Int
    public var gamerscore: Int
    public var isFriend: Bool
    public var titleId: String
    public var titleName: String?
    public var metAt: Int
    public var id: String { xuid }
}

public struct LiveSave: Codable, Equatable, Sendable {
    public var titleId: String
    public var titleName: String?
    public var slot: String
    public var version: Int
    public var size: Int
    public var updatedAt: Int
    public var nonce: String
    public var sha256: String
}

public struct LiveSaves: Codable, Equatable, Sendable {
    public var used: Int
    public var quota: Int
    public var maxSlots: Int
    public var saves: [LiveSave]
}

/// JSON of any shape: the statistics next to a score.
public enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() {
            self = .null
        } else if let bool = try? value.decode(Bool.self) {
            self = .bool(bool)
        } else if let number = try? value.decode(Double.self) {
            self = .number(number)
        } else if let string = try? value.decode(String.self) {
            self = .string(string)
        } else if let array = try? value.decode([JSONValue].self) {
            self = .array(array)
        } else {
            self = .object(try value.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}
