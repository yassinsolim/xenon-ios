import Foundation
import Metal
import MetalKit
import QuartzCore
import XenonShaders
import os
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Draws a finished frame to a display: scaling, tone mapping and the optional filters.
public final class PresentPipeline {
    private let device: any MTLDevice
    private let library: any MTLLibrary
    private var states: [MTLPixelFormat: any MTLRenderPipelineState] = [:]

    public init(device: any MTLDevice, library: (any MTLLibrary)? = nil) throws {
        self.device = device
        self.library = try library ?? XenonShaders.makeLibrary(device: device)
    }

    public static func uniforms(source: CGSize, display: CGSize, settings: XenonSettings, headroom: Float = 1,
                                sourceIsHDR: Bool, sourceIsGammaEncoded: Bool) -> xenon_present_uniforms {
        let geometry = PresentGeometry(image: source, display: display, mode: settings.aspectMode)
        return xenon_present_uniforms(
            clip_scale: (Float(geometry.clipScale.width), Float(geometry.clipScale.height)),
            uv_scale: (Float(geometry.visible.width), Float(geometry.visible.height)),
            uv_offset: (Float(geometry.visible.minX), Float(geometry.visible.minY)),
            source_size: (Float(source.width), Float(source.height)),
            exposure: 1, headroom: headroom, sharpness: Float(settings.sharpness), crt: Float(settings.crt),
            tonemap: sourceIsHDR ? 1 : 0, source_gamma_encoded: sourceIsGammaEncoded ? 1 : 0)
    }

    /// Clears the first color attachment of `pass` to black and draws `source` on it.
    public func encode(_ source: any MTLTexture, uniforms: xenon_present_uniforms, pass: MTLRenderPassDescriptor,
                       in commands: any MTLCommandBuffer) throws {
        guard let target = pass.colorAttachments[0].texture else { return }
        let state = try state(for: target.pixelFormat)
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(state)
        withUnsafeBytes(of: uniforms) {
            encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 0)
            encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0)
        }
        encoder.setFragmentTexture(source, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
    }

    private func state(for format: MTLPixelFormat) throws -> any MTLRenderPipelineState {
        if let state = states[format] {
            return state
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "xenos_present_tonemap_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: "xenos_present_tonemap_fragment")
        descriptor.colorAttachments[0].pixelFormat = format
        let state = try device.makeRenderPipelineState(descriptor: descriptor)
        states[format] = state
        return state
    }
}

/// Where the title's thread leaves its newest frame. Any thread may use it.
public final class FrameMailbox: @unchecked Sendable {
    private struct State {
        var texture: (any MTLTexture)?
        var isNew = false
        var statistics = FrameStatistics()
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    public init() {}

    /// nil only counts a frame that the title presented itself.
    public func submit(_ texture: (any MTLTexture)?, at time: Double = CACurrentMediaTime()) {
        state.withLockUnchecked {
            $0.statistics.addFrame(at: time)
            if let texture {
                $0.texture = texture
                $0.isNew = true
            }
        }
    }

    /// The newest frame, if there is one that was not taken, or any with `again`.
    public func take(again: Bool = false) -> (any MTLTexture)? {
        state.withLockUnchecked { state in
            defer { state.isNew = false }
            return state.isNew || again ? state.texture : nil
        }
    }

    public var summary: FrameStatistics.Summary { state.withLockUnchecked { $0.statistics }.summary }
}

/// Shows a title's frames, at a rate and resolution that fit the power mode and the temperature.
@MainActor
public final class XenonMetalRenderer: NSObject, MTKViewDelegate {
    public let device: any MTLDevice
    public let mailbox = FrameMailbox()
    public private(set) var target = FrameTarget(mode: .balanced, thermalState: .nominal, displayRate: 60)
    public private(set) var thermalState = ProcessInfo.processInfo.thermalState
    /// Called when `target` or `thermalState` changes.
    public var onTargetChanged: (() -> Void)?

    public var settings = XenonSettings() {
        didSet {
            needsRedraw = true
            configure()
        }
    }

    private let queue: any MTLCommandQueue
    private let pipeline: PresentPipeline
    /// Not more than three frames on their way to the display.
    private let inFlight = DispatchSemaphore(value: 3)
    private weak var view: MTKView?
    private var needsRedraw = true
    private var thermalObserver: (any NSObjectProtocol)?

    public enum SetupError: LocalizedError {
        case noMetal
        public var errorDescription: String? { "This device has no GPU that Metal can use." }
    }

    public init(device: (any MTLDevice)? = MTLCreateSystemDefaultDevice()) throws {
        guard let device, let queue = device.makeCommandQueue() else { throw SetupError.noMetal }
        self.device = device
        self.queue = queue
        pipeline = try PresentPipeline(device: device)
        super.init()
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.configure() }
            }
    }

    deinit {
        if let thermalObserver {
            NotificationCenter.default.removeObserver(thermalObserver)
        }
    }

    /// With `titleDraws` the view only lends its layer, and never draws.
    public func attach(to view: MTKView, titleDraws: Bool) {
        self.view = view
        view.device = device
        view.framebufferOnly = true
        view.autoResizeDrawable = true
        view.enableSetNeedsDisplay = false
        view.isPaused = titleDraws
        view.delegate = titleDraws ? nil : self
        (view.layer as? CAMetalLayer)?.maximumDrawableCount = 3
        configure()
    }

    /// Takes the current power mode, temperature and display into account.
    public func configure() {
        let thermal = ProcessInfo.processInfo.thermalState
        let new = FrameTarget(mode: settings.powerMode, thermalState: thermal, displayRate: displayRate)
        let changed = new != target || thermal != thermalState
        target = new
        thermalState = thermal
        if let view {
            view.preferredFramesPerSecond = new.rate
            let hdr = settings.hdr && view.delegate != nil
            view.colorPixelFormat = hdr ? .rgba16Float : .bgra8Unorm_srgb
            if let layer = view.layer as? CAMetalLayer {
                layer.wantsExtendedDynamicRangeContent = hdr
                layer.colorspace = CGColorSpace(name: hdr ? CGColorSpace.extendedLinearSRGB : CGColorSpace.sRGB)
            }
        }
        if changed {
            onTargetChanged?()
        }
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        needsRedraw = true
        configure() // the view may have moved to another display
    }

    public func draw(in view: MTKView) {
        // Without a new frame the last one stays on the display, and the GPU sleeps.
        guard let source = mailbox.take(again: needsRedraw) else { return }
        inFlight.wait()
        guard let commands = queue.makeCommandBuffer(), let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable else {
            inFlight.signal()
            needsRedraw = true
            return
        }
        needsRedraw = false
        let semaphore = inFlight
        commands.addCompletedHandler { _ in semaphore.signal() }
        let hdrSource = Self.isHDR(source.pixelFormat)
        let uniforms = PresentPipeline.uniforms(
            source: CGSize(width: source.width, height: source.height), display: view.drawableSize,
            settings: settings, headroom: settings.hdr ? headroom : 1, sourceIsHDR: hdrSource,
            sourceIsGammaEncoded: !hdrSource && !Self.isSRGB(source.pixelFormat))
        try? pipeline.encode(source, uniforms: uniforms, pass: pass, in: commands)
        commands.present(drawable)
        commands.commit()
    }

    static func isHDR(_ format: MTLPixelFormat) -> Bool {
        [.rgba16Float, .rgba32Float, .rg11b10Float, .rgb9e5Float].contains(format)
    }

    static func isSRGB(_ format: MTLPixelFormat) -> Bool {
        [.rgba8Unorm_srgb, .bgra8Unorm_srgb].contains(format)
    }

    #if os(iOS)
    private var displayRate: Int { (view?.window?.screen ?? UIScreen.main).maximumFramesPerSecond }
    private var headroom: Float { Float(view?.window?.screen.currentEDRHeadroom ?? 1) }
    #else
    private var displayRate: Int { (view?.window?.screen ?? NSScreen.main)?.maximumFramesPerSecond ?? 60 }
    private var headroom: Float { Float(view?.window?.screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1) }
    #endif
}
