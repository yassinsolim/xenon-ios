import CryptoKit
import XCTest
@testable import XenonIOS

/// A xenon-live server with what these tests need, which checks signatures as the real one does.
private final class FakeServer: XenonLiveTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var nonces: Set<String> = []
    private var seen: [URLRequest] = []
    private var signIns = 0
    private var valid = ""
    private var answers: [String: (Int, String)] = [:]

    let audience = "example.org"

    var requests: [URLRequest] { lock.withLock { seen } }
    var signInCount: Int { lock.withLock { signIns } }
    func answer(_ call: String, _ body: String, status: Int = 200) { lock.withLock { answers[call] = (status, body) } }
    func forgetTokens() { lock.withLock { valid = "" } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        await Task.yield()
        let (status, body, headers) = lock.withLock { reply(request) }
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }

    private func reply(_ request: URLRequest) -> (Int, String, [String: String]) {
        seen.append(request)
        let path = request.url!.path()
        switch path {
        case "/social/v1/auth/challenge":
            let nonce = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.hex
            nonces.insert(nonce)
            return (200, #"{"nonce":"\#(nonce)","expires_in_s":60}"#, [:])
        case "/social/v1/auth/verify":
            guard let proof = try? JSONDecoder().decode([String: String].self, from: request.httpBody ?? Data()),
                  let nonce = proof["nonce"], nonces.remove(nonce) != nil,
                  let point = Data(hex: proof["public_key"] ?? ""), let raw = Data(hex: proof["signature"] ?? ""),
                  let key = try? P256.Signing.PublicKey(x963Representation: point),
                  let signature = try? P256.Signing.ECDSASignature(rawRepresentation: raw) else {
                return (400, "{}", [:])
            }
            let xuid = "0009" + SHA256.hash(data: point).prefix(6).hex
            let text = "xenon-live-auth-v1\n\(audience)\n\(nonce)\n\(xuid)"
            guard key.isValidSignature(signature, for: Data(text.utf8)) else {
                return (401, #"{"error":{"code":"bad_signature","message":"no"}}"#, [:])
            }
            signIns += 1
            valid = "v1.\(xuid).\(signIns)"
            return (200, #"{"token":"\#(valid)","expires_in_s":86400,"new":true,"xuid":"\#(xuid)","gamertag":"P","friend_code":"7K3Q-M0X1"}"#, [:])
        default:
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer \(valid)", !valid.isEmpty else {
                return (401, #"{"error":{"code":"unauthorized","message":"sign in"}}"#, [:])
            }
            guard let (status, body) = answers["\(request.httpMethod!) \(path)"] else {
                return (404, #"{"error":{"code":"not_found","message":"no such thing"}}"#, [:])
            }
            return (status, body, status == 429 ? ["Retry-After": "10"] : [:])
        }
    }
}

final class LiveClientTests: XCTestCase {
    private let server = FakeServer()

    private func client(audience: String = "example.org") -> XenonLiveClient {
        XenonLiveClient(url: URL(string: "https://example.org/social")!, audience: audience, identity: XenonLiveIdentity(),
                        transport: server)
    }

    private static let card = #"""
    {"xuid":"0009aabbccddeeff","gamertag":"Player M0X1","friend_code":"7K3Q-M0X1","online":true,"status":"online",
     "avatar_id":7,"presence":null,"motto":"Sideways","bio":"","zone":"recreation","created_at":null,"gamerscore":50,
     "is_friend":false,"new_in_a_later_version":1,"recent_games":[{"title_id":"58455042","title_name":"Example Racer",
     "last_played_at":1798600500,"unlocked_count":2,"gamerscore":50}]}
    """#

    func testSignsInOnceForCallsAtTheSameTime() async throws {
        server.answer("GET /social/v1/profile", Self.card)
        server.answer("GET /social/v1/friends", #"{"friends":[],"incoming":[],"outgoing":[],"blocked":[]}"#)
        let client = client()
        async let card = client.myCard()
        async let friends = client.friends()
        let (mine, all) = try await (card, friends)
        XCTAssertEqual(mine.recentGames.first?.titleName, "Example Racer")
        XCTAssertNil(mine.createdAt)
        XCTAssertTrue(all.friends.isEmpty)
        XCTAssertEqual(server.signInCount, 1)
        let xuid = try await client.signIn()
        XCTAssertEqual(xuid, client.identity.xuid)
        XCTAssertEqual(server.signInCount, 1)
    }

    func testSignsInAgainWhenTheTokenIsRefused() async throws {
        server.answer("GET /social/v1/profile", Self.card)
        let client = client()
        _ = try await client.myCard()
        server.forgetTokens()
        _ = try await client.myCard()
        XCTAssertEqual(server.signInCount, 2)
    }

    func testAnotherAudienceIsRefused() async {
        do {
            _ = try await client(audience: "evil.example").signIn()
            XCTFail("signed in")
        } catch {
            XCTAssertEqual((error as? XenonLiveError)?.code, "bad_signature")
        }
    }

    func testErrorsSayWhatTheServerSaid() async {
        server.answer("GET /social/v1/friends", #"{"error":{"code":"rate_limited","message":"slow down"}}"#, status: 429)
        do {
            _ = try await client().friends()
            XCTFail("no error")
        } catch {
            XCTAssertEqual(error as? XenonLiveError,
                           XenonLiveError(status: 429, code: "rate_limited", message: "slow down", retryAfter: 10))
        }
    }

    func testAchievements() async throws {
        server.answer("POST /social/v1/achievements/unlock", #"""
        {"results":[{"title_id":"58455042","id":1,"already_unlocked":false,"awarded":10,"rarity_pct":100.0},
         {"title_id":"58455042","id":99,"error":{"code":"unknown_achievement","message":"no"}}],"gamerscore":60}
        """#)
        let results = try await client().unlock([LiveUnlock(titleId: "58455042", id: 1, gamerscore: 10, unlockedAt: 5),
                                                 LiveUnlock(titleId: "58455042", id: 99)])
        XCTAssertEqual(results.results.map { $0.error?.code }, [nil, "unknown_achievement"])
        let body = try XCTUnwrap(server.requests.last?.httpBody)
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [[String: Any]])
        XCTAssertEqual(sent[0]["title_id"] as? String, "58455042")
        XCTAssertEqual(sent[0]["unlocked_at"] as? Int, 5)
        XCTAssertEqual(sent[1].keys.sorted(), ["id", "title_id"], "what is not known is left out")

        server.answer("GET /social/v1/achievements/58455042/compare/7K3Q-M0X1", #"""
        {"title_id":"58455042","title_name":null,"total_count":null,"total_gamerscore":null,
         "me":{"xuid":"1","gamertag":"Me","friend_code":"A","avatar_id":1,"unlocked_count":1,"gamerscore":10},
         "other":{"xuid":"2","gamertag":"You","friend_code":"B","avatar_id":1,"unlocked_count":0,"gamerscore":0},
         "achievements":[{"id":1,"name":null,"description":null,"gamerscore":10,"secret":false,"rarity_pct":50,"me":1798600000,"other":null}]}
        """#)
        let comparison = try await client().compareAchievements(title: 0x5845_5042, with: "7K3Q-M0X1")
        XCTAssertEqual(comparison.me.gamertag, "Me")
        XCTAssertEqual(comparison.achievements.first?.me, 1_798_600_000)
        XCTAssertNil(comparison.achievements.first?.other)
    }

    func testLeaderboardAndLobbies() async throws {
        server.answer("GET /social/v1/leaderboards/58455042/lap.harbor", #"""
        {"title_id":"58455042","title_name":"Example Racer","board_id":"lap.harbor","mode":"best_low","scope":"players",
         "total_entries":120,"my_rank":null,"entries":[{"rank":1,"xuid":"0009aabbccddeeff","gamertag":"A","friend_code":"B",
         "avatar_id":0,"score":81007,"stats":{"car_id":7,"tags":["wet",null,true]},"updated_at":1798600000}]}
        """#)
        let board = try await client().leaderboard(title: 0x5845_5042, board: "lap.harbor", scope: .players(["1", "2"]), limit: 10)
        XCTAssertEqual(board.mode, .bestLow)
        XCTAssertEqual(board.entries[0].stats, ["car_id": .number(7), "tags": .array([.string("wet"), .null, .bool(true)])])
        XCTAssertEqual(server.requests.last?.url?.query(), "limit=10&scope=players&xuids=1,2")

        server.answer("GET /social/v1/lobbies", #"""
        {"lobbies":[{"lobby_id":"x","lobby_code":"7K3Q-M0X1","host":{"xuid":"1","gamertag":"H","friend_code":"C"},
         "host_avatar_id":3,"title_id":"58455042","title_name":null,"network_version":1,"players":1,"max_players":8,
         "joinable":true,"private":false,"join_token":"relay","xsession_info":null,"expires_in_s":45}]}
        """#)
        let lobbies = try await client().lobbies(title: 0x5845_5042, joinableOnly: true)
        XCTAssertEqual(lobbies.first?.joinToken, "relay")
        XCTAssertEqual(server.requests.last?.url?.query(), "title_id=58455042&joinable=1")
    }

    func testSavesAreEncrypted() async throws {
        let view = #""title_id":"58455042","title_name":null,"slot":"slot1","version":3,"size":1,"updated_at":1,"nonce":"","sha256":"""#
        server.answer("PUT /social/v1/saves/58455042/slot1", "{\(view)}")
        let cipher = SaveCipher()
        let client = client()
        let save = Data("progress".utf8)
        let stored = try await client.putSave(save, title: 0x5845_5042, slot: "slot1", replacing: 0, cipher: cipher)
        XCTAssertEqual(stored.version, 3)
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(server.requests.last?.httpBody)) as? [String: Any])
        let data = try XCTUnwrap(sent["data"] as? String), nonce = try XCTUnwrap(sent["nonce"] as? String)
        let hash = try XCTUnwrap(sent["sha256"] as? String)
        XCTAssertEqual(sent["if_version"] as? Int, 0)
        XCTAssertEqual(nonce.count, 24)
        let bytes = try XCTUnwrap(Data(base64Encoded: data))
        XCTAssertEqual(bytes.count, save.count + 16)
        XCTAssertNil(bytes.range(of: save))

        server.answer("GET /social/v1/saves/58455042/slot1", #"{"version":3,"nonce":"\#(nonce)","sha256":"\#(hash)","data":"\#(data)"}"#)
        let back = try await client.save(title: 0x5845_5042, slot: "slot1", cipher: cipher)
        XCTAssertEqual(back.data, save)
        do {
            _ = try await client.save(title: 0x5845_5042, slot: "slot1", cipher: SaveCipher())
            XCTFail("opened with another key")
        } catch {}
    }

    func testHex() {
        XCTAssertEqual(Data(hex: "00fFa0"), Data([0, 255, 160]))
        XCTAssertNil(Data(hex: "0"))
        XCTAssertNil(Data(hex: "zz"))
        XCTAssertEqual(XenonLiveIdentity().publicKey.count, 65)
    }
}
