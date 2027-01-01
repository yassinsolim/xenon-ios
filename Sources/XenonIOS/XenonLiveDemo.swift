import Foundation

/// A leaderboard that can be chosen in the launcher.
public struct TitleBoard: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    /// Those the title's port registered.
    public static func registered(for title: UInt32) -> [TitleBoard] {
        var boards: [TitleBoard] = []
        var board = xenon_leaderboard()
        while xenon_leaderboard_at(title, boards.count, &board) {
            boards.append(TitleBoard(id: String(cString: board.board_id), name: String(cString: board.name)))
        }
        return boards
    }
}

/// A xenon-live server in memory with invented players, to show the launcher without one. The client talks to it as to
/// a real server, encryption included, and nothing leaves the device.
public actor XenonLiveDemo: XenonLiveTransport {
    public static let racer: UInt32 = 0x5845_5042
    public static let arena: UInt32 = 0x5845_5043
    public static let boards: [UInt32: [TitleBoard]] = [
        racer: [TitleBoard(id: "lap.harbor", name: "Harbor: best lap (ms)"),
                TitleBoard(id: "career.points", name: "Career points"),
                TitleBoard(id: "drift.best", name: "Longest drift")],
        arena: [TitleBoard(id: "wins", name: "Wins")],
    ]

    private struct Player {
        var name: String
        var number: Int
        var online = false
        var isFriend = false
        var gamerscore = 0
        var xuid: String { String(format: "0009%012x", 0xA11CE000 + number) }
        var friendCode: String { String(format: "DEM0-%04d", number) }
        var user: LiveUser { LiveUser(xuid: xuid, gamertag: name, friendCode: friendCode) }
    }

    private struct StoredSave {
        var view: LiveSave
        var data: String
    }

    private static let me = Player(name: "Demo Player", number: 0, online: true, gamerscore: 1250)
    private static let others = [
        Player(name: "Neon Comet", number: 1, online: true, isFriend: true, gamerscore: 8420),
        Player(name: "Lunar Fox", number: 2, online: true, isFriend: true, gamerscore: 3115),
        Player(name: "Quiet Harbor", number: 3, isFriend: true, gamerscore: 960),
        Player(name: "Turbo Otter", number: 4, online: true, gamerscore: 12045),
        Player(name: "Pixel Moth", number: 5, online: true, gamerscore: 540),
        Player(name: "Static Jay", number: 6, gamerscore: 2210),
        Player(name: "Copper Lynx", number: 7, online: true, gamerscore: 4785),
    ]

    private var requested: [LiveUser] = []
    private var saves: [String: StoredSave] = [:]
    private var version = 0
    private var savedAgo: TimeInterval = 0
    private let encoder = JSONEncoder()

    public init() { encoder.keyEncodingStrategy = .convertToSnakeCase }

    /// How old the saves that come next will look.
    func setAge(_ seconds: TimeInterval) { savedAgo = seconds }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url else { throw URLError(.badURL) }
        let (status, body) = try answer(request.httpMethod ?? "GET", url, request.httpBody ?? Data())
        return (body, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    private func answer(_ method: String, _ url: URL, _ body: Data) throws -> (Int, Data) {
        let path = url.pathComponents.dropFirst(2).map { $0 } // without "/" and "v1"
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        let sent = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]

        switch (method, path.first ?? "", path.count) {
        case ("POST", "auth", 2):
            struct SignIn: Encodable { var nonce = "demo", token = "demo", expiresInS = 86400, xuid: String }
            return try ok(SignIn(xuid: Self.me.xuid))
        case ("GET", "profile", 1):
            return try ok(card)
        case ("GET", "friends", 1):
            return try ok(LiveFriends(friends: Self.others.filter(\.isFriend).map(view), incoming: [], outgoing: requested,
                                      blocked: []))
        case ("POST", "friends", 2):
            guard let player = Self.others.first(where: { $0.friendCode == sent["code"] as? String }) else {
                return try failed(404, "not_found", "No player has this friend code.")
            }
            if !player.isFriend, !requested.contains(player.user) {
                requested.append(player.user)
            }
            return (204, Data())
        case ("GET", "leaderboards", 3):
            guard let title = UInt32(path[1], radix: 16), Self.boards[title]?.contains(where: { $0.id == path[2] }) == true else {
                return try failed(404, "not_found", "There is no such leaderboard.")
            }
            return try ok(leaderboard(title, path[2], friendsOnly: value("scope") == "friends"))
        case ("GET", "lobbies", 1):
            let title = value("title_id")
            return try ok(["lobbies": lobbies.filter { title == nil || $0.titleId == title }])
        case ("GET", "recent-players", 1):
            return try ok(["players": recentPlayers])
        case ("GET", "saves", 1):
            let all = saves.values.map(\.view).sorted { $0.slot < $1.slot }
            return try ok(LiveSaves(used: all.reduce(0) { $0 + $1.size }, quota: 16 << 20, maxSlots: 32, saves: all))
        case ("PUT", "saves", 3):
            return try store(path[1], path[2], sent)
        case ("GET", "saves", 3):
            struct Download: Encodable { var version: Int, nonce: String, sha256: String, data: String }
            guard let save = saves[path[1] + "/" + path[2]] else { return try failed(404, "not_found", "There is no such save.") }
            return try ok(Download(version: save.view.version, nonce: save.view.nonce, sha256: save.view.sha256, data: save.data))
        default:
            return try failed(404, "not_found", "The demo cannot do this.")
        }
    }

    private func ok(_ value: some Encodable) throws -> (Int, Data) { (200, try encoder.encode(value)) }

    private func failed(_ status: Int, _ code: String, _ message: String) throws -> (Int, Data) {
        (status, try encoder.encode(["error": LiveErrorBody(code: code, message: message)]))
    }

    private func store(_ title: String, _ slot: String, _ sent: [String: Any]) throws -> (Int, Data) {
        let key = title + "/" + slot
        if let expected = sent["if_version"] as? Int, expected != saves[key]?.view.version ?? 0 {
            return try failed(409, "version_conflict", "Another device saved here in the meantime.")
        }
        guard let data = sent["data"] as? String, let nonce = sent["nonce"] as? String, let hash = sent["sha256"] as? String else {
            return try failed(400, "bad_save", "This is not a save.")
        }
        version += 1
        let view = LiveSave(titleId: title, titleName: Self.name(title), slot: slot, version: version,
                            size: Data(base64Encoded: data)?.count ?? 0, updatedAt: Self.time(ago: savedAgo), nonce: nonce,
                            sha256: hash)
        saves[key] = StoredSave(view: view, data: data)
        return try ok(view)
    }

    // MARK: The invented players

    private static func time(ago seconds: TimeInterval) -> Int { Int(Date().timeIntervalSince1970 - seconds) }
    private static func name(_ title: String) -> String? {
        switch UInt32(title, radix: 16) {
        case racer: "Example Racer"
        case arena: "Example Arena"
        default: nil
        }
    }

    private func view(_ player: Player) -> LivePlayer {
        LivePlayer(xuid: player.xuid, gamertag: player.name, friendCode: player.friendCode, online: player.online,
                   status: player.online ? "online" : "offline", avatarId: player.number * 37, presence: nil)
    }

    private var card: LiveGamerCard {
        LiveGamerCard(xuid: Self.me.xuid, gamertag: Self.me.name, friendCode: Self.me.friendCode, online: true, status: "online",
                      avatarId: 90, presence: nil, motto: "Nobody here is real", bio: "", zone: "recreation", createdAt: nil,
                      gamerscore: Self.me.gamerscore, isFriend: false, recentGames: [
                          .init(titleId: XenonLiveClient.hex(Self.racer), titleName: "Example Racer",
                                lastPlayedAt: Self.time(ago: 3600), unlockedCount: 21, gamerscore: 820),
                          .init(titleId: XenonLiveClient.hex(Self.arena), titleName: "Example Arena",
                                lastPlayedAt: Self.time(ago: 90000), unlockedCount: 11, gamerscore: 430),
                      ])
    }

    private func leaderboard(_ title: UInt32, _ board: String, friendsOnly: Bool) -> LiveLeaderboard {
        let isLap = board == "lap.harbor"
        // Numbers 4, 1, 7, me, 2, 5, 3, 6, from the best on.
        let order = [4, 1, 7, 0, 2, 5, 3, 6]
        let ranked = order.enumerated().map { place, number in
            (place: place, player: ([Self.me] + Self.others)[number])
        }.filter { !friendsOnly || $0.player.isFriend || $0.player.number == 0 }
        let entries = ranked.enumerated().map { at, entry in
            LiveLeaderboard.Entry(rank: at + 1, xuid: entry.player.xuid, gamertag: entry.player.name,
                                  friendCode: entry.player.friendCode, avatarId: entry.player.number == 0 ? 90 : entry.player.number * 37,
                                  score: isLap ? 81007 + entry.place * 1283 : 98400 - entry.place * 7150, stats: nil,
                                  updatedAt: Self.time(ago: Double(entry.place + 1) * 40000))
        }
        return LiveLeaderboard(titleId: XenonLiveClient.hex(title), titleName: Self.name(XenonLiveClient.hex(title)), boardId: board,
                               mode: isLap ? .bestLow : .bestHigh, scope: friendsOnly ? "friends" : "global",
                               totalEntries: entries.count,
                               myRank: entries.first { $0.xuid == Self.me.xuid }?.rank, entries: entries)
    }

    private var lobbies: [LiveLobby] {
        let all: [(host: Int, title: UInt32, mode: String, map: String, players: Int, size: Int, joinable: Bool)] = [
            (4, Self.racer, "Circuit race", "Harbor", 3, 8, true),
            (1, Self.arena, "Capture the Flag", "Old Foundry", 7, 12, true),
            (7, Self.racer, "Drift", "Sky Ring", 8, 8, true),
            (5, Self.arena, "Duel", "Rooftops", 2, 2, false),
        ]
        return all.map { lobby in
            let host = Self.others[lobby.host - 1]
            return LiveLobby(lobbyId: "demo-\(lobby.host)", lobbyCode: String(format: "7K3Q-M0X%d", lobby.host), host: host.user,
                             hostAvatarId: lobby.host * 37, titleId: XenonLiveClient.hex(lobby.title),
                             titleName: Self.name(XenonLiveClient.hex(lobby.title)), networkVersion: 1, mode: lobby.mode,
                             map: lobby.map, region: "eu", label: nil, players: lobby.players, maxPlayers: lobby.size,
                             joinable: lobby.joinable, joinToken: "demo", xsessionInfo: nil, expiresInS: 45)
        }
    }

    private var recentPlayers: [LiveRecentPlayer] {
        [(4, Self.racer, 540.0), (2, Self.racer, 2400), (5, Self.arena, 9000), (6, Self.arena, 93000), (7, Self.racer, 266_000)]
            .map { (number: Int, title: UInt32, ago: Double) in
                let player = Self.others[number - 1]
                return LiveRecentPlayer(xuid: player.xuid, gamertag: player.name, friendCode: player.friendCode,
                                        online: player.online, avatarId: number * 37, gamerscore: player.gamerscore,
                                        isFriend: player.isFriend, titleId: XenonLiveClient.hex(title),
                                        titleName: Self.name(XenonLiveClient.hex(title)), metAt: Self.time(ago: ago))
            }
    }
}

extension XenonLiveDemo {
    /// A signed-in client, and saves in a temporary directory that show every state.
    public static func start() async throws -> (client: XenonLiveClient, saves: SaveSync) {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appending(path: "XenonLiveDemo", directoryHint: .isDirectory)
        try? manager.removeItem(at: folder)
        let server = XenonLiveDemo()
        let client = XenonLiveClient(url: URL(string: "https://demo.invalid")!, audience: "demo", identity: XenonLiveIdentity(),
                                     transport: server)
        let sync = SaveSync(client: client, cipher: SaveCipher(), content: folder, records: folder.appending(path: "synced.json"))

        func write(_ name: String, _ title: UInt32, size: Int) throws -> URL {
            let save = folder.appending(path: "Content/\(String(format: "%08X", title))/00000001/\(name)")
            try manager.createDirectory(at: save, withIntermediateDirectories: true)
            try Data((0..<size).map { _ in UInt8.random(in: 0...255) }).write(to: save.appending(path: "save.dat"))
            return save
        }
        func upload(_ name: String, age: TimeInterval) async throws {
            await server.setAge(age)
            for slot in try await sync.slots().slots where slot.name == name {
                try await sync.upload(slot)
            }
        }
        _ = try write("Career", racer, size: 182_000)
        try await upload("Career", age: 3600)
        _ = try write("Garage", racer, size: 48_500)
        try await upload("Garage", age: 90_000)
        _ = try write("Garage", racer, size: 51_200)
        let old = try write("campaign", arena, size: 96_000)
        try await upload("campaign", age: 400_000)
        try manager.removeItem(at: old)
        _ = try write("Loadouts", arena, size: 12_300)
        await server.setAge(0)
        return (client, sync)
    }
}
