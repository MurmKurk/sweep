import AppKit
import CoreVideo
@preconcurrency import Metal
import QuartzCore
import SweepCore

/// Draws the world with Metal: into the window, or into a picture when no window is open.
@MainActor
final class StageRenderer {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let sheet: MTLRenderPipelineState
    private let shadow: MTLRenderPipelineState
    private let flake: MTLRenderPipelineState
    private let empty: MTLTexture
    private var cells: [String: MTLBuffer] = [:]
    private let spare = BufferPool()

    nonisolated static let format = MTLPixelFormat.bgra8Unorm
    nonisolated static let colours = CGColorSpace(name: CGColorSpace.displayP3)!

    /// A photo on the graphics card, and how far it has faded in.
    struct Photo {
        var texture: MTLTexture
        var shown = 0.0
        /// Quarter turns, for video frames that come out of the camera on their side.
        var turns = 0
        /// Keeps the memory of a video frame alive.
        var owner: AnyObject?
        var aspect: Double {
            let a = Double(texture.width) / Double(max(1, texture.height))
            return turns % 2 == 0 ? a : 1 / a
        }
        var isLarge: Bool { max(texture.width, texture.height) > StageRenderer.small }
    }
    /// Longest side of a photo that is only seen in a pile.
    nonisolated static let small = 512
    private(set) var photos: [String: Photo] = [:]

    /// Nil on a machine without Metal.
    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        do {
            let library = try device.makeLibrary(source: stageShaders, options: nil)
            func pipeline(_ vertex: String, _ fragment: String) throws -> MTLRenderPipelineState {
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = library.makeFunction(name: vertex)
                d.fragmentFunction = library.makeFunction(name: fragment)
                let c = d.colorAttachments[0]!
                c.pixelFormat = Self.format
                c.isBlendingEnabled = true
                c.sourceRGBBlendFactor = .one
                c.sourceAlphaBlendFactor = .one
                c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                return try device.makeRenderPipelineState(descriptor: d)
            }
            sheet = try pipeline("sheetVertex", "sheetFragment")
            shadow = try pipeline("shadowVertex", "shadowFragment")
            flake = try pipeline("flakeVertex", "flakeFragment")
        } catch {
            assertionFailure("Stage shaders: \(error)")
            return nil
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.format, width: 1, height: 1, mipmapped: false)
        guard let empty = device.makeTexture(descriptor: d) else { return nil }
        var grey: UInt32 = 0xFF80_8080
        empty.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &grey, bytesPerRow: 4)
        self.empty = empty
    }

    // MARK: Photos

    func has(_ id: String) -> Bool { photos[id] != nil }

    /// A frame of a video takes the place of the photo.
    func set(_ frame: CVPixelBuffer, turns: Int, for id: String) {
        if frames == nil { CVMetalTextureCacheCreate(nil, nil, device, nil, &frames) }
        guard let frames else { return }
        var made: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, frames, frame, nil, Self.format, CVPixelBufferGetWidth(frame), CVPixelBufferGetHeight(frame), 0, &made)
        guard let made, let texture = CVMetalTextureGetTexture(made) else { return }
        photos[id] = Photo(texture: texture, shown: photos[id]?.shown ?? 0, turns: turns, owner: made)
    }
    private var frames: CVMetalTextureCache?
    func set(_ texture: MTLTexture, for id: String, fade: Bool) { photos[id] = Photo(texture: texture, shown: fade ? 0 : (photos[id]?.shown ?? 1)) }
    func forget(except ids: Set<String>) { photos = photos.filter { ids.contains($0.key) } }

    /// Replaces a photo by one of its own smaller copies.
    func shrink(_ id: String) {
        guard let photo = photos[id], photo.isLarge, let commands = queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder() else { return }
        defer { blit.endEncoding(); commands.commit() }
        var from = photo.texture
        if from.mipmapLevelCount == 1 {  // a video frame has no smaller copies yet
            guard let full = blank(from.width, from.height) else { return }
            blit.copy(from: from, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: from.width, height: from.height, depth: 1),
                      to: full, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
            blit.generateMipmaps(for: full)
            from = full
        }
        var level = 0
        while level + 1 < from.mipmapLevelCount, max(from.width, from.height) >> level > Self.small { level += 1 }
        let w = max(1, from.width >> level), h = max(1, from.height >> level)
        guard let to = blank(w, h) else { return }
        blit.copy(from: from, sourceSlice: 0, sourceLevel: level, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: to, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
        if to.mipmapLevelCount > 1 { blit.generateMipmaps(for: to) }
        let owner = photo.owner
        commands.addCompletedHandler { _ in _ = owner }
        photos[id] = Photo(texture: to, shown: photo.shown, turns: photo.turns)
    }

    private func blank(_ w: Int, _ h: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.format, width: w, height: h, mipmapped: true)
        d.storageMode = .private
        d.usage = [.shaderRead]
        return device.makeTexture(descriptor: d)
    }

    /// Photos fade in when they arrive late. True while one is still fading.
    func fade(_ dt: Double) -> Bool {
        var busy = false
        for (id, photo) in photos where photo.shown < 1 {
            photos[id]?.shown = min(1, photo.shown + dt / 0.18)
            busy = true
        }
        return busy
    }

    /// Copies a picture to the graphics card, with smaller copies for when it is drawn small. Safe on any thread.
    nonisolated static func texture(from image: CGImage, on device: MTLDevice, queue: MTLCommandQueue, longest: Int = 1800) -> MTLTexture? {
        let k = min(1, Double(longest) / Double(max(image.width, image.height)))
        let w = max(1, Int(Double(image.width) * k)), h = max(1, Int(Double(image.height) * k)), row = w * 4
        guard let staging = device.makeBuffer(length: row * h, options: .storageModeShared),
              let context = CGContext(data: staging.contents(), width: w, height: h, bitsPerComponent: 8, bytesPerRow: row, space: colours,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: true)
        d.storageMode = .private
        d.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: d), let commands = queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder() else { return nil }
        blit.copy(from: staging, sourceOffset: 0, sourceBytesPerRow: row, sourceBytesPerImage: row * h, sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: texture, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
        if texture.mipmapLevelCount > 1 { blit.generateMipmaps(for: texture) }
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        return texture
    }

    func upload(_ image: CGImage, longest: Int = 1800) async -> MTLTexture? {
        await Task.detached(priority: .userInitiated) { [device, queue] in Self.texture(from: image, on: device, queue: queue, longest: longest) }.value
    }

    #if STUDIO
    func uploadNow(_ image: CGImage, longest: Int = 1800) -> MTLTexture? { Self.texture(from: image, on: device, queue: queue, longest: longest) }
    #endif

    // MARK: Drawing

    // The memory layout of these five matches the structs with the same names in the shaders.
    private struct Scene { var size: SIMD2<Float>, eye: SIMD2<Float>, distance: Float, dark: Float, unused = SIMD2<Float>() }
    private struct Sheet {
        var at: SIMD2<Float>, size: SIMD2<Float>, crop: SIMD4<Float>, grip: SIMD2<Float>, unused = SIMD2<Float>()
        var curl: SIMD4<Float>, turn: SIMD4<Float>, look: SIMD4<Float>, blank: SIMD4<Float>
    }
    private struct Shred { var crop: SIMD4<Float>, size: SIMD2<Float>, grid: SIMD2<Float>, radius: Float, mix: Float, blank: SIMD4<Float> }
    private struct Cell { var seed: SIMD2<Float>, low: SIMD2<Float>, high: SIMD2<Float> }
    private struct Flake {
        var at: SIMD2<Float>, z: Float, scale: Float, angle: Float, axis: Float, tumble: Float, tear: Float
        var shade: Float, seed: Float, shadow: Float, alpha: Float
    }

    static let radius = 20.0
    private(set) var lastGPU = 0.0

    /// Into a texture that belongs to a window.
    func draw(_ world: World, dark: Bool, to layer: CAMetalLayer, inStep: Bool) {
        guard let drawable = layer.nextDrawable(), let commands = queue.makeCommandBuffer() else { return }
        encode(world, dark: dark, into: drawable.texture, commands)
        if inStep {  // while the window is resized, together with everything around it
            commands.commit()
            commands.waitUntilScheduled()
            drawable.present()
        } else {
            commands.present(drawable)
            commands.commit()
        }
    }

    /// Into a picture, for snapshots and the film.
    func picture(_ world: World, dark: Bool, scale: Double) -> CGImage? {
        let w = Int(world.size.x * scale), h = Int(world.size.y * scale)
        guard w > 0, h > 0 else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.format, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget]
        d.storageMode = .private
        guard let target = device.makeTexture(descriptor: d), let out = device.makeBuffer(length: w * h * 4, options: .storageModeShared),
              let commands = queue.makeCommandBuffer() else { return nil }
        encode(world, dark: dark, into: target, commands)
        guard let blit = commands.makeBlitCommandEncoder() else { return nil }
        blit.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: out, destinationOffset: 0, destinationBytesPerRow: w * 4, destinationBytesPerImage: w * h * 4)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        lastGPU = commands.gpuEndTime - commands.gpuStartTime
        guard let data = CFDataCreate(nil, out.contents().assumingMemoryBound(to: UInt8.self), w * h * 4), let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: Self.colours,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    private func encode(_ world: World, dark: Bool, into target: MTLTexture, _ commands: MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        defer { encoder.endEncoding() }

        var scene = Scene(size: SIMD2(world.size), eye: SIMD2(world.cardCenter), distance: 1500, dark: dark ? 1 : 0)
        encoder.setVertexBytes(&scene, length: MemoryLayout<Scene>.stride, index: 0)
        encoder.setFragmentBytes(&scene, length: MemoryLayout<Scene>.stride, index: 0)
        let blank = dark ? SIMD4<Float>(0.165, 0.176, 0.208, 1) : SIMD4<Float>(0.835, 0.855, 0.890, 1)

        // Kept prints, then the pile, then the stack, and everything in flight on top.
        let shown = 1 - world.curtain
        let prints = world.prints.enumerated().sorted { rank($0.element, $0.offset) < rank($1.element, $1.offset) }.map(\.element)
        for print in prints where print.state == .kept { draw(print, world, blank, shown, encoder) }
        for shred in world.shreds { draw(shred, resting: true, blank, encoder, commands) }
        for print in prints where print.state != .kept { draw(print, world, blank, shown, encoder) }
        for shred in world.shreds { shade(shred, world, encoder) }
        for shred in world.shreds { draw(shred, resting: false, blank, encoder, commands) }
        cells = cells.filter { id, _ in world.hasShred(id) }
    }

    private func rank(_ print: World.Print, _ index: Int) -> Int {
        switch print.state {
        case .kept: index
        case .stack(let k): 10_000 - k
        case .held: 20_000
        case .leaving: 30_000 - index
        }
    }

    /// The part of a photo that fills a print of this shape, and how the picture is turned.
    private func crop(_ photo: Photo?, _ size: Vec2) -> SIMD4<Float> {
        let shape = size.x / size.y, own = photo?.aspect ?? shape, turns = (photo?.turns ?? 0) & 3
        let part = own > shape ? SIMD2(Float(shape / own), 1) : SIMD2(1, Float(own / shape))
        return SIMD4(part.x, part.y, [1, 0, -1, 0][turns], [0, 1, 0, -1][turns])
    }

    private func draw(_ print: World.Print, _ world: World, _ blank: SIMD4<Float>, _ shown: Double, _ encoder: MTLRenderCommandEncoder) {
        let alpha = print.alpha * shown
        guard alpha > 0.002 else { return }
        if case .stack(let depth) = print.state, depth > 3 { return }
        let size = world.size(of: print), photo = photos[print.id]
        var sheet = Sheet(
            at: SIMD2(world.cardCenter + print.pos + world.shake), size: SIMD2(size), crop: crop(photo, size), grip: SIMD2(print.grip * size),
            curl: SIMD4(SIMD3<Float>(print.curl), Float(print.state == .kept ? Self.radius * 1.9 : Self.radius)),
            turn: SIMD4(Float(print.angle * .pi / 180), Float(print.yaw * .pi / 180), Float(print.pitch * .pi / 180), Float(print.scale)),
            look: SIMD4(Float(print.lift), Float(alpha), Float(photo?.shown ?? 0), 0.13), blank: blank)
        encoder.setVertexBytes(&sheet, length: MemoryLayout<Sheet>.stride, index: 1)
        encoder.setFragmentBytes(&sheet, length: MemoryLayout<Sheet>.stride, index: 1)
        encoder.setFragmentTexture(photo?.texture ?? empty, index: 0)
        encoder.setRenderPipelineState(shadow)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.setRenderPipelineState(self.sheet)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 18 * 22 * 6)
    }

    /// The part of a sheet that has not hit the wall yet still throws the shadow of a whole print.
    private func shade(_ shred: World.Shred, _ world: World, _ encoder: MTLRenderCommandEncoder) {
        guard let print = shred.carrier else { return }
        let left = Double(shred.flakes.filter { $0.state == .ride }.count) / Double(max(1, shred.flakes.count))
        guard left > 0.02 else { return }
        var sheet = Sheet(
            at: SIMD2(world.cardCenter + print.pos), size: SIMD2(shred.size), crop: SIMD4(1, 1, 1, 0), grip: SIMD2(print.grip * shred.size),
            curl: SIMD4(SIMD3<Float>(print.curl), Float(Self.radius)),
            turn: SIMD4(Float(print.angle * .pi / 180), Float(print.yaw * .pi / 180), Float(print.pitch * .pi / 180), Float(print.scale)),
            look: SIMD4(Float(print.lift), Float(left), 0, 0), blank: SIMD4())
        encoder.setVertexBytes(&sheet, length: MemoryLayout<Sheet>.stride, index: 1)
        encoder.setFragmentBytes(&sheet, length: MemoryLayout<Sheet>.stride, index: 1)
        encoder.setRenderPipelineState(shadow)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    private func draw(_ shred: World.Shred, resting: Bool, _ blank: SIMD4<Float>, _ encoder: MTLRenderCommandEncoder, _ commands: MTLCommandBuffer) {
        let flakes = shred.flakes
        guard flakes.contains(where: { ($0.state == .rest) == resting && $0.state != .parked }) else { return }
        guard let buffer = spare.take(flakes.count * 2 * MemoryLayout<Flake>.stride, device) else { return }
        let list = buffer.contents().bindMemory(to: Flake.self, capacity: flakes.count * 2)
        var n = 0
        for f in flakes where (f.state == .rest) == resting && f.state != .parked {
            var one = Flake(at: SIMD2(f.pos), z: Float(f.z), scale: Float(f.scale), angle: Float(f.angle), axis: Float(f.axis), tumble: Float(f.tumble),
                            tear: Float(f.tear), shade: resting ? Float(f.shade) : -1, seed: Float(Int(f.cell.y) * shred.cols + Int(f.cell.x)), shadow: 1, alpha: 1)
            if f.tear > 0.01, f.state != .ride { list[n] = one; n += 1 }
            one.shadow = 0
            list[n] = one
            n += 1
        }
        guard n > 0, let grid = cellBuffer(shred) else { return }
        let photo = photos[shred.id]
        var sheet = Shred(crop: crop(photo, shred.size), size: SIMD2(shred.size), grid: SIMD2(Float(shred.cols), Float(shred.rows)),
                          radius: Float(Self.radius), mix: Float(photo?.shown ?? 0), blank: blank)
        encoder.setRenderPipelineState(flake)
        encoder.setVertexBytes(&sheet, length: MemoryLayout<Shred>.stride, index: 1)
        encoder.setFragmentBytes(&sheet, length: MemoryLayout<Shred>.stride, index: 1)
        encoder.setVertexBuffer(buffer, offset: 0, index: 2)
        encoder.setVertexBuffer(grid, offset: 0, index: 3)
        encoder.setFragmentBuffer(grid, offset: 0, index: 3)
        encoder.setFragmentTexture(photo?.texture ?? empty, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: n)
        let spare = spare
        commands.addCompletedHandler { _ in spare.give(back: buffer) }
    }

    private func cellBuffer(_ shred: World.Shred) -> MTLBuffer? {
        if let hit = cells[shred.id], hit.length == shred.seeds.count * MemoryLayout<Cell>.stride { return hit }
        let list = zip(shred.seeds, shred.boxes).map { Cell(seed: SIMD2($0), low: SIMD2($1.low), high: SIMD2($1.high)) }
        let new = device.makeBuffer(bytes: list, length: list.count * MemoryLayout<Cell>.stride, options: .storageModeShared)
        cells[shred.id] = new
        return new
    }
}

/// Buffers that are used again once the graphics card is done with them.
private final class BufferPool: @unchecked Sendable {
    private let lock = NSLock()
    private var free: [MTLBuffer] = []

    func take(_ length: Int, _ device: MTLDevice) -> MTLBuffer? {
        lock.lock()
        defer { lock.unlock() }
        if let i = free.firstIndex(where: { $0.length >= length }) { return free.remove(at: i) }
        return device.makeBuffer(length: max(32_768, length), options: .storageModeShared)
    }

    func give(back buffer: MTLBuffer) {
        lock.lock()
        defer { lock.unlock() }
        if free.count < 64 { free.append(buffer) }
    }
}
