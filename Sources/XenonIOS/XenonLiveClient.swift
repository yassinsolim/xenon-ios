import CryptoKit
import Foundation

public protocol XenonLiveTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

extension URLSession: XenonLiveTransport {
    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await data(for: request)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, response)
    }
}

public struct XenonLiveError: LocalizedError, Equatable {
    public var status: Int
    /// The server's error code, such as `version_conflict`. Empty if the answer was not from a xenon-live server.
    public var code: String
    public var message: String
    /// Seconds to wait before the next try.
    public var retryAfter: Int?

    public var errorDescription: String? { message }
}

/// A client for https://github.com/yassinsolim/xenon-live over HTTP. Signs in by itself when it has to.
public actor XenonLiveClient {
    public nonisolated let url: URL
    public nonisolated let audience: String
    public nonisolated let identity: XenonLiveIdentity

    private struct Session {
        var token: String
        var xuid: String
        var expires: Date
    }

    private let transport: any XenonLiveTransport
    private var session: Session?
    private var signingIn: Task<Session, any Error>?
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    /// `url` is the server's address with its path, such as `https://example.org/social`. `audience` is the server's
    /// `XENON_LIVE_AUDIENCE`.
    public init(url: URL, audience: String, identity: XenonLiveIdentity,
                transport: any XenonLiveTransport = URLSession.shared) {
        self.url = url
        self.audience = audience
        self.identity = identity
        self.transport = transport
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        encoder.keyEncodingStrategy = .convertToSnakeCase
    }

    // MARK: Profiles and friends

    public func myCard() async throws -> LiveGamerCard { try await get("v1/profile") }

    public func updateProfile(_ change: LiveProfileChange) async throws -> LiveGamerCard {
        try await call("PATCH", "v1/profile", body: change)
    }

    /// `who` is a XUID or a friend code.
    public func card(of who: String) async throws -> LiveGamerCard { try await get("v1/profiles/\(segment(who))") }

    public func friends() async throws -> LiveFriends { try await get("v1/friends") }

    public func requestFriend(code: String) async throws {
        try await send("POST", "v1/friends/request", body: ["code": code])
    }

    public func acceptFriend(xuid: String) async throws -> LiveFriends {
        try await call("POST", "v1/friends/accept", body: ["xuid": xuid])
    }

    // MARK: Achievements

    /// Up to 32 at once. One that is refused has an `error`, and the others still count.
    public func unlock(_ unlocks: [LiveUnlock]) async throws -> LiveUnlockResults {
        try await call("POST", "v1/achievements/unlock", body: unlocks)
    }

    public func achievements(title: UInt32) async throws -> LiveAchievements {
        try await get("v1/achievements/\(Self.hex(title))")
    }

    public func achievements(title: UInt32, of who: String) async throws -> LiveAchievements {
        try await get("v1/profiles/\(segment(who))/achievements/\(Self.hex(title))")
    }

    public func compareAchievements(title: UInt32, with who: String) async throws -> LiveComparison {
        try await get("v1/achievements/\(Self.hex(title))/compare/\(segment(who))")
    }

    // MARK: Leaderboards

    private struct Score: Encodable {
        var score: Int
        var mode: LiveScoreMode?
        var stats: [String: JSONValue]?
    }

    /// Without a mode the leaderboard's own counts.
    public func postScore(_ score: Int, title: UInt32, board: String, mode: LiveScoreMode? = nil,
                          stats: [String: JSONValue]? = nil) async throws -> LiveScoreResult {
        try await call("POST", "v1/leaderboards/\(Self.hex(title))/\(segment(board))",
                       body: Score(score: score, mode: mode, stats: stats))
    }

    public func leaderboard(title: UInt32, board: String, scope: LiveLeaderboardScope = .global, limit: Int = 25,
                            offset: Int = 0) async throws -> LiveLeaderboard {
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        switch scope {
        case .global: query.append(URLQueryItem(name: "scope", value: "global"))
        case .friends: query.append(URLQueryItem(name: "scope", value: "friends"))
        case .around: query.append(URLQueryItem(name: "scope", value: "around"))
        case .players(let xuids):
            query.append(URLQueryItem(name: "scope", value: "players"))
            query.append(URLQueryItem(name: "xuids", value: xuids.joined(separator: ",")))
        }
        if offset > 0, scope != .around {
            query.append(URLQueryItem(name: "offset", value: String(offset)))
        }
        return try await get("v1/leaderboards/\(Self.hex(title))/\(segment(board))", query: query)
    }

    // MARK: Lobbies and recent players

    private struct Lobbies: Decodable { var lobbies: [LiveLobby] }
    private struct RecentPlayers: Decodable { var players: [LiveRecentPlayer] }
    private struct Met: Encodable {
        var titleId: String
        var xuids: [String]
    }

    public func lobbies(title: UInt32? = nil, joinableOnly: Bool = false) async throws -> [LiveLobby] {
        var query: [URLQueryItem] = []
        if let title {
            query.append(URLQueryItem(name: "title_id", value: Self.hex(title)))
        }
        if joinableOnly {
            query.append(URLQueryItem(name: "joinable", value: "1"))
        }
        let answer: Lobbies = try await get("v1/lobbies", query: query)
        return answer.lobbies
    }

    public func lobby(code: String) async throws -> LiveLobby { try await get("v1/lobbies/code/\(segment(code))") }

    public func openLobby(_ offer: LiveLobbyOffer) async throws -> LiveLobby {
        try await call("POST", "v1/lobbies", body: offer)
    }

    /// Send this every 15 seconds, also without a change: the server drops a lobby after 45.
    public func updateLobby(_ id: String, _ change: LiveLobbyChange = LiveLobbyChange()) async throws -> LiveLobby {
        try await call("PATCH", "v1/lobbies/\(segment(id))", body: change)
    }

    public func closeLobby(_ id: String) async throws {
        try await send("DELETE", "v1/lobbies/\(segment(id))", body: nil as Int?)
    }

    public func recentPlayers() async throws -> [LiveRecentPlayer] {
        let answer: RecentPlayers = try await get("v1/recent-players")
        return answer.players
    }

    public func reportRecentPlayers(title: UInt32, xuids: [String]) async throws {
        try await send("POST", "v1/recent-players", body: Met(titleId: Self.hex(title), xuids: xuids))
    }

    // MARK: Cloud saves

    private struct Upload: Encodable {
        var data: String
        var nonce: String
        var sha256: String
        var ifVersion: Int?
    }

    private struct Download: Decodable {
        var version: Int
        var nonce: String
        var sha256: String
        var data: String
    }

    public func saves() async throws -> LiveSaves { try await get("v1/saves") }

    /// `replacing` is the version this save follows, 0 for an empty slot. If another device was faster, the error's
    /// code is `version_conflict`. With nil it replaces whatever is there.
    public func putSave(_ save: Data, title: UInt32, slot: String, replacing version: Int?,
                        cipher: SaveCipher) async throws -> LiveSave {
        let (data, nonce) = try cipher.encrypt(save)
        return try await call("PUT", "v1/saves/\(Self.hex(title))/\(segment(slot))",
                              body: Upload(data: data.base64EncodedString(), nonce: nonce.hex,
                                           sha256: SHA256.hash(data: data).hex, ifVersion: version))
    }

    public func save(title: UInt32, slot: String, cipher: SaveCipher) async throws -> (data: Data, version: Int) {
        let answer: Download = try await get("v1/saves/\(Self.hex(title))/\(segment(slot))")
        guard let data = Data(base64Encoded: answer.data), let nonce = Data(hex: answer.nonce),
              SHA256.hash(data: data).hex == answer.sha256.lowercased() else {
            throw URLError(.cannotDecodeContentData)
        }
        return (try cipher.decrypt(data, nonce: nonce), answer.version)
    }

    public func deleteSave(title: UInt32, slot: String) async throws {
        try await send("DELETE", "v1/saves/\(Self.hex(title))/\(segment(slot))", body: nil as Int?)
    }

    // MARK: Signing in

    /// The account's XUID.
    public func signIn() async throws -> String { try await validSession().xuid }

    private struct Challenge: Decodable { var nonce: String }
    private struct Proof: Encodable {
        var nonce: String
        var publicKey: String
        var signature: String
    }

    private struct Verified: Decodable {
        var token: String
        var expiresInS: Int
        var xuid: String
    }

    private func validSession() async throws -> Session {
        if let session, session.expires > Date() {
            return session
        }
        // Calls that come at the same time wait for the same sign-in.
        if let signingIn {
            return try await signingIn.value
        }
        let task = Task { try await newSession() }
        signingIn = task
        defer { signingIn = nil }
        let new = try await task.value
        session = new
        return new
    }

    private func newSession() async throws -> Session {
        let challenge: Challenge = try await decode(perform("POST", "v1/auth/challenge", [], nil, token: nil))
        let text = XenonLiveIdentity.challenge(audience: audience, nonce: challenge.nonce, xuid: identity.xuid)
        let proof = Proof(nonce: challenge.nonce, publicKey: identity.publicKey.hex,
                          signature: try identity.sign(text).hex)
        let verified: Verified = try await decode(
            perform("POST", "v1/auth/verify", [], encoder.encode(proof), token: nil))
        // A minute early, so that a token does not expire on its way.
        return Session(token: verified.token, xuid: verified.xuid,
                       expires: Date(timeIntervalSinceNow: Double(verified.expiresInS - 60)))
    }

    // MARK: HTTP

    static func hex(_ title: UInt32) -> String { String(format: "%08x", title) }

    private nonisolated func segment(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._"))) ?? ""
    }

    private func get<Answer: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> Answer {
        try decode(await authorized("GET", path, query, nil))
    }

    private func call<Body: Encodable, Answer: Decodable>(_ method: String, _ path: String,
                                                          body: Body) async throws -> Answer {
        try decode(await authorized(method, path, [], encoder.encode(body)))
    }

    private func send<Body: Encodable>(_ method: String, _ path: String, body: Body?) async throws {
        _ = try await authorized(method, path, [], body.map { try encoder.encode($0) })
    }

    private func decode<Answer: Decodable>(_ data: Data) throws -> Answer {
        try decoder.decode(Answer.self, from: data)
    }

    private func authorized(_ method: String, _ path: String, _ query: [URLQueryItem], _ body: Data?) async throws -> Data {
        let token = try await validSession().token
        do {
            return try await perform(method, path, query, body, token: token)
        } catch let error as XenonLiveError where error.status == 401 {
            // The server may have a new signing key. Another call may have signed in again already.
            if session?.token == token {
                session = nil
            }
            return try await perform(method, path, query, body, token: validSession().token)
        }
    }

    private func perform(_ method: String, _ path: String, _ query: [URLQueryItem], _ body: Data?,
                         token: String?) async throws -> Data {
        let base = url.absoluteString.hasSuffix("/") ? url.absoluteString : url.absoluteString + "/"
        guard var parts = URLComponents(string: base + path) else { throw URLError(.badURL) }
        if !query.isEmpty {
            parts.queryItems = query
        }
        guard let address = parts.url else { throw URLError(.badURL) }
        var request = URLRequest(url: address, timeoutInterval: 20)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await transport.send(request)
        guard (200..<300).contains(response.statusCode) else {
            struct Failure: Decodable { var error: LiveErrorBody }
            let failure = try? decoder.decode(Failure.self, from: data).error
            throw XenonLiveError(status: response.statusCode, code: failure?.code ?? "",
                                 message: failure?.message ?? "The server answered with status \(response.statusCode).",
                                 retryAfter: response.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init))
        }
        return data
    }
}
