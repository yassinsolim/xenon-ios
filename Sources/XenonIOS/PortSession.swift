import Foundation
import Observation
import Metal
import QuartzCore

/// Runs a linked port on its own thread.
@MainActor @Observable
public final class PortSession {
    public enum Phase: Equatable {
        case idle
        case running
        case ended(Int32)
    }

    public enum LaunchError: LocalizedError, Equatable {
        case noPort(String)
        case noFiles
        case busy
        case noContentDirectory
        case badLobby

        public var errorDescription: String? {
            switch self {
            case .noPort(let title): "This build of the launcher has no port for title \(title)."
            case .noFiles: "The game's files were moved or deleted. Remove it from the library and add it again."
            case .busy: "The last title has not ended yet."
            case .noContentDirectory: "The folder for saves cannot be made."
            case .badLobby: "This lobby does not say how to join it."
            }
        }
    }

    public private(set) var phase = Phase.idle

    @ObservationIgnored private var port: xenon_port?
    @ObservationIgnored private var pacer: OpaquePointer?

    public init() {}

    /// What the title's thread needs, and what has to live as long as it runs.
    private final class Context: @unchecked Sendable {
        let port: xenon_port
        let files: URL
        let content: URL
        let scoped: Bool
        let layer: CAMetalLayer?
        let device: any MTLDevice
        let size: RenderSize
        let xam: Xam
        let pacer: OpaquePointer
        let mailbox: FrameMailbox

        init(port: xenon_port, files: URL, content: URL, scoped: Bool, layer: CAMetalLayer?, device: any MTLDevice,
             size: RenderSize, xam: Xam, pacer: OpaquePointer, mailbox: FrameMailbox) {
            self.port = port
            self.files = files
            self.content = content
            self.scoped = scoped
            self.layer = layer
            self.device = device
            self.size = size
            self.xam = xam
            self.pacer = pacer
            self.mailbox = mailbox
        }

        func run() -> Int32 {
            files.path(percentEncoded: false).withCString { game in
                content.path(percentEncoded: false).withCString { content in
                    var launch = xenon_port_launch()
                    launch.game_path = game
                    launch.content_path = content
                    launch.metal_layer = layer.map { Unmanaged.passUnretained($0).toOpaque() }
                    launch.metal_device = Unmanaged.passUnretained(device as AnyObject).toOpaque()
                    launch.render_width = UInt32(size.width)
                    launch.render_height = UInt32(size.height)
                    launch.horizontal_fov_scale = Float(size.horizontalFOVScale)
                    launch.xam = xam.handle
                    launch.pacer = pacer
                    launch.host = Unmanaged.passUnretained(mailbox).toOpaque()
                    launch.submit_frame = { host, texture in
                        guard let host else { return }
                        let mailbox = Unmanaged<FrameMailbox>.fromOpaque(host).takeUnretainedValue()
                        mailbox.submit(texture.flatMap {
                            Unmanaged<AnyObject>.fromOpaque($0).takeUnretainedValue() as? any MTLTexture
                        })
                    }
                    return withExtendedLifetime(self) { port.run(&launch, port.user) }
                }
            }
        }
    }

    /// `layer` is for a port that draws itself. `lobby` is for its network code; see `xenon_xam_take_join`.
    public func start(_ game: Game, joining lobby: LiveLobby? = nil, layer: CAMetalLayer?, renderer: XenonMetalRenderer,
                      display: CGSize, xam: Xam = .shared, content: URL = .documentsDirectory) throws {
        guard phase != .running else { throw LaunchError.busy }
        guard let port = game.port else { throw LaunchError.noPort(game.titleIDText) }
        guard let files = try? GameLibrary.resolve(game) else { throw LaunchError.noFiles }
        xam.reset(unlocked: game.earned.map(\.id))
        guard xam.setContentRoot(content) else { throw LaunchError.noContentDirectory }
        if let lobby, !xam.setJoin(lobby) { throw LaunchError.badLobby }

        let settings = renderer.settings
        let pacer = xenon_pacer_create(UInt32(renderer.target.rate))!
        let ownsLayer = port.flags & UInt32(XENON_PORT_OWNS_LAYER) != 0
        let context = Context(
            port: port, files: files, content: content, scoped: files.startAccessingSecurityScopedResource(),
            layer: ownsLayer ? layer : nil, device: renderer.device,
            size: RenderSize(display: display, scale: settings.resolutionScale * renderer.target.renderScale,
                             mode: settings.aspectMode),
            xam: xam, pacer: pacer, mailbox: renderer.mailbox)
        self.port = port
        self.pacer = pacer
        phase = .running

        let thread = Thread { [weak self] in
            let result = context.run()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if context.scoped {
                        context.files.stopAccessingSecurityScopedResource()
                    }
                    self?.pacer = nil
                    self?.port = nil
                    xenon_pacer_destroy(context.pacer)
                    self?.phase = .ended(result)
                }
            }
        }
        thread.name = "Title \(game.titleIDText)"
        thread.stackSize = 8 << 20
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Follows the renderer's target, for example when the device gets hot.
    public func setRate(_ rate: Int) {
        if let pacer {
            xenon_pacer_set_rate(pacer, UInt32(rate))
        }
    }

    /// Asks the title to end. `phase` changes when it did.
    public func requestStop() {
        if let port {
            port.request_stop?(port.user)
        }
    }
}
