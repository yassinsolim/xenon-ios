import XCTest
@testable import XenonIOS

@MainActor
final class LibraryTests: XCTestCase {
    func testAddsFoldersAndPackages() throws {
        let folder = try temporaryFolder()
        let store = folder.appending(path: "Library")
        let library = GameLibrary(directory: store)
        let disc = folder.appending(path: "My Disc")
        try FileManager.default.createDirectory(at: disc, withIntermediateDirectories: true)
        XCTAssertThrowsError(try library.add(disc)) { XCTAssertEqual($0 as? ImportError, .noExecutable) }
        try Data("MZ".utf8).write(to: disc.appending(path: "default.xex"))
        XCTAssertThrowsError(try library.add(disc)) { XCTAssertEqual($0 as? ImportError, .badExecutable) }
        try Fixtures.executable().write(to: disc.appending(path: "default.xex"))
        let game = try library.add(disc)
        XCTAssertEqual(game.name, "My Disc")
        XCTAssertEqual(game.titleID, Fixtures.titleID)
        XCTAssertThrowsError(try library.add(disc)) { XCTAssertEqual($0 as? ImportError, .alreadyAdded("My Disc")) }

        let package = folder.appending(path: "ABCDEF")
        try Fixtures.package(name: "Example Arcade").write(to: package)
        XCTAssertEqual(try library.add(package).name, "Example Arcade")
        XCTAssertThrowsError(try library.add(disc.appending(path: "default.xex"))) {
            XCTAssertEqual($0 as? ContentPackage.ReadError, .notAPackage)
        }

        try library.update(game.id) { $0.earned = [EarnedAchievement(id: 1, gamerscore: 20, name: "One", unlockedAt: .now)] }
        let again = GameLibrary(directory: store)
        XCTAssertEqual(again.games.map(\.name), ["My Disc", "Example Arcade"])
        XCTAssertEqual(again.games.first?.gamerscore, 20)
        XCTAssertEqual(try GameLibrary.resolve(again.games[0]).lastPathComponent, "My Disc")
        try again.remove(game.id)
        XCTAssertEqual(GameLibrary(directory: store).games.count, 1)
    }

    func testADamagedListIsKeptAside() throws {
        let folder = try temporaryFolder()
        try Data("{".utf8).write(to: folder.appending(path: "library.json"))
        XCTAssertTrue(GameLibrary(directory: folder).games.isEmpty)
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path())
        XCTAssertEqual(left.count, 1)
        XCTAssertTrue(left[0].hasPrefix("library.json.damaged"))
    }
}
