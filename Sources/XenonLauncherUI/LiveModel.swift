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

    private(set) var address: String
    private(set) var audience: String

    @ObservationIgnored private(set) var client: XenonLiveClient?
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
        card = nil
        friends = []
        client = nil
        self.address = address
        self.audience = audience.isEmpty ? URL(string: address)?.host() ?? "" : audience
        defaults.set(self.address, forKey: "live.address")
        defaults.set(self.audience, forKey: "live.audience")
        status = address.isEmpty ? .notSetUp : .signedOut
        await refresh()
    }

    func refresh() async {
        guard !address.isEmpty, status != .loading else { return }
        status = .loading
        do {
            let client = try connected()
            async let card = client.myCard()
            async let friends = client.friends()
            (self.card, self.friends) = (try await card, try await friends.friends)
            status = .signedIn
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    func addFriend(code: String) async throws {
        try await connected().requestFriend(code: code)
        await refresh()
    }

    /// Sends what was unlocked and not sent yet. What fails stays for the next time.
    func sync(_ library: GameLibrary) async {
        guard let client = try? connected() else { return }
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

    private func connected() throws -> XenonLiveClient {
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
