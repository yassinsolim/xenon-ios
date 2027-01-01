import Foundation
import Observation
import XenonIOS

/// The player's account on a xenon-live server.
@MainActor @Observable
final class LiveModel {
    enum Status: Equatable {
        case notSetUp
        case signedOut
        case loading
        case signedIn
        case failed(String)
    }

    private(set) var status = Status.notSetUp
    private(set) var card: LiveGamerCard?
    private(set) var friends: [LivePlayer] = []
    /// Players the account sent a friend request to.
    private(set) var requested: [LiveUser] = []
    /// Shows invented players from `XenonLiveDemo` instead of a server.
    private(set) var isDemo = false

    private(set) var address: String
    private(set) var audience: String

    @ObservationIgnored private var client: XenonLiveClient?
    @ObservationIgnored private var saves: SaveSync?
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        address = defaults.string(forKey: "live.address") ?? ""
        audience = defaults.string(forKey: "live.audience") ?? ""
        status = address.isEmpty ? .notSetUp : .signedOut
    }

    /// `audience` is the host name if the player leaves it out.
    func setServer(address: String, audience: String) async {
        let address = address.trimmingCharacters(in: .whitespaces)
        let audience = audience.trimmingCharacters(in: .whitespaces)
        self.address = address
        self.audience = audience.isEmpty ? URL(string: address)?.host() ?? "" : audience
        defaults.set(self.address, forKey: "live.address")
        defaults.set(self.audience, forKey: "live.audience")
        signOut()
        await refresh()
    }

    func startDemo() async throws {
        let demo = try await XenonLiveDemo.start()
        signOut()
        isDemo = true
        client = demo.client
        saves = demo.saves
        await refresh()
    }

    func endDemo() async {
        signOut()
        await refresh()
    }

    private func signOut() {
        card = nil
        friends = []
        requested = []
        client = nil
        saves = nil
        isDemo = false
        status = address.isEmpty ? .notSetUp : .signedOut
    }

    func refresh() async {
        guard isDemo || !address.isEmpty, status != .loading else { return }
        status = .loading
        var current: XenonLiveClient?
        do {
            let client = try connected()
            current = client
            async let card = client.myCard()
            async let friends = client.friends()
            let (mine, all) = try await (card, friends)
            guard client === self.client else { return } // another server by now
            (self.card, self.friends, requested) = (mine, all.friends, all.outgoing)
            status = .signedIn
        } catch {
            guard current === client else { return }
            status = .failed(error.localizedDescription)
        }
    }

    func addFriend(code: String) async throws {
        try await connected().requestFriend(code: code)
        await refresh()
    }

    /// The leaderboards of a title that can be chosen by name.
    func boards(of title: UInt32) -> [TitleBoard] {
        isDemo ? XenonLiveDemo.boards[title] ?? [] : TitleBoard.registered(for: title)
    }

    /// The saves of this account. Each account has its own memory of what was the same on both sides.
    func saveSync() throws -> SaveSync {
        if let saves {
            return saves
        }
        let client = try connected()
        let account = "\(client.url.absoluteString) \(client.identity.xuid)"
        let name = String(account.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        let records = URL.applicationSupportDirectory.appending(path: "XenonIOS/Saves/\(name).json")
        let sync = SaveSync(client: client, cipher: try .stored(), content: .documentsDirectory, records: records)
        saves = sync
        return sync
    }

    /// Sends what was unlocked and not sent yet. What fails stays for the next time.
    func sync(_ library: GameLibrary) async {
        guard !isDemo, let client = try? connected() else { return } // the demo must not take real achievements
        for game in library.games {
            let open = game.earned.filter { !$0.isSynced }
            for start in stride(from: 0, to: open.count, by: 32) {
                let part = open[start..<min(start + 32, open.count)]
                let unlocks = part.map {
                    LiveUnlock(titleId: String(format: "%08x", game.titleID), id: $0.id, gamerscore: $0.gamerscore,
                               unlockedAt: Int($0.unlockedAt.timeIntervalSince1970))
                }
                guard let answer = try? await client.unlock(unlocks), answer.results.count == unlocks.count else { return }
                // One the server refused would be refused again.
                let sent = Set(part.map(\.id))
                try? library.update(game.id) { game in
                    for at in game.earned.indices where sent.contains(game.earned[at].id) {
                        game.earned[at].isSynced = true
                    }
                }
            }
        }
    }

    func connected() throws -> XenonLiveClient {
        if let client {
            return client
        }
        guard let url = URL(string: address), url.scheme == "https" || Self.isLocal(url) else {
            throw URLError(.badURL, userInfo: [NSLocalizedDescriptionKey: "The server's address has to start with https://."])
        }
        let client = XenonLiveClient(url: url, audience: audience, identity: try .stored())
        self.client = client
        return client
    }

    private static func isLocal(_ url: URL) -> Bool {
        url.scheme == "http" && ["localhost", "127.0.0.1"].contains(url.host())
    }
}
