@_exported import CXenonCore
import Foundation

/// The text in a fixed-size C array.
func string<T>(fixed value: T) -> String {
    withUnsafeBytes(of: value) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
}

/// What the header of a content package says.
public struct ContentPackage: Equatable, Sendable {
    public enum ReadError: LocalizedError, Equatable {
        case unreadable, notAPackage, truncatedHeader, badHeader, incomplete

        init?(_ result: xenon_package_result) {
            switch result {
            case XENON_PACKAGE_OK: return nil
            case XENON_PACKAGE_UNREADABLE: self = .unreadable
            case XENON_PACKAGE_NOT_A_PACKAGE: self = .notAPackage
            case XENON_PACKAGE_TRUNCATED_HEADER: self = .truncatedHeader
            case XENON_PACKAGE_INCOMPLETE: self = .incomplete
            default: self = .badHeader
            }
        }

        public var errorDescription: String? {
            let result = switch self {
            case .unreadable: XENON_PACKAGE_UNREADABLE
            case .notAPackage: XENON_PACKAGE_NOT_A_PACKAGE
            case .truncatedHeader: XENON_PACKAGE_TRUNCATED_HEADER
            case .badHeader: XENON_PACKAGE_BAD_HEADER
            case .incomplete: XENON_PACKAGE_INCOMPLETE
            }
            return String(cString: xenon_package_result_text(result))
        }
    }

    public var titleID: UInt32
    public var contentType: UInt32
    public var displayName: String
    public var titleName: String
    public var publisher: String
    public var contentSize: UInt64
    /// Where the PNG is in the file.
    public var thumbnail: Range<UInt64>?

    public var contentTypeName: String { String(cString: xenon_content_type_name(contentType)) }

    public init(contentsOf url: URL) throws {
        var info = xenon_package_info()
        if let error = ReadError(xenon_package_inspect_file(url.path(percentEncoded: false), &info)) {
            throw error
        }
        self.init(info)
    }

    /// `data` is the start of a file that is `fileSize` bytes long.
    public init(header data: Data, fileSize: UInt64) throws {
        var info = xenon_package_info()
        let result = data.withUnsafeBytes { xenon_package_inspect($0.baseAddress, $0.count, fileSize, &info) }
        if let error = ReadError(result) {
            throw error
        }
        self.init(info)
    }

    private init(_ info: xenon_package_info) {
        titleID = info.title_id
        contentType = info.content_type
        displayName = string(fixed: info.display_name)
        titleName = string(fixed: info.title_name)
        publisher = string(fixed: info.publisher)
        contentSize = info.content_size
        if info.thumbnail_size > 0 {
            thumbnail = UInt64(info.thumbnail_offset)..<UInt64(info.thumbnail_offset) + UInt64(info.thumbnail_size)
        }
    }
}

extension ContentPackage {
    /// Why a package was not unpacked. Nothing is left of the attempt.
    public struct UnpackError: LocalizedError, Equatable {
        let code: UInt32

        init(_ result: xenon_package_result) { code = UInt32(result.rawValue) }

        public var errorDescription: String? { String(cString: xenon_package_result_text(xenon_package_result(rawValue: .init(code)))) }
    }

    public struct Unpacked: Equatable, Sendable {
        public var files: Int
        public var bytes: UInt64
    }

    /// Where a title looks for the package's files below its content root.
    func contentPath(fileName: String) -> String {
        String(format: "Content/%08X/%08X/", titleID, contentType) + fileName
    }

    /// Checks the whole package at `url`, then writes its files to `directory`, which must not exist. Takes a while for
    /// a large one. Not more than `maxBytes` are written.
    @discardableResult
    public static func unpack(_ url: URL, to directory: URL, maxBytes: UInt64) throws -> Unpacked {
        var info = xenon_unpack_info()
        let result = xenon_package_unpack_file(url.path(percentEncoded: false), directory.path(percentEncoded: false),
                                               maxBytes, &info)
        guard result == XENON_PACKAGE_OK else { throw UnpackError(result) }
        return Unpacked(files: Int(info.files), bytes: info.bytes)
    }
}

/// 4 GiB of guest address space, big-endian. An address that is not committed gives nil or false.
public final class GuestMemory {
    let handle: OpaquePointer

    public init?() {
        guard let handle = xenon_memory_create() else { return nil }
        self.handle = handle
    }

    deinit { xenon_memory_destroy(handle) }

    public var base: UnsafeMutablePointer<UInt8> { xenon_memory_base(handle) }
    public var pageSize: Int { xenon_memory_page_size(handle) }

    public func commit(_ address: UInt32, size: UInt64) -> Bool { xenon_memory_commit(handle, address, size) }
    public func decommit(_ address: UInt32, size: UInt64) -> Bool { xenon_memory_decommit(handle, address, size) }

    public func readUInt16(_ address: UInt32) -> UInt16? {
        var value: UInt16 = 0
        return xenon_memory_read_u16(handle, address, &value) ? value : nil
    }

    public func readUInt32(_ address: UInt32) -> UInt32? {
        var value: UInt32 = 0
        return xenon_memory_read_u32(handle, address, &value) ? value : nil
    }

    public func write(_ value: UInt16, to address: UInt32) -> Bool { xenon_memory_write_u16(handle, address, value) }
    public func write(_ value: UInt32, to address: UInt32) -> Bool { xenon_memory_write_u32(handle, address, value) }
}

public struct Achievement: Identifiable, Equatable, Sendable {
    public var id: UInt32
    public var gamerscore: UInt32
    public var name: String
    public var detail: String

    public init(id: UInt32, gamerscore: UInt32, name: String, detail: String) {
        self.id = id
        self.gamerscore = gamerscore
        self.name = name
        self.detail = detail
    }
}

/// The host's side of a title's XAM calls. The C functions behind it take a lock, so any thread may use it.
public final class Xam: @unchecked Sendable {
    public static let shared = Xam(handle: xenon_xam_shared(), owned: false)

    public let handle: OpaquePointer
    private let owned: Bool

    private init(handle: OpaquePointer, owned: Bool) {
        self.handle = handle
        self.owned = owned
    }

    public convenience init() { self.init(handle: xenon_xam_create(), owned: true) }

    deinit {
        if owned {
            xenon_xam_destroy(handle)
        }
    }

    public func setGamepad(_ gamepad: xenon_gamepad?, user: UInt32) {
        if var gamepad {
            xenon_xam_set_gamepad(handle, user, &gamepad)
        } else {
            xenon_xam_set_gamepad(handle, user, nil)
        }
    }

    public func vibration(user: UInt32) -> xenon_vibration {
        var vibration = xenon_vibration()
        xenon_xam_get_vibration(handle, user, &vibration)
        return vibration
    }

    public func nextToast() -> Achievement? {
        var toast = xenon_achievement()
        guard xenon_xam_next_toast(handle, &toast) else { return nil }
        return Achievement(id: toast.id, gamerscore: toast.gamerscore, name: string(fixed: toast.name),
                           detail: string(fixed: toast.description))
    }

    /// For the next title: forgets achievements and mounts, then marks `unlocked` as earned before.
    public func reset(unlocked: [UInt32]) {
        xenon_xam_reset_title(handle)
        _ = unlocked.withUnsafeBufferPointer {
            xenon_xam_restore_achievements(handle, $0.baseAddress, UInt32($0.count))
        }
    }

    /// The lobby the title should join when its network code is ready. Call it after `reset`. False if the lobby does
    /// not say how to join in the way the protocol asks for.
    public func setJoin(_ lobby: LiveLobby) -> Bool {
        func copy<T>(_ text: String?, to field: inout T) -> Bool {
            let bytes = Array((text ?? "").utf8)
            return withUnsafeMutableBytes(of: &field) { field in
                guard bytes.count < field.count, !bytes.contains(0) else { return false }
                field.copyBytes(from: bytes)
                return true
            }
        }
        var join = xenon_join()
        guard let version = UInt32(exactly: lobby.networkVersion), copy(lobby.lobbyCode, to: &join.lobby_code),
              copy(lobby.joinToken, to: &join.join_token), copy(lobby.xsessionInfo, to: &join.xsession_info) else { return false }
        join.network_version = version
        return xenon_xam_set_join(handle, &join) == UInt32(XENON_ERROR_SUCCESS)
    }

    public func setContentRoot(_ url: URL) -> Bool {
        xenon_xam_set_content_root(handle, url.path(percentEncoded: false)) == UInt32(XENON_ERROR_SUCCESS)
    }
}
