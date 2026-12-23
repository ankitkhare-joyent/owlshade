import Metal

struct ShadeParams: Equatable {
    var shade: Float
    var textLevel: Float
    var contrast: Float
    var pad: Float = 0
}

/// Encodes the two shader passes. Not thread safe: use one per queue.
final class TextRenderer {
    static let format = MTLPixelFormat.bgra8Unorm
    let device: MTLDevice
    let queue: MTLCommandQueue
    private let analyze: MTLComputePipelineState
    private let shade: MTLRenderPipelineState
    private var tiles: MTLTexture?

    init(device: MTLDevice) throws {
        guard let queue = device.makeCommandQueue() else { throw AppError("No Metal command queue") }
        self.device = device
        self.queue = queue
        let library = try device.makeLibrary(source: shaderSource, options: nil)
        analyze = try device.makeComputePipelineState(function: library.makeFunction(name: "analyzeTiles")!)
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "shadeVertex")
        d.fragmentFunction = library.makeFunction(name: "shadeFragment")
        d.colorAttachments[0].pixelFormat = Self.format
        shade = try device.makeRenderPipelineState(descriptor: d)
    }

    /// `reanalyze` is false when only the sliders moved and the screen didn't.
    func encode(_ buffer: MTLCommandBuffer, source: MTLTexture, target: MTLTexture,
                params: ShadeParams, reanalyze: Bool) {
        let w = (source.width + 15) / 16, h = (source.height + 15) / 16
        var needsAnalysis = reanalyze
        if tiles?.width != w || tiles?.height != h {
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            tiles = device.makeTexture(descriptor: d)
            needsAnalysis = true
        }
        if needsAnalysis, let e = buffer.makeComputeCommandEncoder() {
            e.setComputePipelineState(analyze)
            e.setTexture(source, index: 0)
            e.setTexture(tiles, index: 1)
            e.dispatchThreads(MTLSize(width: w, height: h, depth: 1),
                              threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            e.endEncoding()
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        if let e = buffer.makeRenderCommandEncoder(descriptor: pass) {
            var p = params
            e.setRenderPipelineState(shade)
            e.setFragmentTexture(source, index: 0)
            e.setFragmentTexture(tiles, index: 1)
            e.setFragmentBytes(&p, length: MemoryLayout<ShadeParams>.stride, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.endEncoding()
        }
    }
}

struct AppError: Error, CustomStringConvertible {
    let description: String
    init(_ s: String) { description = s }
}
