import Metal
import XenonShaders

/// The Xenos compute shaders, for a port's own texture cache.
public final class XenosCompute {
    public enum Failure: Error { case unsupportedFormat, badParameters, noEncoder }

    public let device: any MTLDevice
    private let untile: any MTLComputePipelineState
    private let untileToBuffer: any MTLComputePipelineState
    private let swap: any MTLComputePipelineState
    private let unpack: any MTLComputePipelineState
    private let resolve: any MTLComputePipelineState

    public init(device: any MTLDevice, library: (any MTLLibrary)? = nil) throws {
        let library = try library ?? XenonShaders.makeLibrary(device: device)
        func pipeline(_ name: String) throws -> any MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw XenonShaders.LoadError.missingFunction(name) }
            return try device.makeComputePipelineState(function: function)
        }
        self.device = device
        untile = try pipeline("xenos_untile_2d")
        untileToBuffer = try pipeline("xenos_untile_2d_buffer")
        swap = try pipeline("xenos_endian_swap_u32")
        unpack = try pipeline("xenos_bcn_unpack_rgba8")
        resolve = try pipeline("xenos_edram_msaa_resolve")
    }

    /// An unsigned integer format with blocks of this size. Make a texture view of it in the real format.
    public static func storageFormat(bytesPerBlock: Int) -> MTLPixelFormat? {
        switch bytesPerBlock {
        case 1: .r8Uint
        case 2: .r16Uint
        case 4: .r32Uint
        case 8: .rg32Uint
        case 16: .rgba32Uint
        default: nil
        }
    }

    /// Tiled guest memory to a texture of `storageFormat`.
    public func untile(_ params: xenon_untile_params, from source: any MTLBuffer, offset: Int = 0,
                       to texture: any MTLTexture, in commands: any MTLCommandBuffer) throws {
        try check(params, source, offset)
        guard texture.pixelFormat == Self.storageFormat(bytesPerBlock: 1 << params.log2_bytes_per_block) else {
            throw Failure.unsupportedFormat
        }
        try encode(untile, params, width: params.width_blocks, height: params.height_blocks, in: commands) {
            $0.setBuffer(source, offset: offset, index: 0)
            $0.setTexture(texture, index: 0)
        }
    }

    /// Tiled guest memory to rows in a buffer, for compressed blocks. Blocks have at least 4 bytes.
    public func untile(_ params: xenon_untile_params, from source: any MTLBuffer, offset: Int = 0,
                       to buffer: any MTLBuffer, in commands: any MTLCommandBuffer) throws {
        try check(params, source, offset)
        guard params.log2_bytes_per_block >= 2, params.dest_row_bytes % 4 == 0,
              params.dest_row_bytes >= params.width_blocks << params.log2_bytes_per_block,
              buffer.length >= Int(params.dest_row_bytes) * Int(params.height_blocks) else {
            throw Failure.badParameters
        }
        try encode(untileToBuffer, params, width: params.width_blocks, height: params.height_blocks, in: commands) {
            $0.setBuffer(source, offset: offset, index: 0)
            $0.setBuffer(buffer, offset: 0, index: 2)
        }
    }

    /// Reorders the bytes of `words` 32-bit words. Both buffers may be the same.
    public func swapEndian(_ endian: xenon_endian, words: Int, from source: any MTLBuffer, to dest: any MTLBuffer,
                           in commands: any MTLCommandBuffer) throws {
        guard words > 0, source.length >= words * 4, dest.length >= words * 4 else { throw Failure.badParameters }
        let params = xenon_endian_swap_params(word_count: UInt32(words), endian: UInt32(endian.rawValue))
        try encode(swap, params, width: params.word_count, height: 1, in: commands) {
            $0.setBuffer(source, offset: 0, index: 0)
            $0.setBuffer(dest, offset: 0, index: 2)
        }
    }

    /// Linear compressed blocks to an RGBA8 texture, for GPUs that cannot sample them.
    public func unpack(_ params: xenon_bcn_params, from source: any MTLBuffer, to texture: any MTLTexture,
                       in commands: any MTLCommandBuffer) throws {
        var format = xenon_format_info()
        guard xenon_format_describe(params.gpu_format, &format), format.block_width == 4 else {
            throw Failure.unsupportedFormat
        }
        let columns = (params.width + 3) / 4
        let rows = (params.height + 3) / 4
        guard columns > 0, rows > 0, params.source_row_bytes % 4 == 0,
              params.source_row_bytes >= columns * format.bytes_per_block,
              source.length >= Int(params.source_row_bytes) * Int(rows) else {
            throw Failure.badParameters
        }
        try encode(unpack, params, width: columns, height: rows, in: commands) {
            $0.setBuffer(source, offset: 0, index: 0)
            $0.setTexture(texture, index: 0)
        }
    }

    /// A color surface in the 10 MiB of `edram` to a texture, one value for each pixel.
    public func resolve(_ params: xenon_edram_resolve_params, edram: any MTLBuffer, to texture: any MTLTexture,
                        in commands: any MTLCommandBuffer) throws {
        guard edram.length >= Int(XENON_EDRAM_SIZE), params.log2_samples <= 2, params.pitch_tiles > 0,
              params.width > 0, params.height > 0 else {
            throw Failure.badParameters
        }
        try encode(resolve, params, width: params.width, height: params.height, in: commands) {
            $0.setBuffer(edram, offset: 0, index: 0)
            $0.setTexture(texture, index: 0)
        }
    }

    private func check(_ params: xenon_untile_params, _ source: any MTLBuffer, _ offset: Int) throws {
        guard params.width_blocks > 0, params.height_blocks > 0, params.pitch_blocks >= params.width_blocks,
              params.log2_bytes_per_block <= 4, offset >= 0, params.source_offset % 4 == 0,
              source.length - offset >= Int(params.source_size) else {
            throw Failure.badParameters
        }
    }

    private func encode<Params>(_ pipeline: any MTLComputePipelineState, _ params: Params, width: UInt32,
                                height: UInt32, in commands: any MTLCommandBuffer,
                                bind: (any MTLComputeCommandEncoder) -> Void) throws {
        guard let encoder = commands.makeComputeCommandEncoder() else { throw Failure.noEncoder }
        encoder.setComputePipelineState(pipeline)
        withUnsafeBytes(of: params) { encoder.setBytes($0.baseAddress!, length: $0.count, index: 1) }
        bind(encoder)
        let across = pipeline.threadExecutionWidth
        encoder.dispatchThreads(MTLSize(width: Int(width), height: Int(height), depth: 1),
                                threadsPerThreadgroup: MTLSize(
                                    width: across, height: pipeline.maxTotalThreadsPerThreadgroup / across, depth: 1))
        encoder.endEncoding()
    }
}
