import Metal
import XCTest
@testable import XenonIOS

final class DisplayTests: XCTestCase {
    func testFitFillAndUltrawide() {
        let image = CGSize(width: 1280, height: 720)
        let phone = CGSize(width: 2556, height: 1179) // 2.17:1
        let fit = PresentGeometry(image: image, display: phone, mode: .fit)
        XCTAssertEqual(fit.clipScale.width, 0.82, accuracy: 0.001)
        XCTAssertEqual(fit.clipScale.height, 1)
        XCTAssertEqual(fit.visible, CGRect(x: 0, y: 0, width: 1, height: 1))
        let fill = PresentGeometry(image: image, display: phone, mode: .fill)
        XCTAssertEqual(fill.clipScale, CGSize(width: 1, height: 1))
        XCTAssertEqual(fill.visible.height, 0.82, accuracy: 0.001)
        XCTAssertEqual(fill.visible.midY, 0.5, accuracy: 1e-9)
        let tablet = PresentGeometry(image: image, display: CGSize(width: 1024, height: 768), mode: .fit)
        XCTAssertEqual(tablet.clipScale.height, 0.75, accuracy: 1e-9)

        let wide = RenderSize(display: phone, scale: 1, mode: .ultrawide)
        XCTAssertEqual(wide.height, 720)
        XCTAssertEqual(wide.width, 1560)
        XCTAssertEqual(wide.horizontalFOVScale, 1.2195, accuracy: 0.0001)
        XCTAssertEqual(RenderSize(display: CGSize(width: 1024, height: 768), scale: 1.5, mode: .ultrawide),
                       RenderSize(display: phone, scale: 1.5, mode: .fit), "never narrower than 16:9")
    }

    func testRateFollowsHeatAndDisplay() {
        func rate(_ mode: PowerMode, _ thermal: ProcessInfo.ThermalState, _ display: Int) -> Int {
            FrameTarget(mode: mode, thermalState: thermal, displayRate: display).rate
        }
        XCTAssertEqual(rate(.proMotion, .nominal, 120), 120)
        XCTAssertEqual(rate(.proMotion, .nominal, 60), 60)
        XCTAssertEqual(rate(.proMotion, .serious, 120), 60)
        XCTAssertEqual(rate(.balanced, .serious, 120), 40)
        XCTAssertEqual(rate(.balanced, .critical, 120), 30)
        XCTAssertEqual(rate(.cool, .nominal, 120), 40)
        XCTAssertEqual(rate(.cool, .nominal, 60), 30, "40 does not divide 60")
        XCTAssertEqual(FrameTarget(mode: .balanced, thermalState: .critical, displayRate: 60).renderScale, 0.75)
    }

    func testFrameStatistics() {
        var statistics = FrameStatistics(capacity: 200)
        XCTAssertEqual(statistics.summary, .init())
        var time = 10.0
        statistics.addFrame(at: time)
        for frame in 1...400 {
            time += frame % 100 == 0 ? 0.1 : 0.01
            statistics.addFrame(at: time)
        }
        XCTAssertEqual(statistics.summary.onePercentLow, 10, accuracy: 0.01)
        XCTAssertEqual(statistics.summary.frameMilliseconds, 10.9, accuracy: 0.01)
        statistics.addFrame(at: time) // no time passed
        XCTAssertEqual(statistics.summary.frameMilliseconds, 10.9, accuracy: 0.01)
        XCTAssertGreaterThan(memoryFootprint() ?? 0, 1 << 20)
    }

    func testMailboxGivesEachFrameOnce() throws {
        let mailbox = FrameMailbox()
        XCTAssertNil(mailbox.take(again: true))
        let gpu = try GPU()
        let (one, two) = (try gpu.texture(.r8Unorm, 1, 1), try gpu.texture(.r8Unorm, 1, 1))
        mailbox.submit(one, at: 1)
        mailbox.submit(two, at: 1.5)
        mailbox.submit(nil, at: 2)
        XCTAssertTrue(mailbox.take() === two)
        XCTAssertNil(mailbox.take())
        XCTAssertTrue(mailbox.take(again: true) === two)
        XCTAssertEqual(mailbox.summary.framesPerSecond, 2)
    }

    // MARK: Shaders against the C++ reference

    func testUntiling() throws {
        let gpu = try GPU()
        let compute = try XenosCompute(device: gpu.device)
        for log in UInt32(0)...4 {
            for endian in [XENON_ENDIAN_NONE, XENON_ENDIAN_8IN16, XENON_ENDIAN_8IN32, XENON_ENDIAN_16IN32] {
                let bytes = 1 << Int(log)
                let (width, height) = (45, 37)
                var params = xenon_untile_params()
                params.width_blocks = UInt32(width)
                params.height_blocks = UInt32(height)
                params.pitch_blocks = 64
                params.log2_bytes_per_block = log
                params.endian = UInt32(endian.rawValue)
                params.source_size = UInt32(64 * 64 * bytes)
                params.dest_row_bytes = UInt32(width * bytes)
                let source = (0..<64 * 64 * bytes).map { UInt8(truncatingIfNeeded: $0 &* 167 &+ $0 >> 8) }
                var expected = [UInt8](repeating: 0, count: width * height * bytes)
                XCTAssertTrue(xenon_untile_2d(&params, source, &expected, expected.count))

                let input = try gpu.buffer(source)
                let texture = try gpu.texture(XCTUnwrap(XenosCompute.storageFormat(bytesPerBlock: bytes)), width, height)
                try gpu.run { try compute.untile(params, from: input, to: texture, in: $0) }
                XCTAssertEqual(gpu.read(texture, bytesPerPixel: bytes), expected, "\(bytes) bytes, endian \(endian.rawValue)")

                if log >= 2 {
                    let output = try gpu.buffer([UInt8](repeating: 0, count: expected.count))
                    try gpu.run { try compute.untile(params, from: input, to: output, in: $0) }
                    XCTAssertEqual(gpu.read(output), expected)
                }
            }
        }
    }

    func testBlockDecompression() throws {
        let gpu = try GPU()
        let compute = try XenosCompute(device: gpu.device)
        for format in [XENON_FORMAT_DXT1, XENON_FORMAT_DXT2_3, XENON_FORMAT_DXT4_5, XENON_FORMAT_DXN, XENON_FORMAT_DXT5A] {
            var info = xenon_format_info()
            XCTAssertTrue(xenon_format_describe(UInt32(format), &info))
            let size = Int(info.bytes_per_block)
            let (columns, rows) = (16, 8)
            var random = SeededRandom(seed: UInt64(format))
            let blocks = (0..<columns * rows * size).map { _ in UInt8.random(in: 0...255, using: &random) }
            let (width, height) = (columns * 4 - 1, rows * 4 - 2) // the last blocks are cut
            var expected = [UInt8](repeating: 0, count: width * height * 4)
            for block in 0..<columns * rows {
                var texels = [UInt8](repeating: 0, count: 64)
                XCTAssertTrue(xenon_bc_decode(UInt32(format), Array(blocks[block * size..<(block + 1) * size]), size, &texels))
                for texel in 0..<16 {
                    let (x, y) = (block % columns * 4 + texel % 4, block / columns * 4 + texel / 4)
                    if x < width, y < height {
                        expected.replaceSubrange((y * width + x) * 4..<(y * width + x + 1) * 4, with: texels[texel * 4..<texel * 4 + 4])
                    }
                }
            }
            let params = xenon_bcn_params(width: UInt32(width), height: UInt32(height),
                                          source_row_bytes: UInt32(columns * size), gpu_format: UInt32(format))
            let texture = try gpu.texture(.rgba8Unorm, width, height)
            try gpu.run { try compute.unpack(params, from: gpu.buffer(blocks), to: texture, in: $0) }
            XCTAssertEqual(gpu.read(texture, bytesPerPixel: 4), expected, String(cString: info.name))
        }
    }

    func testEndianSwap() throws {
        let gpu = try GPU()
        let compute = try XenosCompute(device: gpu.device)
        let buffer = try gpu.buffer([1, 2, 3, 4, 5, 6, 7, 8] as [UInt8])
        try gpu.run { try compute.swapEndian(XENON_ENDIAN_8IN32, words: 2, from: buffer, to: buffer, in: $0) }
        XCTAssertEqual(gpu.read(buffer), [4, 3, 2, 1, 8, 7, 6, 5])
        XCTAssertThrowsError(try gpu.run {
            try compute.swapEndian(XENON_ENDIAN_8IN32, words: 3, from: buffer, to: buffer, in: $0)
        })
    }

    func testEdramResolve() throws {
        let gpu = try GPU()
        let compute = try XenosCompute(device: gpu.device)
        var random = SeededRandom(seed: 360)
        let words = (0..<Int(XENON_EDRAM_SIZE) / 4).map { _ in UInt32.random(in: 0 ... .max, using: &random) }
        let edram = try gpu.buffer(words)
        for samples in UInt32(0)...2 {
            for format in [XENON_EDRAM_8_8_8_8, XENON_EDRAM_8_8_8_8_GAMMA, XENON_EDRAM_2_10_10_10, XENON_EDRAM_2_10_10_10_FLOAT] {
                let (width, height) = (170, 50)
                var params = xenon_edram_resolve_params()
                params.base_tile = 2040 // wraps
                params.pitch_tiles = xenon_edram_pitch_tiles(UInt32(width), samples)
                params.log2_samples = samples
                params.format = UInt32(format.rawValue)
                params.width = UInt32(width)
                params.height = UInt32(height)
                params.exponent_bias = -1
                var expected = [Float](repeating: 0, count: width * height * 4)
                XCTAssertTrue(xenon_edram_resolve(&params, words, &expected, expected.count))
                let texture = try gpu.texture(.rgba32Float, width, height)
                try gpu.run { try compute.resolve(params, edram: edram, to: texture, in: $0) }
                let pixels = gpu.read(texture, bytesPerPixel: 16).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                let worst = zip(pixels, expected).map { abs($0 - $1) / max($1, 1) }.max() ?? 1
                XCTAssertLessThan(worst, 1e-5, "\(1 << samples)x, format \(format.rawValue)")
            }
        }
    }

    func testPresenting() throws {
        let gpu = try GPU()
        let pipeline = try PresentPipeline(device: gpu.device)
        // Left half red, right half green; sRGB values in a plain format.
        let source = try gpu.texture(.rgba8Unorm, 32, 18)
        let pixels = (0..<32 * 18).flatMap { $0 % 32 < 16 ? [188, 0, 0, 255] : [0, 255, 0, 255] as [UInt8] }
        source.replace(region: MTLRegionMake2D(0, 0, 32, 18), mipmapLevel: 0, withBytes: pixels, bytesPerRow: 32 * 4)

        func show(_ settings: XenonSettings, hdr: Bool = false) throws -> (Int, Int) -> [UInt8] {
            let target = try gpu.texture(.rgba8Unorm_srgb, 64, 64)
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            let uniforms = PresentPipeline.uniforms(
                source: CGSize(width: 32, height: 18), display: CGSize(width: 64, height: 64), settings: settings,
                sourceIsHDR: hdr, sourceIsGammaEncoded: true)
            try gpu.run { try pipeline.encode(source, uniforms: uniforms, pass: pass, in: $0) }
            let bytes = gpu.read(target, bytesPerPixel: 4)
            return { x, y in Array(bytes[(y * 64 + x) * 4..<(y * 64 + x) * 4 + 4]) }
        }

        let fit = try show(XenonSettings())
        XCTAssertEqual(fit(8, 4), [0, 0, 0, 255], "a bar")
        XCTAssertEqual(Int(fit(8, 32)[0]), 188, accuracy: 1, "gamma goes there and back")
        XCTAssertEqual(fit(56, 32), [0, 255, 0, 255])
        var settings = XenonSettings()
        settings.aspectMode = .fill
        XCTAssertEqual(Int(try show(settings)(8, 4)[0]), 188, accuracy: 1)
        settings.sharpness = 1
        XCTAssertEqual(Int(try show(settings)(8, 32)[0]), 188, accuracy: 1, "no change in a flat area")
        settings.crt = 1
        XCTAssertLessThan(try show(settings)(8, 32)[0], 188)
        XCTAssertNotEqual(try show(XenonSettings(), hdr: true)(8, 32)[0], 188, "tone mapped")
    }

    // MARK: A whole title

    @MainActor
    func testRunsAPort() async throws {
        final class Seen: @unchecked Sendable {
            var path = ""
            var size = [UInt32]()
        }
        let seen = Seen()
        var port = xenon_port()
        port.abi = UInt32(XENON_PORT_ABI)
        port.title_id = 0x5445_5354
        port.name = UnsafePointer(strdup("Test"))
        port.user = Unmanaged.passRetained(seen).toOpaque()
        port.request_stop = { _ in }
        port.run = { launch, user in
            guard let launch = launch?.pointee, let user, let device = launch.metal_device else { return 1 }
            let seen = Unmanaged<Seen>.fromOpaque(user).takeUnretainedValue()
            seen.path = String(cString: launch.game_path)
            seen.size = [launch.render_width, launch.render_height]
            let metal = Unmanaged<AnyObject>.fromOpaque(device).takeUnretainedValue() as! any MTLDevice
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 8, height: 8, mipmapped: false)
            guard let texture = metal.makeTexture(descriptor: descriptor) else { return 2 }
            launch.submit_frame(launch.host, Unmanaged.passUnretained(texture as AnyObject).toOpaque())
            xenon_pacer_swap_wait(launch.pacer, 1)
            return launch.metal_layer == nil ? 42 : 3
        }
        XCTAssertTrue(xenon_port_register(&port))

        let folder = try temporaryFolder()
        let disc = folder.appending(path: "Disc")
        try FileManager.default.createDirectory(at: disc, withIntermediateDirectories: true)
        try Fixtures.executable(titleID: port.title_id).write(to: disc.appending(path: "Default.xex"))
        let game = try GameLibrary(directory: folder.appending(path: "Library")).add(disc)
        XCTAssertEqual(game.name, "Test", "named by its port")

        let renderer = try XenonMetalRenderer()
        let session = PortSession()
        try session.start(game, layer: nil, renderer: renderer, display: CGSize(width: 1920, height: 1080), xam: Xam(),
                          content: folder)
        XCTAssertThrowsError(try session.start(game, layer: nil, renderer: renderer, display: .zero))
        for _ in 0..<500 where session.phase == .running {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(session.phase, .ended(42))
        XCTAssertEqual(URL(filePath: seen.path).lastPathComponent, "Disc")
        XCTAssertEqual(seen.size, [1920, 1080])
        XCTAssertEqual(renderer.mailbox.take()?.width, 8)
    }
}

extension XCTestCase {
    func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }
}

struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 { // SplitMix64
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ z >> 30) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ z >> 27) &* 0x94D0_49BB_1331_11EB
        return z ^ z >> 31
    }
}

struct GPU {
    let device: any MTLDevice
    let queue: any MTLCommandQueue

    init() throws {
        device = try XCTUnwrap(MTLCreateSystemDefaultDevice(), "these tests need a GPU")
        queue = try XCTUnwrap(device.makeCommandQueue())
    }

    func buffer<T>(_ values: [T]) throws -> any MTLBuffer {
        try XCTUnwrap(values.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) })
    }

    func texture(_ format: MTLPixelFormat, _ width: Int, _ height: Int) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        if format == .rgba8Unorm_srgb {
            descriptor.usage = [.shaderRead, .renderTarget]
        }
        return try XCTUnwrap(device.makeTexture(descriptor: descriptor))
    }

    func run(_ encode: (any MTLCommandBuffer) throws -> Void) throws {
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        try encode(commands)
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw error }
    }

    func read(_ texture: any MTLTexture, bytesPerPixel: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: texture.width * texture.height * bytesPerPixel)
        texture.getBytes(&bytes, bytesPerRow: texture.width * bytesPerPixel,
                         from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        return bytes
    }

    func read(_ buffer: any MTLBuffer) -> [UInt8] {
        Array(UnsafeRawBufferPointer(start: buffer.contents(), count: buffer.length))
    }
}
