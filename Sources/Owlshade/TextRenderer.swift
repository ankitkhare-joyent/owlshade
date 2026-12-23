import Metal
import QuartzCore
import simd

/// Brightness of each kind of pixel; see Shaders.swift.
struct ShadeParams: Equatable {
    var background: Float
    var picture: Float
    var text: Float
    var border: Float = 0
    var chalk: Float = 0
}

/// Encodes the shader passes. Not thread safe: use one per queue.
final class TextRenderer {
    static let format = MTLPixelFormat.bgra8Unorm
    let device: MTLDevice
    let queue: MTLCommandQueue
    private let analyze: MTLComputePipelineState, findCores: MTLComputePipelineState
    private let border: MTLRenderPipelineState
    private var borders: MTLTexture? // kept in on-chip memory only
    private let sample: MTLComputePipelineState
    private var cells: MTLBuffer?, icons: MTLBuffer?, iconMap = IconMap()
    private let trace: MTLComputePipelineState
    private let findMarks: MTLComputePipelineState
    private let spread: [MTLComputePipelineState]
    private let shade: MTLRenderPipelineState
    private var tiles: MTLBuffer?, pages: MTLBuffer?, cores: MTLBuffer?, flats: MTLBuffer?, lines: MTLBuffer?, shapes: [MTLBuffer] = []
    private let marks: MTLBuffer // corner marks of QR codes
    private(set) var codes: [SIMD4<Float>] = []
    /// Codes found by a slower search, kept for as long as their place looks the same.
    private var held: [(box: SIMD4<Float>, looks: [SIMD4<Float>])] = []
    private var pageMap = PageMap()
    /// Milliseconds spent finding backgrounds on the GPU and the CPU.
    private(set) var analysis = (gpu: 0.0, cpu: 0.0)
    private var size = (0, 0)
    private static let tile = PageMap.tile

    init(device: MTLDevice) throws {
        guard let queue = device.makeCommandQueue() else { throw AppError("No Metal command queue") }
        self.device = device
        self.queue = queue
        guard let marks = device.makeBuffer(length: 4 + 256 * 12, options: .storageModeShared) else { throw AppError("No Metal buffer") }
        self.marks = marks
        let library = try device.makeLibrary(source: shaderSource, options: nil)
        analyze = try device.makeComputePipelineState(function: library.makeFunction(name: "analyzeTiles")!)
        findCores = try device.makeComputePipelineState(function: library.makeFunction(name: "findCores")!)
        sample = try device.makeComputePipelineState(function: library.makeFunction(name: "sampleCells")!)
        trace = try device.makeComputePipelineState(function: library.makeFunction(name: "traceLines")!)
        findMarks = try device.makeComputePipelineState(function: library.makeFunction(name: "findMarks")!)
        spread = try ["spreadAcross", "spreadDown"].map { try device.makeComputePipelineState(function: library.makeFunction(name: $0)!) }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "shadeVertex")
        d.fragmentFunction = library.makeFunction(name: "shadeFragment")
        d.colorAttachments[0].pixelFormat = Self.format
        d.colorAttachments[1].pixelFormat = .r8Unorm
        shade = try device.makeRenderPipelineState(descriptor: d)
        d.fragmentFunction = library.makeFunction(name: "borderFragment")
        border = try device.makeRenderPipelineState(descriptor: d)
    }

    /// Finds the backgrounds in a frame. Waits for the GPU, about a millisecond.
    func analyze(_ source: MTLTexture) {
        let width = (source.width + Self.tile - 1) / Self.tile, height = (source.height + Self.tile - 1) / Self.tile
        if size != (source.width, source.height) {
            size = (source.width, source.height)
            let bytes = width * height * MemoryLayout<SIMD4<Float>>.stride
            tiles = device.makeBuffer(length: bytes, options: .storageModeShared)
            pages = device.makeBuffer(length: bytes * 2, options: .storageModeShared)
            lines = device.makeBuffer(length: width * height * 128, options: .storageModeShared)
            let count = ((source.width + 7) / 8) * ((source.height + 7) / 8)
            cells = device.makeBuffer(length: count * 4, options: .storageModeShared)
            icons = device.makeBuffer(length: count, options: .storageModeShared)
            cores = device.makeBuffer(length: bytes, options: .storageModePrivate)
            flats = device.makeBuffer(length: bytes, options: .storageModePrivate)
            shapes = (0..<2).compactMap { _ in device.makeBuffer(length: bytes * 2, options: .storageModePrivate) }
        }
        guard let tiles, let pages, let lines, let cells, let icons, let buffer = queue.makeCommandBuffer(),
              let e = buffer.makeComputeCommandEncoder() else { return }
        e.setComputePipelineState(analyze)
        e.setTexture(source, index: 0)
        e.setBuffer(tiles, offset: 0, index: 0)
        e.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                          threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        e.setComputePipelineState(trace)
        e.setBuffer(lines, offset: 0, index: 0)
        e.setBuffer(tiles, offset: 0, index: 1)
        e.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                          threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        marks.contents().storeBytes(of: 0, as: UInt32.self)
        e.setComputePipelineState(findMarks)
        e.setBuffer(tiles, offset: 0, index: 0)
        e.setBuffer(marks, offset: 0, index: 1)
        for spacing in [5, 32] as [Int32] { // small codes, then large ones
            var spacing = spacing
            e.setBytes(&spacing, length: 4, index: 2)
            e.dispatchThreads(MTLSize(width: source.width / Int(spacing) + 1, height: source.height / Int(spacing) + 1, depth: 1),
                              threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        }
        let across = (source.width + 7) / 8, down = (source.height + 7) / 8
        e.setComputePipelineState(sample)
        e.setBuffer(cells, offset: 0, index: 0)
        e.dispatchThreads(MTLSize(width: across, height: down, depth: 1),
                          threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        e.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        let floats = marks.contents().advanced(by: 4).assumingMemoryBound(to: Float.self)
        codes = Codes.find((0..<min(256, Int(marks.contents().load(as: UInt32.self)))).map {
            SIMD3(floats[$0 * 3], floats[$0 * 3 + 1], floats[$0 * 3 + 2])
        })
        held.removeAll { code in
            let now = looks(in: code.box)
            return now.count != code.looks.count || zip(now, code.looks).contains { simd_reduce_max(simd_abs($0 - $1)) > 0.02 }
        }
        codes = Array((codes + held.map(\.box)).prefix(Codes.most))
        let start = CACurrentMediaTime()
        defer { analysis = ((buffer.gpuEndTime - buffer.gpuStartTime) * 1000, (CACurrentMediaTime() - start) * 1000) }
        // Unrelated searches, so they can share the wait.
        let tile = tiles.contents().assumingMemoryBound(to: SIMD4<Float>.self), line = lines.contents().assumingMemoryBound(to: SIMD8<UInt8>.self)
        let page = pages.contents().assumingMemoryBound(to: SIMD4<Float>.self)
        let cell = cells.contents().assumingMemoryBound(to: SIMD4<UInt8>.self), icon = icons.contents().assumingMemoryBound(to: UInt8.self)
        DispatchQueue.concurrentPerform(iterations: 2) { turn in
            if turn == 0 {
                pageMap.update(tile, lines: line, width: width, height: height, out: page)
            } else {
                iconMap.update(cell, width: across, height: down, out: icon)
            }
        }
    }

    /// Protects codes found in the frame analysed last. False if there's nothing new.
    func hold(_ boxes: [SIMD4<Float>]) -> Bool {
        let fresh = boxes.filter { box in !held.contains { simd_reduce_max(simd_abs($0.box - box)) < 24 } }
        held += fresh.map { ($0, looks(in: $0)) }
        codes = Array((codes + fresh).prefix(Codes.most))
        return !fresh.isEmpty
    }

    /// The tiles well inside a box, which is enough to notice that it changed.
    private func looks(in box: SIMD4<Float>) -> [SIMD4<Float>] {
        guard let tiles else { return [] }
        let t = Float(Self.tile), width = (size.0 + Self.tile - 1) / Self.tile, height = (size.1 + Self.tile - 1) / Self.tile
        let all = tiles.contents().assumingMemoryBound(to: SIMD4<Float>.self)
        let x0 = max(0, Int(box.x / t) + 1), x1 = min(width, Int(box.z / t)), y0 = max(0, Int(box.y / t) + 1), y1 = min(height, Int(box.w / t))
        guard x0 < x1, y0 < y1 else { return [] }
        return (y0..<y1).flatMap { y in (x0..<x1).map { all[y * width + $0] } }
    }

    /// Needs `analyze` first, but not again when only the sliders moved.
    func encode(_ buffer: MTLCommandBuffer, source: MTLTexture, target: MTLTexture, params: ShadeParams) {
        guard let tiles, let pages, let cores, let flats, let icons, shapes.count == 2, size == (source.width, source.height) else { return }
        if let e = buffer.makeComputeCommandEncoder() {
            e.setComputePipelineState(findCores)
            e.setTexture(source, index: 0)
            e.setBuffer(pages, offset: 0, index: 0)
            e.setBuffer(cores, offset: 0, index: 1)
            e.setBuffer(tiles, offset: 0, index: 2)
            e.setBuffer(flats, offset: 0, index: 3)
            let cells = MTLSize(width: (source.width + 7) / 8, height: (source.height + 7) / 8, depth: 1)
            let group = MTLSize(width: 8, height: 8, depth: 1)
            e.dispatchThreads(cells, threadsPerThreadgroup: group)
            for (i, input) in [cores, shapes[0]].enumerated() {
                e.setComputePipelineState(spread[i])
                e.setBuffer(input, offset: 0, index: 0)
                e.setBuffer(shapes[i], offset: 0, index: 1)
                e.setBuffer(flats, offset: 0, index: 2)
                e.setBuffer(icons, offset: 0, index: 3)
                e.dispatchThreads(cells, threadsPerThreadgroup: group)
            }
            e.endEncoding()
        }
        if borders?.width != target.width || borders?.height != target.height {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: target.width, height: target.height, mipmapped: false)
            d.usage = .renderTarget
            d.storageMode = .memoryless
            borders = device.makeTexture(descriptor: d)
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[1].texture = borders
        pass.colorAttachments[1].loadAction = .clear
        pass.colorAttachments[1].storeAction = .dontCare
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        if let e = buffer.makeRenderCommandEncoder(descriptor: pass) {
            var p = params
            e.setFragmentTexture(source, index: 0)
            e.setFragmentBuffer(tiles, offset: 0, index: 1)
            e.setFragmentBuffer(pages, offset: 0, index: 2)
            e.setFragmentBuffer(cores, offset: 0, index: 3)
            e.setFragmentBuffer(flats, offset: 0, index: 4)
            e.setFragmentBuffer(shapes[1], offset: 0, index: 5)
            // Matches Codes in the shader: count, level, padding, boxes.
            var boxes = [SIMD4<Float>](repeating: .zero, count: Codes.most + 1)
            boxes[0] = SIMD4(Float(bitPattern: UInt32(codes.count)), max(params.picture, 0.35), 0, 0)
            for (i, box) in codes.enumerated() { boxes[i + 1] = box }
            e.setFragmentBytes(boxes, length: boxes.count * 16, index: 6)
            e.setFragmentBytes(&p, length: MemoryLayout<ShadeParams>.stride, index: 0)
            if params.border > 0 {
                e.setRenderPipelineState(border)
                e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
            e.setRenderPipelineState(shade)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.endEncoding()
        }
    }
}

struct AppError: LocalizedError, CustomStringConvertible {
    let description: String
    var errorDescription: String? { description }
    init(_ s: String) { description = s }
}
