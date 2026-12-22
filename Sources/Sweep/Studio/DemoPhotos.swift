#if STUDIO
import CoreGraphics
import Foundation
import Metal

/// The made-up photos of the demo library, drawn in code.
///
/// Every scene is a fragment shader that returns light, not colour: it may be brighter than white.
/// The scene is drawn a few times with the camera nudged by less than a pixel, the samples are added up,
/// and one shared "develop" pass turns the light into a photo: lens glow, film curve and grain.
@MainActor enum DemoPhotos {
    private struct Scene {
        let name: String
        let aspect: Double
        /// Glow of the lens, grain, darkening of the corners.
        let look: SIMD3<Float>
        let code: String
        /// Samples per pixel of a still. Film frames take four, the same as 2x supersampling.
        var samples = 8
    }

    private struct Shot {
        var size: SIMD2<Float>
        var nudge: SIMD2<Float> = .zero
        var look: SIMD3<Float>
        var time: Float
        var index: Float = 0
    }

    private static let scenes = [
        Scene(name: "sea", aspect: 9.0 / 16, look: [0.12, 0.022, 0.35], code: seaCode),
        Scene(name: "stage", aspect: 9.0 / 16, look: [0.14, 0.030, 0.50], code: stageCode),
        Scene(name: "rain", aspect: 9.0 / 16, look: [0.12, 0.026, 0.40], code: rainCode),
        Scene(name: "mist", aspect: 3.0 / 4, look: [0.10, 0.022, 0.25], code: mistCode),
        Scene(name: "dunes", aspect: 4.0 / 3, look: [0.08, 0.020, 0.30], code: dunesCode),
        Scene(name: "surf", aspect: 4.0 / 3, look: [0.07, 0.018, 0.25], code: surfCode),
        Scene(name: "aurora", aspect: 3.0 / 4, look: [0.12, 0.030, 0.35], code: auroraCode),
        Scene(name: "jelly", aspect: 9.0 / 16, look: [0.18, 0.026, 0.45], code: jellyCode),
        Scene(name: "tulips", aspect: 3.0 / 4, look: [0.09, 0.018, 0.25], code: tulipsCode, samples: 12),
    ]

    /// Names of the scenes.
    static let names: [String] = scenes.map(\.name)

    /// Width divided by height of a scene.
    static func aspect(_ name: String) -> Double {
        scenes.first { $0.name == name }?.aspect ?? 1
    }

    private static let device = MTLCreateSystemDefaultDevice()
    private static let queue = device?.makeCommandQueue()
    private static var pipelines: [String: MTLRenderPipelineState] = [:]

    private static func pipeline(_ name: String, _ code: String, _ format: MTLPixelFormat) -> MTLRenderPipelineState? {
        if let ready = pipelines[name] { return ready }
        do {
            guard let library = try device?.makeLibrary(source: sharedCode + code, options: nil) else { return nil }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "whole")
            descriptor.fragmentFunction = library.makeFunction(name: name)
            let target = descriptor.colorAttachments[0]!
            target.pixelFormat = format
            // Samples of a scene are added up. Alpha counts them.
            target.isBlendingEnabled = format == .rgba16Float
            target.sourceRGBBlendFactor = .one
            target.destinationRGBBlendFactor = .one
            target.sourceAlphaBlendFactor = .one
            target.destinationAlphaBlendFactor = .one
            pipelines[name] = try device?.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            print("DemoPhotos: \(name) does not compile: \(error.localizedDescription)")
        }
        return pipelines[name]
    }

    /// One picture. `time` in seconds moves the scene, so the videos in the demo library really play.
    /// With another `aspect` you see more or less of the same scene.
    static func image(_ name: String, longest: Int, time: Double, aspect: Double? = nil, grain: Bool = true) -> CGImage? {
        // Without its own pool, a film made in one go keeps the memory of every frame.
        autoreleasepool { render(name, longest, time, aspect ?? self.aspect(name), grain) }
    }

    private static func render(_ name: String, _ longest: Int, _ time: Double, _ aspect: Double, _ grain: Bool) -> CGImage? {
        guard let scene = scenes.first(where: { $0.name == name }), let device, let queue,
              let draw = pipeline(name, scene.code, .rgba16Float),
              let develop = pipeline("develop", developCode, .bgra8Unorm) else { return nil }
        let width = Int((Double(longest) * min(1, aspect)).rounded())
        let height = Int((Double(longest) * min(1, 1 / aspect)).rounded())

        func texture(_ format: MTLPixelFormat, mipmapped: Bool) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: mipmapped)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            return device.makeTexture(descriptor: d)
        }
        guard let light = texture(.rgba16Float, mipmapped: true), let photo = texture(.bgra8Unorm, mipmapped: false),
              let bytes = device.makeBuffer(length: width * height * 4, options: .storageModeShared) else { return nil }

        let samples = longest <= 1000 ? 4 : scene.samples
        var shot = Shot(size: [Float(width), Float(height)], look: scene.look, time: Float(time))
        if !grain { shot.look.y = 0 }

        func pass(_ state: MTLRenderPipelineState, into target: MTLTexture, first: Bool, in commands: MTLCommandBuffer) {
            let d = MTLRenderPassDescriptor()
            d.colorAttachments[0].texture = target
            d.colorAttachments[0].loadAction = first ? .clear : .load
            d.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            d.colorAttachments[0].storeAction = .store
            guard let encoder = commands.makeRenderCommandEncoder(descriptor: d) else { return }
            encoder.setRenderPipelineState(state)
            encoder.setFragmentBytes(&shot, length: MemoryLayout<Shot>.stride, index: 0)
            if state === develop { encoder.setFragmentTexture(light, index: 0) }
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }

        // One command buffer per sample, so a big still never blocks the screen for long.
        for i in 0..<samples {
            guard let commands = queue.makeCommandBuffer() else { return nil }
            // A well spread sequence, squeezed towards the middle of the pixel like the blur of a lens.
            let a = (Double(i) + 0.5) / Double(samples), b = (Double(i) * 0.6180339887).truncatingRemainder(dividingBy: 1)
            let r = 0.42 * (-2 * log(1 - a * 0.95)).squareRoot()
            shot.nudge = [Float(r * cos(b * 2 * .pi)), Float(r * sin(b * 2 * .pi))]
            shot.index = Float(i)
            pass(draw, into: light, first: i == 0, in: commands)
            commands.commit()
        }

        guard let commands = queue.makeCommandBuffer(), let mips = commands.makeBlitCommandEncoder() else { return nil }
        mips.generateMipmaps(for: light)
        mips.endEncoding()
        pass(develop, into: photo, first: true, in: commands)
        guard let copy = commands.makeBlitCommandEncoder() else { return nil }
        copy.copy(from: photo, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                  sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: bytes, destinationOffset: 0, destinationBytesPerRow: width * 4, destinationBytesPerImage: width * height * 4)
        copy.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed, let space = CGColorSpace(name: CGColorSpace.displayP3),
              let provider = CGDataProvider(data: Data(bytes: bytes.contents(), count: bytes.length) as CFData) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// `Sweep --clip <scene> <width> <height> <from> <seconds>`: 30 pictures a second as plain BGRA bytes, for ffmpeg.
    /// Without grain, which costs a video more than everything else in it.
    static func clip(_ rest: [String]) {
        let numbers = rest.dropFirst().compactMap(Double.init)
        guard let name = rest.first, names.contains(name), numbers.count == 4, let space = CGColorSpace(name: CGColorSpace.sRGB) else {
            return print("usage: --clip <scene> <width> <height> <from> <seconds>")
        }
        let w = Int(numbers[0]), h = Int(numbers[1]), count = max(1, Int(numbers[3] * 30))
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space, bitmapInfo: info), let bytes = context.data else { return }
        for i in 0..<count {
            guard let picture = image(name, longest: max(w, h), time: numbers[2] + Double(i) / 30, aspect: Double(w) / Double(h), grain: count == 1) else { return }
            context.draw(picture, in: CGRect(x: 0, y: 0, width: w, height: h))
            FileHandle.standardOutput.write(Data(bytes: bytes, count: w * h * 4))
        }
    }
}

// MARK: - Shared by all scenes

private let sharedCode = #"""
#include <metal_stdlib>
using namespace metal;

struct Shot { float2 size, nudge; float3 look; float time, index; };
struct V { float4 pos [[position]]; };
vertex V whole(uint i [[vertex_id]]) { return { float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1) }; }

// Place in the picture: zero in the middle, y up, the height is 1.
float2 place(V in, constant Shot& u) {
    float2 p = (in.pos.xy + u.nudge - 0.5 * u.size) / u.size.y;
    return float2(p.x, -p.y);
}

// Random numbers between 0 and 1 from whole numbers.
constant uint3 STEP = uint3(0x9E3779B1u, 0x85EBCA77u, 0xC2B2AE3Du);
uint4 scramble(uint4 h) { h = (h ^ (h >> 15)) * 0x2C1B3C6Du; h = (h ^ (h >> 12)) * 0x297A2D39u; return h ^ (h >> 15); }
float4 rnd4(int3 c) {
    uint3 m = as_type<uint3>(c) * STEP; uint n = m.x + m.y + m.z;
    return float4(scramble(uint4(n, n + 0x3C6EF372u, n + 0x78DDE6E4u, n + 0xB54CDA56u))) * 2.3283064e-10;
}
float4 rnd4(int2 c, int k = 0) { return rnd4(int3(c, k)); }
float rnd(int a, int b = 0) { return rnd4(int3(a, b, 7)).x; }
// A random number per pixel that is well spread over the samples.
float dither(V in, constant Shot& u, int k = 0) { return fract(rnd4(int3(int2(in.pos.xy), k + 90)).x + u.index * 0.61803399); }

// Smooth random fields, about -1 to 1.
float noise(float2 p) {
    float2 i = floor(p), f = p - i, w = f * f * f * (f * (f * 6 - 15) + 10);
    uint2 m = as_type<uint2>(int2(i)) * STEP.xy; uint n = m.x + m.y;
    uint4 h = scramble(n + uint4(0, STEP.x, STEP.y, STEP.x + STEP.y));
    float4 gx = float4(h & 0xFFFF) / 32767.5 - 1, gy = float4(h >> 16) / 32767.5 - 1;
    float4 v = gx * (f.x - float4(0, 1, 0, 1)) + gy * (f.y - float4(0, 0, 1, 1));
    return mix(mix(v.x, v.y, w.x), mix(v.z, v.w, w.x), w.y) * 1.5;
}
float noise(float3 p) {
    float3 i = floor(p), f = p - i, w = f * f * (3 - 2 * f);
    uint3 m = as_type<uint3>(int3(i)) * STEP; uint n = m.x + m.y + m.z;
    uint4 c = n + uint4(0, STEP.x, STEP.y, STEP.x + STEP.y);
    float4 v = mix(float4(scramble(c)), float4(scramble(c + STEP.z)), w.z) * 4.6566129e-10 - 1;
    return mix(mix(v.x, v.y, w.x), mix(v.z, v.w, w.x), w.y);
}
constant float2x2 TURN = float2x2(0.8, 0.6, -0.6, 0.8);
float fbm(float2 p, int octaves, float gain = 0.5) {
    float s = 0, a = 1, n = 0;
    for (int i = 0; i < octaves; i++) { s += a * noise(p); n += a; a *= gain; p = TURN * p * 2.03 + 17.3; }
    return s / n;
}
float fbm(float3 p, int octaves, float gain = 0.5) {
    float s = 0, a = 1, n = 0;
    for (int i = 0; i < octaves; i++) { s += a * noise(p); n += a; a *= gain; p.xz = TURN * p.xz; p = p * 2.03 + 9.1; }
    return s / n;
}
float smin(float a, float b, float k) { float h = max(k - abs(a - b), 0.0) / k; return min(a, b) - h * h * k * 0.25; }
// Distance to simple shapes, negative inside.
float ellipse(float2 p, float2 r) { return (length(p / r) - 1) * min(r.x, r.y); }
float bone(float2 p, float2 a, float2 b, float ra, float rb) {
    float2 d = b - a; float h = clamp(dot(p - a, d) / dot(d, d), 0.0, 1.0);
    return length(p - a - d * h) - mix(ra, rb, h);
}
float luma(float3 c) { return dot(c, float3(0.23, 0.69, 0.08)); }

// Clear sky, worked out from light that scatters once in air and haze. Colours of sunsets come out right by themselves.
constant float EARTH = 6371e3, SPACE = 6471e3;
constant float3 AIR = float3(5.8, 13.5, 33.1) * 1e-6, OZONE = float3(0.65, 1.88, 0.085) * 1e-6;
float3 layers(float3 p) { float h = max(length(p) - EARTH, 0.0); return float3(exp(-h / 8000), exp(-h / 1200), max(0.0, 1 - abs(h - 25000) / 15000)); }
float3 through(float3 od, float haze) { return exp(-AIR * od.x - haze * 1.1 * od.y - OZONE * od.z); }
float leaves(float3 p, float3 d) { float b = dot(p, d); return -b + sqrt(max(b * b - dot(p, p) + SPACE * SPACE, 0.0)); }
float3 sunlight(float3 p, float3 sun, float haze) {
    float T = leaves(p, sun); float3 od = 0;
    for (int i = 0; i < 8; i++) { float a = (i + 0.5) / 8; od += layers(p + sun * T * a * a) * T * a / 4; }
    return through(od, haze);
}
float3 sunlight(float3 sun, float haze) { return 20 * sunlight(float3(0, EARTH + 20, 0), sun, haze); }
float3 sky(float3 rd, float3 sun, float haze) {
    float3 p = float3(0, EARTH + 20, 0), od = 0, air = 0, dust = 0;
    rd = normalize(float3(rd.x, max(rd.y, 0.004), rd.z));
    float T = leaves(p, rd);
    for (int i = 0; i < 14; i++) {
        float a = (i + 0.5) / 14, t = T * a * a, dt = T * a / 7;
        float3 q = p + rd * t, l = layers(q);
        od += l * dt;
        float3 s = through(od, haze) * sunlight(q, sun, haze) * dt;
        air += s * l.x; dust += s * l.y;
    }
    float c = dot(rd, sun), g = 0.76;
    float around = 0.0796 * (1 - g * g) / pow(1 + g * g - 2 * g * c, 1.5);
    return 20 * (air * AIR * 0.0597 * (1 + c * c + 0.5) + dust * haze * (around + 0.02));
}
"""#

// Light to photo.
private let developCode = #"""
// Smooth lookup in a small copy of the picture. Whole levels only: in between, the grid of the copy shows up as seams.
float3 blurred(texture2d<float> t, float2 uv, uint lod) {
    constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
    float2 size = float2(t.get_width(lod), t.get_height(lod)), p = uv * size - 0.5, i = floor(p), f = p - i;
    float2 w0 = (1 - f) * (1 - f) * (1 - f) / 6, w1 = (4 - 6 * f * f + 3 * f * f * f) / 6, w3 = f * f * f / 6, w2 = 1 - w0 - w1 - w3;
    float2 g0 = w0 + w1, g1 = w2 + w3, a = (i - 0.5 + w1 / g0) / size, b = (i + 1.5 + w3 / g1) / size;
    float4 c = t.sample(s, a, level(lod)) * g0.x * g0.y + t.sample(s, float2(b.x, a.y), level(lod)) * g1.x * g0.y
             + t.sample(s, float2(a.x, b.y), level(lod)) * g0.x * g1.y + t.sample(s, b, level(lod)) * g1.x * g1.y;
    return c.rgb / max(c.a, 1e-4);
}
fragment float4 develop(V in [[stage_in]], constant Shot& u [[buffer(0)]], texture2d<float> light [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 uv = in.pos.xy / u.size, m = uv - 0.5;
    // The lens bends red and blue a little differently towards the corners.
    float4 r = light.sample(s, uv + m * 0.0007), g = light.sample(s, uv), b = light.sample(s, uv - m * 0.0007);
    float3 c = float3(r.r / r.a, g.g / g.a, b.b / b.a);
    // Light spreads inside the lens: a tight glow and a wide veil.
    float top = log2(max(u.size.x, u.size.y) / 960);
    float3 glow = 0;
    for (int i = 0; i < 6; i++) glow += blurred(light, uv, uint(max(round(i + 1.5 + top), 0.0))) * float(6 - i) / 21;
    c = mix(c, glow, u.look.x);
    c *= 1 - u.look.z * smoothstep(0.1, 0.8, length(m) * 1.1);
    // Film curve. The colours leak into each other first, so very bright light turns white by itself.
    float3 l = pow(max(mix(float3(luma(c)), c, 0.86), 0.0), 1.12);
    c = l / (l + 0.172); c = mix(float3(luma(c)), c, 1.18);
    // Grain, strongest in the middle tones.
    float grid = max(1.0, max(u.size.x, u.size.y) / 1000);
    float3 q = float3(in.pos.xy / grid, floor(u.time * 60) * 7.3);
    float3 grain = 0.75 * noise(q * float3(0.9, 0.9, 1)) + 0.25 * float3(noise(q + 40), noise(q + 80), noise(q + 120));
    float y = clamp(luma(c), 0.0, 1.0);
    c += grain * u.look.y * (0.35 + 2.6 * y * (1 - y)) + (rnd4(int3(int2(in.pos.xy), 5)).xyz - 0.5) / 255;
    return float4(clamp(c, 0.0, 1.0), 1);
}
"""#

// MARK: - Sea: the sun sets over open water

private let seaCode = #"""
// Height and slope of the water. Trains of waves in many directions, each riding on the longer ones.
// Waves smaller than a pixel (foot = its size on the water, along and across the view) only add to the roughness.
float4 water(float2 p, float t, int n, float2 foot) {
    float h = 0, k = 0.22, rough = 0.0004, gust = 1 + 0.55 * noise(p * 0.09 + 4.0); float2 slope = 0;
    for (int i = 0; i < n; i++) {
        float4 r = rnd4(int2(i, 3));
        float a = 1.9 + (r.x - 0.5) * 2.6 * (0.5 + 0.5 * r.z);
        float2 d = float2(cos(a), sin(a));
        float steep = i < 5 ? 0.024 : 0.047 * gust, ph = dot(d, p) * k + sqrt(9.81 * k) * t + r.y * 6.2832;
        float seen = exp(-0.03 * k * k * dot(d * d, foot.yx * foot.yx));
        float s = sin(ph), c = cos(ph);
        h += steep / k * s * seen;
        slope += d * steep * c * seen;
        rough += steep * steep * 0.5 * (1 - seen * seen);
        p -= d * c * steep / k * 0.9;
        k *= 1.125;
    }
    return float4(h, slope, rough);
}
// Broken cloud deck between 2 and 2.7 km up: big patches, rolls inside them, torn edges.
float cloud(float3 p, int octaves) {
    float h = (p.y - 2.0) / 0.7;
    float2 q = p.xz * float2(0.8, 1.0);
    float cover = fbm(q * 0.13 + 21.1, 2) * 1.1;
    float d = fbm(float3(q.x, p.y * 1.3, q.y) * 1.15 + 0.35 * noise(p * 0.9), octaves, 0.58);
    return clamp((d + cover - 0.12) * 5.0 - 2.5 * abs(h - 0.35), 0.0, 1.0);
}
fragment float4 sea(V in [[stage_in]], constant Shot& u [[buffer(0)]]) {
    float2 p = place(in, u);
    float t = u.time, haze = 1.1e-5;
    float3 rd = normalize(float3(p.x, p.y + 0.06, 1.0));
    float3 sun = normalize(float3(0.09, 0.036, 1.0)), sunCol = sunlight(sun, haze);
    float3 col = 0, ro = float3(0, 2.6, 0);
    if (rd.y > 0) {
        float c = dot(rd, sun); float3 back = sky(rd, sun, haze);
        col = back + sunCol * 260 * smoothstep(0.99994, 0.99998, c);
        // March through the cloud layer.
        float near = 2.0 / rd.y, far = 2.7 / rd.y, alpha = 1; float3 sum = 0;
        if (near < 70) {
            int n = 26; float dt = (far - near) / n, s = near + dt * dither(in, u);
            float forward = 0.25 + 0.75 * pow(0.5 + 0.5 * c, 24.0) + 1.6 * pow(max(c, 0.0), 400.0);
            for (int i = 0; i < n && alpha > 0.02; i++, s += dt) {
                float3 q = rd * s + float3(t * 0.012, 0, 0);
                float d = cloud(q, 6);
                if (d < 0.01) continue;
                float shade = 0;
                for (int j = 1; j < 5; j++) shade += cloud(q + sun * 0.09 * j * j, 3) * 0.09 * (2 * j - 1);
                float3 lit = sunCol * (exp(-shade * 7.0) * 0.55 * forward + exp(-shade * 1.4) * 0.07) + float3(0.10, 0.11, 0.18) * 0.7;
                float a = 1 - exp(-d * min(dt, 0.4) * 7.0 * smoothstep(68.0, 42.0, near));
                sum += alpha * a * mix(lit, back, 1 - exp(-s * 0.035));
                alpha *= 1 - a;
            }
        }
        col = col * alpha + sum;
    } else {
        // Walk along the ray, with steps that fit the height above the water, then close in on the surface.
        float px = 1.0 / u.size.y, s = (ro.y - 0.9) / -rd.y, a = s, end = (ro.y + 0.9) / -rd.y;
        for (int i = 0; i < 70 && s < end; i++) {
            float3 q = ro + rd * s;
            float gap = q.y - water(q.xz, t, 16, 0).x;
            if (gap < 0) break;
            a = s; s += gap / (0.3 - rd.y) + s * 0.0015;
        }
        for (int i = 0; i < 6; i++) { float m = 0.5 * (a + s); float3 q = ro + rd * m; if (q.y < water(q.xz, t, 16, 0).x) s = m; else a = m; }
        float3 q = ro + rd * s;
        float4 w = water(q.xz, t, 56, float2(s * px / max(-rd.y, 0.02), s * px));
        float sigma = sqrt(w.w);
        float3 nor = normalize(float3(-w.y, 1, -w.z - sigma * 0.6));
        // Facets that face away cannot be seen, so bend those back to the viewer.
        nor = normalize(nor - rd * max(0.14 - dot(nor, -rd), 0.0));
        float cosv = max(dot(nor, -rd), 0.03);
        float F = 0.02 + 0.98 * pow(1 - cosv, 5.0) / (1 + 8 * sigma);
        float3 ref = reflect(rd, nor); ref.y = abs(ref.y);
        col = sky(ref, sun, haze) * F + float3(0.006, 0.020, 0.030) * (1 - F);
        // Glitter: how many of the small facets in this pixel mirror the sun.
        float3 hv = normalize(sun - rd); float2 need = -hv.xz / hv.y - float2(w.y, w.z);
        float v2 = 2 * (w.w + 0.0008);
        col += min(sunCol * F * exp(-dot(need, need) / v2) / (3.1416 * v2) * 0.25 / max(cosv, 0.1), 40.0);
        col = mix(col, sky(float3(rd.x, 0.004, rd.z), sun, haze), 1 - exp(-s * 0.0002));
    }
    return float4(min(col, 900.0), 1);
}
"""#

// MARK: - Stage: a concert, seen from the crowd

private let stageCode = #"""
float2 aim(float a) { return float2(sin(a), cos(a)); }

// One person from behind, in metres, zero between the shoulders.
struct Fan { float edge, phone, rim; float2 screen; };
Fan person(float2 p, float4 r, float4 r2, float t, bool reach) {
    Fan o; o.phone = 9; o.screen = 0;
    float wob = 0.005 * noise(p * 17 + r.x * 90) + 0.0018 * noise(p * 70 + r.y * 90);
    float2 h = p - float2((r.x - 0.5) * 0.06, 0.145 + 0.02 * r.y);
    // Head with one of five kinds of hair.
    float d = ellipse(h, float2(0.079, 0.108)) - 0.004;
    if (r.z < 0.3) d = min(d, ellipse(h + float2(0, 0.07), float2(0.100 + 0.03 * r.w, 0.19)));
    else if (r.z < 0.42) d = smin(d, length(h - float2(0.01, 0.13)) - 0.045, 0.02);
    else if (r.z < 0.50) d = min(d, length(h - float2(0, 0.02)) - 0.128);
    else d = min(d, ellipse(float2(abs(h.x) - 0.078, h.y + 0.012), float2(0.013, 0.03)));
    // Tufts along the outline. Light from the stage catches the outer hairs.
    float round = atan2(h.x, h.y) + r.x * 50, up = h.y / (length(h) + 0.01);
    d += wob + 0.0060 * noise(float2(round * 2.2, 1)) + 0.0013 * noise(float2(round * 15, 2));
    float strands = 0.75 + 0.45 * noise(float2(round * 9, length(h) * 25)) + 0.35 * noise(h * 9 + r.y * 30);
    o.rim = (exp(-abs(d) * 190) + 0.20 * exp(-abs(d) * 50)) * smoothstep(-0.2, 0.9, up) * strands;
    float body = length(max(abs(p - float2(0, -0.5)) - float2(0.15 - 0.13 * clamp(-p.y - 0.12, 0.0, 0.4), 0.36), 0.0)) - 0.085;
    body = smin(bone(p, float2(0, -0.1), float2(0, 0.10), 0.075, 0.056), body, 0.10) + wob * 0.9 + 0.012 * noise(p * 9 + r.xy * 40);
    o.rim += exp(-abs(body) * 80) * smoothstep(-0.16, -0.06, p.y) * 0.22 * smoothstep(-0.5, 0.6, noise(p * 14 + r.zw * 60));
    d = smin(d, body, 0.03);
    int arms = reach ? (r2.x < 0.45 ? 2 : 1) : 0;
    for (int i = 0; i < arms; i++) {
        float side = (i == 0) == (r2.y < 0.5) ? 1 : -1, beat = sin(t * 3.4 + r.x * 6 + i);
        float a1 = (0.10 + 0.5 * r2.z) * side + 0.07 * beat, a2 = a1 * 0.3 - side * (r2.w - 0.55) * 0.7 + 0.12 * beat;
        float2 S = float2(side * 0.18, -0.07), E = S + aim(a1) * 0.29, W = E + aim(a2) * 0.25;
        float arm = smin(bone(p, S, E, 0.054, 0.038), bone(p, E, W, 0.040, 0.025), 0.02);
        float2 q = p - W, along = aim(a2 + 0.15 * beat), v = float2((q.x * along.y - q.y * along.x) * side, dot(q, along));
        if (r.w > 0.74 && i == 0) {
            // Holding up a phone.
            float2 b = abs(v - float2(0.0, 0.115)) - float2(0.032, 0.070);
            o.phone = length(max(b, 0.0)) + min(max(b.x, b.y), 0.0) - 0.006;
            o.screen = v - float2(0, 0.115);
            arm = min(arm, min(ellipse(v - float2(0.0, 0.035), float2(0.042, 0.04)), bone(v, float2(-0.035, 0.03), float2(-0.045, 0.10), 0.013, 0.010)));
        } else if (r2.z < 0.35) {
            arm = smin(arm, ellipse(v - float2(0, 0.05), float2(0.044, 0.052)), 0.02);
        } else {
            float hand = ellipse(v - float2(0, 0.05), float2(0.038, 0.05));
            for (int j = 0; j < 4; j++) {
                float a = (j - 1.5) * (0.13 + 0.12 * r2.x); float2 root = float2((j - 1.5) * 0.018, 0.08);
                hand = smin(hand, bone(v, root, root + aim(a) * (j == 0 || j == 3 ? 0.066 : 0.082), 0.010, 0.0075), 0.010);
            }
            arm = smin(arm, smin(hand, bone(v, float2(-0.022, 0.035), float2(-0.068, 0.078), 0.013, 0.009), 0.012), 0.02);
        }
        d = min(d, arm + wob * 0.4);
    }
    o.edge = d;
    return o;
}

// Everything behind the crowd: beams in haze, lamps, light bars, the band.
float3 show(float2 p, float t) {
    float3 rd = normalize(float3(p.x, p.y + 0.08, 1.2)), c = 0;
    float3 pink = float3(1.0, 0.04, 0.32), blue = float3(0.04, 0.14, 1.0), warm = float3(1.0, 0.50, 0.24);
    float2 w = p * float2(2.6, 4.0) + float2(t * 0.05, 0);
    float smoke = smoothstep(-0.55, 0.65, fbm(float3(w + 0.7 * noise(w * 0.9 + 3.0), t * 0.07), 5));
    c += mix(blue * 0.35, pink, smoothstep(0.34, -0.05, p.y)) * 0.13 * smoke * exp(-abs(p.y + 0.03) * 5.0);
    // Bars of light at the back of the stage, shining through the haze.
    float2 m = p - float2(0.0, 0.005);
    for (int i = -4; i <= 4; i++) {
        float on = 0.35 + 0.65 * smoothstep(-0.3, 0.4, noise(float2(i * 3.7, t * 0.9)));
        float2 q = abs(m - float2(i * 0.047, 0.012 + 0.006 * abs(i))) - float2(0.0012, 0.050 + 0.007 * abs(i)); float d = length(max(q, 0.0));
        c += mix(warm, pink, abs(i) / 5.0) * on * (7 * exp(-d * d * 3e5) + 0.016 / (d + 0.012) * smoke * exp(-d * 11));
    }
    c += warm * 0.55 * exp(-dot(m, m) * 40.0) * (0.3 + smoke);
    // Three of the band, dark against the light.
    float clear = 1;
    for (int i = -1; i <= 1; i++) {
        float2 q = (p - float2(i * 0.105 + 0.006 * sin(t * 0.8 + i), -0.004 + (i == 0 ? 0.004 : -0.006))) / 0.062;
        float d = person(q, float4(0.5, 0.3, i == 0 ? 0.9 : 0.1, 0.2), float4(i == 0 ? 0.2 : 0.9, 0.3, 0.3, 0.9), t * 0.6 + i, i == 0).edge;
        d = min(d, min(bone(q, float2(-0.08, -0.75), float2(-0.17, -1.4), 0.09, 0.06), bone(q, float2(0.08, -0.75), float2(0.15, -1.4), 0.09, 0.06)));
        if (i != 0) d = min(d, min(ellipse(q - float2(0.16, -0.48), float2(0.2, 0.13)), bone(q, float2(0, -0.45), float2(-0.62, -0.22), 0.028, 0.022)));
        clear *= smoothstep(-0.03, 0.03, d);
    }
    c = mix(warm * 0.028 + pink * 0.010, c, clear);
    // The steel bridge that carries the lamps.
    float bridge = p.y - 0.262, zig = abs(fract(p.x * 28) - 0.5) * 0.036 - 0.009;
    float steel = min(min(abs(bridge - 0.010), abs(bridge + 0.010)) - 0.0011, max(abs(bridge - zig) * 0.72, abs(bridge) - 0.010) - 0.0007);
    c = mix(c, c * 0.25 + pink * 0.004, smoothstep(0.0012, -0.0004, steel));
    for (int i = 0; i < 17; i++) {
        bool high = i < 9;
        float f = high ? i - 4 : i - 12.5, sway = sin(t * 0.7 + f * 0.5 + (high ? 0.0 : 2.0)), r = rnd(i, 9);
        float3 A = high ? float3(f * 1.75 + 0.5 * (rnd(i, 30) - 0.5), 6.55, 24) : float3(f * 2.0, 0.1, 26);
        float3 D = high ? normalize(float3(f * 0.10 + 0.34 * sway, -1, -0.8)) : normalize(float3(f * 0.18 - 0.35 * sway, 1, -0.35));
        float3 tint = high ? mix(pink, float3(1.0, 0.14, 0.62), r) : mix(blue, float3(0.05, 0.42, 1.0), r);
        // Closest points of the view ray and the axis of the beam.
        float b = dot(rd, D), a0 = dot(rd, A), e0 = dot(D, A), k = 1 / max(1 - b * b, 0.02);
        float s = max((b * a0 - e0) * k, 0.0), z = dot(rd, A + D * s);
        float3 q = A + D * s; float R = 0.09 + s * (0.018 + 0.03 * r), d = length(q - rd * z) / R;
        float body = (0.75 * exp(-d * d * 1.3) + 0.25 * exp(-d * d * 9)) / R * sqrt(k) * exp(-s * 0.06);
        float puff = 0.25 + 1.5 * smoothstep(-0.45, 0.6, fbm(q * float3(0.55, 0.4, 0.55) + float3(t * 0.3, t * 0.05, i * 3), 4));
        float power = 0.45 + 0.75 * rnd(i, 21) + 0.25 * sin(t * 1.3 + i * 2.0);
        c += tint * body * puff * power * 0.21 * step(0.0, z) * (1 + 2.5 * pow(max(-b, 0.0), 6.0)) * mix(0.30, 1.0, clear);
        // The lamp itself.
        float2 l = p - float2(A.x, A.y) / A.z * 1.2 + float2(0, 0.08); float n = dot(l, l);
        c += mix(tint, float3(1), 0.3) * (34 * smoothstep(0.0045, 0.0010, sqrt(n)) + 0.00013 / (n + 0.00016)) * power * (0.3 + max(-b, 0.0));
    }
    return c;
}
fragment float4 stage(V in [[stage_in]], constant Shot& u [[buffer(0)]]) {
    float2 p = place(in, u) + float2(0, 0.075);
    float t = u.time, left = 1;
    float3 col = 0, back = show(p, t), wash = float3(1.0, 0.16, 0.30) * 0.5;
    // Rows of people, the nearest first.
    for (int row = 0; row < 13 && left > 0.01; row++) {
        float z = 1.7 * pow(1.245, float(row)), size = 1.2 / z, blur = 0.0007 + 0.0095 * abs(1 / z - 0.2);
        float wide = 0.50, x = p.x / size + rnd(row, 50) * 9, e = blur / size;
        Fan best; best.edge = 9; best.phone = 9; best.rim = 0; best.screen = 0;
        for (int k = -1; k <= 1; k++) {
            int id = int(floor(x / wide)) + k;
            float4 r = rnd4(int2(id, row)), r2 = rnd4(int2(id, row + 100));
            float hop = 0.02 * abs(sin(t * 3.4 + r.y * 2)) + (r.w - 0.5) * 0.17;
            float2 q = float2(x - (id + 0.5 + (r.x - 0.5) * 0.5) * wide, (p.y + 0.08) / size + 0.60 - hop);
            Fan f = person(q, r, r2, t, r2.w > (row < 2 ? 0.86 : 0.56));
            if (f.edge < best.edge) { best.edge = f.edge; best.rim = f.rim; }
            if (f.phone < best.phone) { best.phone = f.phone; best.screen = f.screen; }
        }
        float a = smoothstep(e, -e, best.edge), rim = smoothstep(e, -e, best.phone), lit = smoothstep(e, -e, best.phone + 0.005);
        float3 body = float3(0.0025, 0.002, 0.004) + wash * best.rim * (0.25 + 0.75 * smoothstep(0.0, 5.0, float(row))) * (0.4 + 0.6 * smoothstep(0.35, 0.0, abs(p.x))) * 0.8;
        body = mix(body, back * 0.35 + wash * 0.05, 0.75 * (1 - exp(-z * 0.03)));
        body = mix(body, float3(0.004), rim);
        // The screen shows what the phone is filming.
        if (lit > 0) body = mix(body, show(best.screen * float2(4.2, 4.2) + float2(0, 0.06), t) * 1.6 + float3(0.05, 0.06, 0.10), lit);
        a = max(a, rim);
        col += left * a * body; left *= 1 - a;
    }
    return float4(min(col + left * back, 60.0), 1);
}
"""#

// MARK: - Rain: a city at night through a wet window

private let rainCode = #"""
// The street behind the glass. `r` is the size of a point of light: big for the blurred view, small inside a drop.
float3 street(float2 p, float r, float t) {
    // Dusk above, wet road below, a warm band of shops in between.
    float3 c = mix(float3(0.010, 0.016, 0.034), float3(0.030, 0.034, 0.060), smoothstep(0.45, 0.0, p.y));
    c += float3(0.10, 0.045, 0.018) * exp(-pow((p.y + 0.06) * 5.5, 2.0));
    c = mix(c, float3(0.018, 0.013, 0.014), smoothstep(-0.12, -0.35, p.y));
    float soft = 0.0022 + r * 0.05;
    for (int i = 0; i < 58; i++) {
        float4 a = rnd4(int2(i, 11)), b = rnd4(int2(i, 12));
        float2 q; float3 tint; float power;
        if (i < 14) {
            // Street lamps in two lines towards the far end of the street.
            float z = 1.25 + 0.5 * (i / 2) + 0.25 * a.x; float side = i % 2 ? 1 : -1;
            q = float2(0.03 + side * 0.33 / z, 0.34 / z - 0.03 + 0.03 * (a.y - 0.5)); tint = float3(1.0, 0.42, 0.10); power = 2.6 / (z * z);
        } else if (i < 24) {
            // Cars: red in our lane, white in the other. They creep forward.
            float z = 1.3 + fract(a.x + t * 0.012 * (0.5 + a.y)) * 3.0; bool red = b.x < 0.6;
            q = float2((red ? 0.10 : -0.13) / z * 1.6 + (i % 2 ? 0.045 : -0.045) / z, -0.16 / z - 0.02); tint = red ? float3(1.0, 0.035, 0.02) : float3(0.95, 0.92, 0.82); power = (red ? 2.4 : 3.0) / (z * z);
        } else {
            // Windows and signs.
            q = float2((a.x - 0.5) * 0.74, -0.06 + 0.40 * a.y * a.y); power = 0.05 + 0.60 * b.y * b.y * b.y;
            tint = b.x < 0.5 ? float3(1.0, 0.62, 0.30) : b.x < 0.66 ? float3(0.10, 0.75, 0.72) : b.x < 0.80 ? float3(0.12, 0.30, 1.0) : b.x < 0.90 ? float3(1.0, 0.08, 0.30) : float3(0.75, 0.85, 1.0);
        }
        float2 d = p - q; float l = length(d);
        // Disc of an open lens: flat, with a slightly brighter edge.
        float disc = smoothstep(r + soft, r - soft, l) * (0.72 + 0.45 * smoothstep(0.55, 1.0, l / r));
        c += tint * power * disc * (r > 0.03 ? 0.42 : 5.0);
        // Its mirror image on the wet road, pulled into a streak and then blurred by the same lens.
        float chord = sqrt(max(r * r - d.x * d.x, 0.0)), y1 = -0.13 - max(q.y, 0.0) * 0.7, y0 = y1 - 0.20 - 0.1 * a.z;
        float over = max(min(y1, p.y + chord) - max(y0, p.y - chord), 0.0) / (2 * r);
        c += tint * power * over * (r > 0.03 ? 0.10 : 0.35) * smoothstep(-0.05, -0.16, p.y);
    }
    return c;
}
// Height of one drop: a round cap, heavier at the bottom, never a perfect circle.
float bead(float2 p, float2 c, float r, float4 s, float sag) {
    float2 q = (p - c) / r;
    if (dot(q, q) > 3) return 0;
    q.x *= 1 + sag * clamp(q.y, -0.6, 1.2);
    q += 0.26 * float2(noise(q * 0.8 + s.xy * 40), noise(q * 0.8 + s.zw * 40));
    float k = 1 - dot(q, q);
    return k > 0 ? sqrt(k) * r : 0;
}
// Drops that run down, each in its own lane, in fits and starts. They leave small beads and a clean track behind.
// x: height of the water, y: how clean the glass is here.
float2 runners(float2 p, float t, bool beads) {
    float2 o = 0;
    for (int k = -1; k <= 1; k++) for (int n = 0; n < 2; n++) {
        float lane = 0.125; int id = int(floor(p.x / lane)) + k;
        float4 s = rnd4(int2(id, n + 40)), s2 = rnd4(int2(id, n + 60));
        float clock = t / (8 + 9 * s.x) + s.y, turn = floor(clock), f = clock - turn;
        float y = 0.62 - 1.35 * (f + 0.055 * sin(f * 25 + s.z * 6) * f * (1 - f) * 4);
        float cx = (id + 0.2 + 0.6 * fract(s.w + turn * 0.37)) * lane, above = p.y - y, r = 0.0095 + 0.008 * s2.x;
        float2 along = float2(id * 9.7 + turn, n * 5.1);
        float path = cx + 0.012 * noise(float2(p.y * 6, 0) + along) + 0.004 * noise(float2(p.y * 23, 9) + along);
        if (beads && abs(above) < 0.06) {
            float here = cx + 0.012 * noise(float2(y * 6, 0) + along) + 0.004 * noise(float2(y * 23, 9) + along);
            o.x = max(o.x, bead(float2(p.x, y + above * 0.78), float2(here, y), r, s2, 0.30));
        }
        if (above > 0) {
            // The track closes slowly, and completely before the next drop starts.
            float fade = smoothstep(1.0, 0.84, f), wide = r * (0.85 + 0.25 * noise(float2(p.y * 30, id)));
            o.y = max(o.y, smoothstep(wide * 1.5, wide * 0.8, abs(p.x - path)) * smoothstep(0.0, 0.05, above) * smoothstep(1.05, 0.30, above) * fade);
            if (!beads) continue;
            float cell = 0.019, row = floor(p.y / cell); float4 b = rnd4(int3(int(row), id, n + int(turn) * 3));
            if (b.w > 0.75) continue;
            float size = (0.0020 + 0.0058 * b.x * b.x) * smoothstep(0.0, 0.03, above) * fade;
            float2 c = float2(path + (b.z - 0.5) * wide * 0.8, (row + 0.5 + (b.y - 0.5) * 0.4) * cell);
            o.x = max(o.x, bead(float2(p.x, mix(c.y, p.y, 0.75)), c, size, b, 0.1));
        }
    }
    return o;
}
float2 drops(float2 p, float t) {
    float2 o = runners(p, t, true);
    // Drops that hang still, in four sizes. A running drop takes them along, and then they slowly grow back.
    for (int layer = 0; layer < 4; layer++) {
        float cell = 0.088 * pow(0.54, float(layer)); int2 i = int2(floor(p / cell + layer * 0.37));
        for (int a = -1; a <= 1; a++) for (int b = -1; b <= 1; b++) {
            float4 s = rnd4(int3(i + int2(a, b), layer + 70));
            if (s.w > 0.50 + 0.04 * layer) continue;
            float2 c = (float2(i + int2(a, b)) - layer * 0.37 + 0.1 + 0.8 * s.xy) * cell; float r = cell * (0.09 + 0.25 * s.z * s.z);
            if (distance(p, c) > r * 1.5) continue;
            r *= 1 - runners(c, t, false).y;
            if (r > 0.0005) o.x = max(o.x, bead(p, c, r, fract(s * 7.7), 0.16));
        }
    }
    return o;
}
fragment float4 rain(V in [[stage_in]], constant Shot& u [[buffer(0)]]) {
    float2 p = place(in, u); float t = u.time;
    float2 d = drops(p, t); float e = 0.0007;
    // Fine mist on the glass spreads the light, except where a drop has wiped it off.
    float3 col = street(p, 0.060, t);
    col = mix(col * 0.80 + float3(0.012, 0.011, 0.014), col, d.y);
    if (d.x > 0) {
        float2 g = float2(drops(p + float2(e, 0), t).x - d.x, drops(p + float2(0, e), t).x - d.x) / e;
        // A drop is a tiny wide lens: it shows the whole street, small, sharp and upside down.
        float steep = length(g); g *= min(steep, 2.6) / max(steep, 1e-3);
        float2 q = float2(p.x * 0.35, -0.03) + g * float2(0.17, 0.22);
        float3 seen = street(q, 0.012, t) * 0.9 * mix(1.0, 0.12, smoothstep(0.9, 2.6, steep)) + col * 0.22;
        col = mix(col, seen, smoothstep(0.0, 0.0012, d.x));
    }
    return float4(min(col, 60.0), 1);
}
"""#

// MARK: - Mist: forested ridges on an early morning

private let mistCode = #"""
// Sky line of ridge i, 0 is the nearest. They come down from the left and the right in turn, like spurs along a valley.
float ridge(float x, int i) {
    float f = i, side = i % 2 ? 1.0 : -1.0;
    return -0.44 + 0.150 * f - 0.007 * f * f - side * (x + side * 0.05) * (0.52 - 0.055 * f)
        + (0.11 - 0.006 * f) * noise(float2(x * (1.7 + 0.45 * f) + 3.1, f * 7.3)) + 0.022 * noise(float2(x * (6 + f), f * 3.7)) + 0.0045 * fbm(float2(x * (45 + 20 * f), f), 3) / (1 + 0.5 * f);
}
// A spruce. q.x: sideways, q.y: down from the tip, both in tree heights. `px` is a pixel in the same unit.
// x: how much it covers, y: how much sky light falls on it.
float2 spruce(float2 q, float4 r, int id, float px) {
    if (q.y < -px || q.y > 1.05) return 0;
    float side = q.x < 0 ? 0 : 1, u = abs(q.x), whorls = 17 + 12 * r.w;
    float wide = (0.002 + 0.20 * pow(max(q.y, 0.0), 0.92)) * (0.72 + 0.5 * r.z);
    // Full and bare parts differ left and right.
    wide *= 1 + 0.45 * noise(float2(q.y * 5 + r.x * 60, side * 9 + r.y * 40));
    // Branches leave the trunk level near the top and hang lower down the tree, so a branch is a slanting band.
    float s = (q.y - u * (0.25 + 0.75 * q.y + 0.3 * r.x)) * whorls + side * 0.45, i = floor(s), f = s - i;
    float len = wide * (0.45 + 0.90 * rnd4(int3(id, int(i), int(side))).x), along = u / len;
    float twigs = noise(float2(u * 150, s * 1.7) + r.xy * 50) * 0.55 + noise(q * float2(60, 90) + r.zw * 50) * 0.35;
    float fill = (1 - along) * 1.25 + twigs * (0.35 + along) - f * 0.85, soft = 0.10 + px * whorls;
    float cover = max(smoothstep(-soft, soft, fill), smoothstep(px, -px, u - 0.0015 - 0.007 * q.y));
    return float2(cover, mix(1.5, 0.35, clamp(f + 0.4 * twigs, 0.0, 1.0)) * (0.55 + 0.6 * along));
}
fragment float4 mist(V in [[stage_in]], constant Shot& u [[buffer(0)]]) {
    float2 p = place(in, u); float t = u.time, px = 1 / u.size.y, left = 1;
    // Morning light: warm around the hidden sun, cool away from it.
    float2 s = p - float2(0.15, 0.27);
    float glow = exp(-length(s * float2(0.9, 1.5)) * 4.6);
    float3 air = mix(float3(0.215, 0.315, 0.415), float3(1.35, 0.90, 0.56), glow);
    float veil = fbm(float3(p.x * 1.5 + t * 0.01, p.y * 5.0, 2.0), 5);
    float3 back = mix(air, float3(0.20, 0.29, 0.42), smoothstep(0.05, 0.6, p.y) * 0.75 * (1 - glow)) * (1 + 0.35 * veil);
    back += float3(1.0, 0.72, 0.45) * 0.9 * exp(-dot(s, s) * 160.0);
    float3 col = 0;
    for (int i = 0; i < 7 && left > 0.01; i++) {
        float H = 0.25 * pow(0.50, float(i)), dy = H * 0.27, gap = H * 0.24, top = ridge(p.x, i), below = top - p.y;
        // Banks of mist lie in the valley in front of each ridge.
        float drift = fbm(float3(p.x * 2.3 - t * 0.012 * (1 + i % 2), p.y * 7.0, i * 4.0 + t * 0.02), 5);
        if (i > 0) {
            float bank = smoothstep(0.03, 0.26, below - 0.010 * i + drift * 0.20) * 0.94;
            col += left * bank * air * (1.12 + 0.45 * drift); left *= 1 - bank;
        }
        if (below < -1.15 * H) continue;
        float far = 1 - exp(-0.34 * i);
        float low = smoothstep(-0.02, 0.30, below + drift * 0.16) * (i == 0 ? 0.25 : 0.45);
        for (int j = int((below + 1.15 * H) / dy); j >= max(0, int(ceil(below / dy))) && left > 0.01; j--) {
            float x = p.x + rnd(i, j) * 3;
            for (int k = -2; k <= 2; k++) {
                int id = int(floor(x / gap)) + k; float4 r = rnd4(int3(id, j, i));
                if (r.w > 0.93) continue;
                float x0 = (id + 0.5 + (r.x - 0.5) * 0.9) * gap, h = H * (r.x > 0.8 ? 0.30 : 0.50 + 0.62 * r.y * r.y) * (0.9 + 0.2 * r.z);
                float2 q = float2((x - x0) / h, (ridge(p.x - x + x0, i) - (j + 0.7 * r.y) * dy + h - p.y) / h);
                q.x += (r.z - 0.5) * 0.05 * (1 - q.y);
                float2 c = spruce(q, r, id + j * 57 + i * 911, px / h); float a = c.x;
                if (a <= 0) continue;
                float lit = (0.45 + 0.75 * r.z) * (0.4 + 1.6 * smoothstep(0.6, 0.0, q.y) + 0.8 * smoothstep(-0.04, 0.10, q.x) * (1 - q.y)) * mix(c.y, 1.0, min(px / h * 40, 1.0));
                float3 tree = (i == 0 ? float3(0.009, 0.015, 0.013) : float3(0.030, 0.044, 0.042)) * lit;
                tree = mix(tree, air, clamp(far + low * (1 - far), 0.0, 1.0));
                col += left * a * tree; left *= 1 - a;
            }
        }
        if (below > 0) { col += left * mix(float3(0.006, 0.010, 0.009), air, clamp(far + low, 0.0, 1.0)); left = 0; }
    }
    return float4(col + left * back, 1);
}
"""#

// MARK: - Dunes: low sun over the desert

private let dunesCode = #"""
// The long ridge we stand on: where its crest runs, and how high it is.
float crest(float z) { return 0.6 + 6.5 * sin(z * 0.050 + 3.35) + 1.6 * sin(z * 0.13 + 0.6) + 1.35; }
float high(float z) { return -1.2 * smoothstep(0.0, 18.0, z) + 14.5 * smoothstep(14.0, 82.0, z) - 13.0 * smoothstep(84.0, 170.0, z) + 0.25 * noise(float2(z * 0.12, 3)); }
// A field of dunes: a gentle slope up with the wind, a steep one down on the lee side, along winding crests.
float field(float2 p, float size) {
    float bend = noise(p / size * 0.45 + 2.0) * 0.85 + noise(p / size * 1.2 + 7.0) * 0.16;
    float s = p.x / size * 0.9 + p.y / size * 0.35 + bend, i = floor(s), f = s - i, a = 0.68;
    float rise = f / a, h = f < a ? rise * rise * (1.7 - 0.7 * rise) : 1 - smoothstep(0.0, 1.0, (f - a) / (1 - a)) * 0.35 - 0.65 * (f - a) / (1 - a);
    return h * (0.55 + 0.55 * noise(p / size * 0.55 + 11.0));
}
float ground(float2 p) {
    float d = p.x - crest(p.y), top = high(p.y);
    float lit = 13 * (1 - exp(-0.036 * max(-d, 0.0) * (1 + 0.012 * max(-d, 0.0)))), lee = smin(max(d, 0.0) * 0.62, 17.0, 6.0);
    float hero = top - max(lit, lee) + 0.35 * noise(p * 0.10) * smoothstep(0.0, 6.0, abs(d));
    float far = -13 + 17 * field(p, 95) + 3.2 * field(p.yx + 40, 31);
    float h = max(hero, far), k = 1.6, w = max(k - abs(hero - far), 0.0) / k;
    return h + w * w * k * 0.25;
}
// Small wind ripples, only on the sides the wind reaches, and the footprints of whoever went first.
float detail(float2 p, float foot) {
    float d = p.x - crest(p.y), h = 0;
    float s = (p.x + 0.28 * p.y) / 0.135 + 3.4 * noise(p * 0.42) + 1.1 * noise(p * float2(1.3, 0.8) + 5.0) + 0.35 * noise(p * 4.0), f = fract(s);
    float wave = f < 0.7 ? f / 0.7 : (1 - f) / 0.3; wave = wave * wave * (3 - 2 * wave);
    h += 0.0135 * wave * (0.65 + 0.5 * noise(p * 0.35 + 9.0)) * smoothstep(0.35, -0.6, d) * exp(-foot * foot * 160);
    h += (0.012 * fbm(p * 2.2, 3) + 0.0011 * noise(p * 70)) * exp(-foot * 8);
    float step_ = 0.68, k = floor(p.y / step_);
    for (float i = k - 1; i <= k + 1; i++) {
        float4 r = rnd4(int2(int(i), 77)); float z = (i + 0.5) * step_ + (r.x - 0.5) * 0.12, left = fmod(abs(i), 2.0) < 0.5 ? -1.0 : 1.0;
        float2 q = p - float2(crest(z) - 0.42 + left * 0.10 + (r.y - 0.5) * 0.06, z);
        q /= float2(0.062 - 0.012 * clamp(q.y / 0.14, -1.0, 1.0), 0.15); float n = dot(q, q);
        h += (-0.040 * exp(-n * n * 0.8) + 0.016 * exp(-pow(sqrt(n) - 1.45, 2.0) * 7)) * (0.8 + 0.4 * r.z) * step(2.2, z);
    }
    return h;
}
fragment float4 dunes(V in [[stage_in]], constant Shot& u [[buffer(0)]]) {
    float2 p = place(in, u); float px = 1 / u.size.y, haze = 1.0e-5;
    float3 ro = float3(0.1, 1.75, -0.6), rd = normalize(float3(p.x, p.y - 0.06, 1.05));
    float3 sun = normalize(float3(-0.86, 0.21, 0.36)), light = sunlight(sun, haze) * 0.85, up = sky(normalize(float3(0.3, 1, 0.2)), sun, haze);
    float3 back = sky(rd, sun, haze), col = back;
    float s = 0.4, prev = 0; bool hit = false;
    for (int i = 0; i < 260 && s < 2600; i++) {
        float3 q = ro + rd * s; float gap = q.y - ground(q.xz);
        // A ray that skims a crest may run out of steps. It ends up on the far side, so that counts too.
        if (gap < 0.0004 * s || i == 259) { hit = true; break; }
        if (rd.y > 0 && q.y > 24) break;
        prev = s; s += max(gap * 0.6, 0.0016 * s);
    }
    if (hit) {
        for (int i = 0; i < 5; i++) { float m = 0.5 * (prev + s); float3 q = ro + rd * m; if (q.y < ground(q.xz)) s = m; else prev = m; }
        float3 q = ro + rd * s;
        float foot = s * px / 1.05, e = max(0.004, foot * 0.7); float2 x = float2(e, 0);
        float h = ground(q.xz) + detail(q.xz, foot);
        float hx = ground(q.xz + x.xy) + detail(q.xz + x.xy, foot), hz = ground(q.xz + x.yx) + detail(q.xz + x.yx, foot);
        float3 n = normalize(float3(h - hx, e, h - hz));
        // Shadow of the dunes themselves, soft at the edge because the sun is not a point.
        float shade = 1, w = 0.04 + 0.002 * s;
        for (int i = 0; i < 44 && w < 160; i++) {
            float3 o = q + sun * w; float gap = o.y - ground(o.xz);
            shade = min(shade, 0.5 + gap * 60 / w); if (shade < 0 || o.y > 24) break;
            w += max(gap * 0.7, 0.05 + 0.02 * w);
        }
        shade = smoothstep(0.0, 1.0, clamp(shade, 0.0, 1.0));
        float tone = 0.5 + 0.5 * fbm(q.xz * float2(0.35, 0.18), 4);
        float3 sand = mix(float3(0.56, 0.290, 0.125), float3(0.66, 0.40, 0.21), tone);
        sand *= 1 + 0.16 * noise(q.xz * 260) * exp(-foot * 220);
        float dif = max(dot(n, sun), 0.0); dif = mix(dif, sqrt(dif) * 0.62, 0.35);
        float3 sum = light * dif * shade / 3.1416 + up * (0.55 + 0.45 * n.y) * 1.35;
        // Lit slopes throw warm light into the shadows.
        sum += light * float3(0.60, 0.42, 0.28) * 0.034 * (0.6 - 0.4 * n.x);
        col = sand * sum;
        // Now and then a grain mirrors the sun.
        float4 g = rnd4(int2(floor(q.xz * 420)));
        col += light * shade * 1.6 * step(0.9985, g.x) * g.y * exp(-foot * 260);
        float air = 1 - exp(-s * 0.00085);
        col = mix(col, sky(normalize(float3(rd.x, 0.02, rd.z)), sun, haze) * 0.92, air);
    }
    // Somebody is already up there, in metres from the feet.
    float z = 71; float3 feet = float3(crest(z) - 0.2, high(z) - 0.12, z) - ro;
    float2 m = (p + float2(0, -0.06) - feet.xy / feet.z * 1.05) * feet.z / 1.05;
    float body = min(length(m - float2(0.03, 1.62)) - 0.115, smin(bone(m, float2(0, 1.32), float2(0, 0.95), 0.19, 0.15), min(bone(m, float2(-0.06, 0.9), float2(-0.17, 0.05), 0.095, 0.06), bone(m, float2(0.06, 0.9), float2(0.13, 0.05), 0.095, 0.06)), 0.08));
    body = min(body, min(bone(m, float2(-0.20, 1.32), float2(-0.30, 0.86), 0.06, 0.045), bone(m, float2(0.2, 1.32), float2(0.27, 0.88), 0.06, 0.045)));
    float edge = 0.7 * px * z / 1.05;
    col = mix(col, float3(0.035, 0.040, 0.055) + light * float3(0.20, 0.13, 0.09) * smoothstep(0.02, -0.16, m.x) * 0.35, smoothstep(edge, -edge, body));
    return float4(min(col, 60.0), 1);
}
"""#

// MARK: - Surf: a beach from straight above. The picture is about 60 metres high.

private let surfCode = #"""
// Distance to the walls between random cells: the shape of old foam and of light on the sea floor.
float lace(float2 p, float seed) {
    float2 i = floor(p), f = p - i; float a = 9, b = 9;
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
        float4 r = rnd4(int3(int2(i) + int2(x, y), int(seed)));
        float2 d = float2(x, y) + 0.12 + 0.76 * r.xy - f; float l = dot(d, d) * (0.7 + 0.6 * r.z);
        if (l < a) { b = a; a = l; } else b = min(b, l);
    }
    return sqrt(b) - sqrt(a);
}
struct Shore { float s, edge, soaked, foam, slope; };
// Where wave number `id` is after `age` periods. It slows down near the beach, runs up the sand and slides back.
float front(float age, float along, float id) {
    float a = age + 0.16 * noise(float2(along * 1.3, id * 7.7)), jag = 0.030 * noise(float2(along * 3.2, id * 3.3)) + 0.011 * noise(float2(along * 9.0, id * 5.1));
    float x = min(a, 4.6) - 3.0;
    return (x < 0 ? -0.31 * x + 0.03 : 0.03 - 0.17 * (1 - pow(x / 0.72 - 1, 2.0))) + jag;
}
Shore shore(float2 p, float t) {
    float2 n = float2(-0.50, 0.866); Shore o;
    float along = dot(p, float2(n.y, -n.x));
    o.s = dot(p, n) + 0.075 + 0.05 * noise(float2(along * 1.4, 1)) + 0.016 * noise(float2(along * 3.8, 4));
    o.edge = 9; o.soaked = 0; o.foam = 0; o.slope = 0;
    float clear = 1, now = t / 8.5 + 0.35, torn = 0.007 * noise(p * 36) + 0.005 * noise(p * 80 + 5);
    for (int k = 0; k < 5; k++) {
        float id = floor(now) - k, age = now - id, S = front(age, along, id), b = o.s - S;
        if (age > 2.9 && age < 4.4) o.edge = min(o.edge, S);
        // Sand stays dark up to the highest point of the last waves, and dries slowly.
        if (age > 3.72) o.soaked = max(o.soaked, smoothstep(-0.0015, 0.0025, o.s - front(3.72, along, id)) * smoothstep(5.0, 3.8, age));
        // Only parts of a wave break far out. Close to the beach all of it is white.
        float broke = smoothstep(0.15, -0.15, noise(float2(along * 2.0 + id * 5.0, id * 2.7)) * 0.5 + (S - 0.33) * 1.7);
        float strong = broke * smoothstep(-0.30, 0.12, S) * smoothstep(4.7, 3.5, age), c = b + torn * smoothstep(-0.02, 0.10, S);
        clear *= 1 - strong * smoothstep(-0.001, 0.003, c) * min(1.0, 1.1 * exp(-c * 55) + 0.74 * exp(-c * 7.5));
        // The swell itself: a steep front and a long back.
        float tall = smoothstep(-0.05, 0.12, S) * (1 - 0.35 * broke);
        o.slope += tall * (b > 0 ? -exp(-b * 26) * b * 26 : exp(b * 95) * -b * 95 * 1.5);
    }
    o.foam = 1 - clear;
    return o;
}
// White water: dense foam closes up, old foam tears into lace.
float white(float2 p, float density, float t) {
    float2 q = p + 0.012 * float2(noise(p * 13 + t * 0.10), noise(p * 13 + 31 - t * 0.08)) + 0.004 * float2(noise(p * 45), noise(p * 45 + 9));
    float a = lace(q * float2(24, 24), 1), b = lace(q * 58 + 7, 2), c = noise(q * 150);
    float web = 1 - min(a * 1.25, 1.0) * 0.62 - min(b * 1.2, 1.0) * 0.38 + 0.10 * c + 0.16 * noise(p * 9 + 3);
    return smoothstep(1.02 - density, 1.24 - density, web) * smoothstep(0.02, 0.12, density);
}
// An umbrella from above with its shadow, and a towel next to it.
void parasol(thread float3& c, float2 p, float2 at, float turn, float3 cloth, float3 towel, float px) {
    float2 q = p - at; float R = 0.019, w = 0.785398, l = length(q);
    float2 sh = q - float2(0.019, -0.016);
    c *= 1 - 0.60 * smoothstep(0.003, -0.003, length(sh) - R);
    float2 m = q - float2(-0.030, 0.013); m = float2(m.x * cos(turn) + m.y * sin(turn), m.y * cos(turn) - m.x * sin(turn));
    c *= 1 - 0.40 * smoothstep(0.0015, -0.001, max(abs(m.x - 0.0010) - 0.0070, abs(m.y + 0.0010) - 0.0155));
    c = mix(c, towel * (abs(abs(m.y) - 0.011) < 0.0015 ? 0.55 : 0.95 + 0.12 * noise(m * 300)), smoothstep(px, -px, max(abs(m.x) - 0.0070, abs(m.y) - 0.0155)));
    // Eight panels of cloth, each tilted its own way towards the sun, with a rib between them.
    float an = (atan2(q.y, q.x) + turn) / w, f = fract(an) - 0.5, mid = (floor(an) + 0.5) * w - turn;
    float light = 0.84 + 0.20 * dot(float2(cos(mid), sin(mid)), float2(-0.62, 0.78)) - 0.10 * smoothstep(0.42, 0.5, abs(f)) - 0.12 * smoothstep(0.8, 1.0, l / R);
    c = mix(c, cloth * light, smoothstep(px, -px, l - R * (0.93 + 0.28 * f * f)));
    c = mix(c, cloth * 0.5, smoothstep(px, -px, l - 0.0010));
}
// Somebody walking, seen from above, with a long shadow.
void walker(thread float3& c, float2 p, float2 at, float3 shirt, float t, float px) {
    float2 q = p - at; float swing = 0.0012 * sin(t * 6);
    float shade = min(bone(q, float2(0.001, -0.001), float2(0.0125, -0.0105), 0.0016, 0.0024), length(q - float2(0.0160, -0.0134)) - 0.0017);
    c *= 1 - 0.55 * smoothstep(0.0012, -0.0008, shade);
    c = mix(c, float3(0.42, 0.26, 0.17), smoothstep(px, -px, bone(q, float2(-0.0036, swing), float2(0.0036, -swing), 0.0010, 0.0010)));
    c = mix(c, shirt, smoothstep(px, -px, ellipse(q, float2(0.0031, 0.0018))));
    c = mix(c, float3(0.06, 0.04, 0.03), smoothstep(px, -px, length(q - float2(0, 0.0004)) - 0.0014));
}
fragment float4 surf(V in [[stage_in]], constant Shot& u [[buffer(0)]]) {
    float2 p = place(in, u); float t = u.time, px = 0.7 / u.size.y;
    Shore o = shore(p, t);
    // Dry sand: trampled, wind blown, with darker damp sand towards the water.
    float2 e = float2(0.0016, 0);
    float bumps = fbm(p * 34, 5, 0.62), slopeX = fbm((p + e.xy) * 34, 5, 0.62) - bumps, slopeY = fbm((p + e.yx) * 34, 5, 0.62) - bumps;
    float dry = smoothstep(-0.13, -0.19, o.s), relief = 1 + 1.9 * clamp(slopeX * -0.62 + slopeY * 0.78, -0.25, 0.25) * dry;
    // Where people walked: many old tracks.
    relief *= 1 - 0.34 * smoothstep(0.35, 0.9, noise(p * 88 + 3)) * smoothstep(-0.15, 0.5, noise(p * 5.5 + 8)) * dry;
    float3 sand = mix(float3(0.66, 0.53, 0.37), float3(0.76, 0.64, 0.47), 0.5 + 0.5 * fbm(p * 3.0, 4)) * relief * (1 + 0.07 * noise(p * 420));
    float damp = smoothstep(-0.175, -0.125, o.s + 0.010 * noise(p * 6) + 0.004 * noise(p * 30));
    // Bits of weed and shell that the last high water left behind.
    float tide = exp(-pow((o.s + 0.205 + 0.02 * noise(p * 5 + 2)) * 65, 2.0));
    sand *= 1 - 0.55 * tide * smoothstep(0.15, 0.65, noise(p * 130) + 0.4 * noise(p * 22));
    sand = mix(sand, sand * float3(0.55, 0.48, 0.42), damp);
    sand *= 1 - 0.30 * o.soaked;
    sand = mix(sand, float3(0.30, 0.36, 0.42), damp * smoothstep(0.09, 0.0, o.s - o.edge + 0.10) * 0.22);
    // Under water: the floor drops away, red light goes first, then green.
    float wet = o.s - o.edge, deep = max(o.s + 0.02, 0.0);
    float depth = 0.05 + 0.32 * smoothstep(0.0, 0.05, wet) + 5.2 * pow(deep, 1.25) * (1 + 0.22 * noise(p * 2.6 + 5.0)) - 0.55 * exp(-pow((o.s - 0.52) * 9, 2.0));
    depth = max(depth, 0.02);
    // Light that small waves focus into a net on the floor, here strong, there gone.
    float2 bend = 0.009 * float2(noise(p * 17 + t * 0.5), noise(p * 17 + 50 - t * 0.45)) + 0.004 * float2(noise(p * 50 - t), noise(p * 50 + 20 + t));
    float net = pow(1 - min(lace((p + bend) * float2(38, 46) + t * 0.10, 5) * 1.3, 1.0), 2.5) * pow(1 - min(lace((p - bend) * float2(52, 44) - t * 0.13, 6) * 0.9, 1.0), 1.5);
    net *= 1.3 * smoothstep(-0.5, 0.7, noise(p * 6 + t * 0.12));
    float3 floor_ = mix(float3(0.62, 0.52, 0.38), float3(0.50, 0.43, 0.32), 0.5 + 0.5 * fbm(p * 5, 4)) * (0.90 + 0.42 * net * smoothstep(0.1, 0.5, depth) * exp(-depth * 0.5));
    float f0 = white(p, o.foam, t), under = white(p + float2(-0.010, 0.008) * min(depth, 1.2), o.foam, t);
    floor_ *= 1 - 0.55 * under;
    float3 gone = exp(-depth * float3(0.95, 0.115, 0.085));
    float3 water = floor_ * gone + mix(float3(0.004, 0.130, 0.160), float3(0.002, 0.070, 0.135), smoothstep(0.35, 0.95, o.s + 0.10 * noise(p * 3))) * (1 - exp(-depth * float3(0.5, 0.42, 0.50)));
    water *= 1 + 0.34 * clamp(o.slope, -1.2, 1.2) + 0.10 * fbm(p * float2(18, 26) + t * 0.2, 3);
    water += float3(0.02, 0.045, 0.045) * smoothstep(0.3, 1.2, o.slope);
    water += 0.022 + 0.6 * pow(max(noise(p * 95 + t * 0.9) * 0.5 + 0.5 * noise(p * 210 - t), 0.0), 7.0);
    float3 col = mix(sand, water, smoothstep(0.0, 0.012, wet) * smoothstep(0.0, 0.004, wet));
    // Foam: slightly blue in its hollows. The very edge of the water carries a thin bright line.
    float line = smoothstep(0.0, 0.0015, wet) * exp(-wet * 190) * (0.65 + 0.4 * noise(p * 60));
    float3 snow = float3(0.88, 0.91, 0.93) * (0.86 + 0.14 * noise(p * 70) + 0.10 * noise(p * 190));
    col = mix(col, snow, clamp(max(f0, line * 0.9), 0.0, 1.0) * 0.95 * step(0.0, wet));
    if (o.s < -0.1) {
        parasol(col, p, float2(0.245, -0.262), 0.35, float3(0.80, 0.22, 0.10), float3(0.78, 0.74, 0.66), px);
        parasol(col, p, float2(0.075, -0.385), 0.9, float3(0.86, 0.83, 0.76), float3(0.09, 0.27, 0.40), px);
    }
    float2 path = float2(0.300, -0.070) - float2(0.0155, 0.0088) * t;
    walker(col, (p - path) / 1.4, 0, float3(0.75, 0.75, 0.72), t, px);
    walker(col, (p - path) / 1.4 - float2(0.013, 0.002), 0, float3(0.10, 0.16, 0.28), t + 0.4, px);
    return float4(col * 1.15, 1);
}
"""#

// MARK: - Aurora: northern lights over a lake in winter

private let auroraCode = #"""
// Light of the curtains along a ray. Heights and distances are in units of 100 km.
float3 curtains(float3 rd, float t, float jitter) {
    float3 sum = 0; if (rd.y < 0.03) return sum;
    int n = 56;
    for (int i = 0; i < n; i++) {
        float a = (i + jitter) / n, h = 0.98 + 2.0 * a * a, dh = 4.0 * a / n;
        float2 q = rd.xz * h / rd.y;
        // Fold the plane, so straight bands turn into hanging drapes.
        float2 w = q + 0.62 * float2(noise(q * 0.50 + t * 0.030), noise(q * 0.50 + 7.0 - t * 0.022)) + 0.17 * float2(noise(q * 1.7 + 3.0 + t * 0.05), noise(q * 1.7 + 20.0 - t * 0.04));
        for (int k = 0; k < 3; k++) {
            float f = w.y - 1.35 - 1.25 * k - 0.45 * w.x * (k == 1 ? -0.6 : 1.0), wide = 0.060 + 0.035 * k;
            if (abs(f) > wide * 3) continue;
            float strands = 0.55 + 0.45 * noise(float2(w.x * 8 + t * 0.25, k * 9)) + 0.30 * noise(float2(w.x * 27 - t * 0.5, k * 9 + 4));
            float patch = smoothstep(-0.45, 0.45, noise(float2(w.x * 0.8 - t * 0.04 + 2.3, k * 5 + 1)));
            float reach = 0.16 + 0.50 * max(strands, 0.0) * patch;
            float up = smoothstep(0.985, 1.03, h) * exp(-(h - 1.02) / reach);
            float3 tint = mix(float3(0.045, 1.0, 0.30), float3(0.42, 0.10, 0.95), smoothstep(1.12, 1.75, h));
            tint = mix(float3(0.9, 0.16, 0.55), tint, smoothstep(0.99, 1.045, h));
            sum += tint * exp(-f * f / (wide * wide)) * up * max(strands, 0.05) * patch * dh / rd.y;
        }
    }
    return sum * 8.0;
}
// Mountains on the far side, in kilometres.
float peaks(float2 p, int octaves) {
    float s = 0, a = 1, w = 1; float2 q = p * 0.16 + 3.4;
    for (int i = 0; i < octaves; i++) {
        float n = 1 - abs(noise(q)) * 1.35; n *= n;
        s += a * n * w; w = clamp(n * 1.25, 0.0, 1.0); a *= 0.47; q = TURN * q * 2.07 + 5.1;
    }
    float range = smoothstep(5.5, 11.0, p.y) * smoothstep(30.0, 15.0, p.y);
    return (s - 0.62) * 1.75 * range * (0.72 + 0.35 * noise(p * 0.10 + 1.7)) - 0.05;
}
float3 night(float3 rd, float t, float jitter, float2 p, bool mirror) {
    float3 glow = curtains(rd, t, jitter), col = float3(0.0040, 0.0085, 0.0170) + float3(0.006, 0.018, 0.016) * exp(-rd.y * 5.0) + glow;
    // Stars, a few bright and many faint.
    for (int k = 0; k < 3 && !mirror; k++) {
        float2 g = TURN * rd.xy / rd.z * (k == 0 ? 24.0 : k == 1 ? 60.0 : 120.0); int2 i = int2(floor(g)); float4 r = rnd4(i, 30 + k);
        float2 d = g - float2(i) - 0.2 - 0.6 * r.xy; float power = pow(r.z, 7.0) * (k == 0 ? 2.2 : k == 1 ? 0.42 : 0.13);
        col += mix(float3(1.0, 0.78, 0.60), float3(0.65, 0.80, 1.0), r.w) * power * exp(-dot(d, d) * (k == 0 ? 1500.0 : k == 1 ? 260.0 : 80.0)) * smoothstep(0.02, 0.22, rd.y);
    }
    // March to the mountains.
    if (rd.y < 0.32) {
        float s = 6, prev = 6;
        for (int i = 0; i < 84 && s < 26; i++) {
            float gap = rd.y * s - peaks(rd.xz * s, 5);
            if (gap < 0.002) {
                for (int j = 0; j < 5; j++) { float m = 0.5 * (prev + s); if (rd.y * m < peaks(rd.xz * m, 5)) s = m; else prev = m; }
                float2 q = rd.xz * s; float e = 0.02, h = peaks(q, 8);
                float3 n = normalize(float3(h - peaks(q + float2(e, 0), 8), e, h - peaks(q + float2(0, e), 8)));
                float snow = smoothstep(0.50, 0.72, n.y + 0.14 * noise(q * 5.0)) * smoothstep(0.02, 0.30, h + 0.10 * noise(q * 3.0));
                float3 rock = mix(float3(0.030, 0.034, 0.040), float3(0.62, 0.68, 0.76), snow);
                float3 light = float3(0.018, 0.034, 0.060) * (0.35 + 0.65 * n.y) + float3(0.030, 0.230, 0.105) * max(dot(n, normalize(float3(0.35, 0.65, -0.55))), 0.0);
                col = mix(rock * light, float3(0.006, 0.020, 0.022), 1 - exp(-s * 0.028));
                break;
            }
            prev = s; s += max(gap * 0.55, 0.05);
        }
    }
    // Forest along the shore, and one cabin where somebody is awake.
    float y = p.y, x = p.x, tree = 0;
    for (int k = -1; k <= 1; k++) {
        float c = 0.0062, id = floor(x / c) + k; float4 r = rnd4(int2(int(id), 8));
        float h = (0.007 + 0.014 * r.y) * (0.75 + 0.5 * noise(float2(id * 0.06, 2))), d = abs(x - (id + r.x) * c);
        tree = max(tree, h - d * (4.2 + 2 * r.z));
    }
    tree = max(tree, 0.0045 + 0.002 * noise(float2(x * 30, 5)));
    col = mix(col, float3(0.0012, 0.0028, 0.0032), smoothstep(-0.0012, 0.0012, tree - y));
    float2 b = float2(x + 0.115, y); float wall = max(abs(b.x) - 0.0105, abs(b.y - 0.004) - 0.0045), roof = max(abs(b.x) * 0.62 + b.y - 0.0175, 0.0075 - b.y);
    col = mix(col, float3(0.004, 0.003, 0.003), smoothstep(0.0008, -0.0008, wall));
    col = mix(col, float3(0.020, 0.055, 0.050), smoothstep(0.0008, -0.0008, roof));
    float2 pane = float2(abs(b.x - 0.001) - 0.0042, b.y - 0.0042);
    float lamp = mirror ? 0.50 * exp(-b.x * b.x * 2.2e4 - y * 22) : 5.5 * smoothstep(0.0006, -0.0006, max(abs(pane.x) - 0.0018, abs(pane.y) - 0.0020));
    col += float3(1.0, 0.42, 0.10) * (lamp + 0.00003 / (dot(b, b) + 0.00012));
    return col;
}
fragment float4 aurora(V in [[stage_in]], constant Shot& u [[buffer(0)]]) {
    float2 p = place(in, u) + float2(0, 0.20); float t = u.time;
    if (p.y > 0) return float4(night(normalize(float3(p, 0.78)), t, dither(in, u), p, false), 1);
    // The lake mirrors the sky. Small ripples pull the mirror image into vertical streaks.
    float s = 0.018 / (-p.y + 0.004);
    float2 q = float2(p.x * s * 60, s * 60);
    float ripple = fbm(float3(q.x * 0.9, q.y * 5.5, t * 0.35), 4), rough = 0.010 + 0.05 * smoothstep(0.0, 0.3, -p.y);
    float2 m = float2(p.x + 0.010 * ripple * smoothstep(0.0, 0.1, -p.y), max(-p.y + rough * (ripple + 0.9 * (dither(in, u, 1) - 0.5)), 0.0004));
    float cosv = -p.y / sqrt(dot(p, p) + 0.6), F = 0.06 + 0.94 * pow(1 - cosv, 3.0);
    float3 col = night(normalize(float3(m, 0.78)), t, dither(in, u), m, true) * F * 0.86 + float3(0.0010, 0.0030, 0.0045);
    return float4(min(col, 40.0), 1);
}
"""#

// MARK: - Jelly: sea nettles in deep blue water

private let jellyCode = #"""
// Lay a see-through layer behind what is already there.
void behind(thread float4& o, float3 c, float a) { o.rgb += (1 - o.a) * a * c; o.a += (1 - o.a) * a; }
// A quick squeeze and a slow release.
float squeeze(float t) { float f = fract(t / 2.8); return smoothstep(0.0, 0.24, f) * smoothstep(1.0, 0.30, f); }
// Sideways drift of everything that hangs below the bell. The further down, the later it follows.
float sway(float y, float t, float seed) {
    float d = max(0.1 - y, 0.0);
    return 0.10 * d * sin(d * 1.15 - t * 0.9 + seed) + 0.055 * d * sin(d * 2.3 - t * 1.4 + seed * 2.7);
}
// Radius of the bell at u: 0 at the top, 1 at the rim.
float bell(float u, float q) { u = clamp(u, 0.0, 1.0); return (1 - 0.17 * q) * sqrt(max(1 - pow(1 - u, 2.5), 0.0)) * (1 - (0.05 + 0.20 * q) * smoothstep(0.70, 1.0, u)); }

// One animal. p is in bell radii, y along the body. Returns light and cover.
float4 nettle(float2 p, float t, float seed) {
    float4 o = 0; if (abs(p.x) > 2.2 || p.y > 1.2 || p.y < -6.5) return o;
    float q = squeeze(t), H = 0.92 * (1 + 0.16 * q), top = 0.80 + 0.05 * q, e = 0.24;
    float3 key = normalize(float3(-0.55, 0.75, -0.45)), warm = float3(1.0, 0.86, 0.72) * 2.7, cool = float3(0.03, 0.16, 0.42);
    float4 inner = 0, front = 0, rear = 0, shell = 0;
    // Arms: four ruffled curtains that hang from the middle.
    if (p.y < 0.55) for (int a = 0; a < 4; a++) {
        float s = a - 1.5, hang = clamp((0.45 - p.y) / 5.4, 0.0, 1.0);
        float mid = s * 0.17 * (1 + 0.8 * sin(p.y * 0.9 + a * 1.7)) + sway(p.y, t, seed + a * 0.35) + 0.07 * sin(p.y * 2.6 + a * 2.1 - t * 0.8);
        float wide = (0.13 + 0.17 * smoothstep(0.05, 0.22, hang)) * pow(1 - hang, 1.4) + 0.010, v = (p.x - mid) / wide;
        if (abs(v) > 1.7) continue;
        // A thin skin in folds: clear where we look through it, bright where a fold is seen from the side.
        float2 w = float2(v * 0.95, p.y * 2.7 - 0.9 * v * v - t * 0.10 + a * 7.0);
        w += 0.55 * float2(noise(w * 0.9 + seed), noise(w * 0.9 + 9.0 + seed)) + 0.12 * float2(noise(w * 3.1), noise(w * 3.1 + 4.0));
        float folds = max(1 - abs(noise(w * 1.35)) * 2.3, 0.0), fine = max(1 - abs(noise(w * 2.8 + 5.0)) * 2.1, 0.0);
        float ruff = 0.40 * noise(float2(p.y * 6.0, a * 9.0 + (v > 0 ? 3 : 0))) + 0.22 * noise(float2(p.y * 17, a * 5.0 + (v > 0 ? 3 : 0)));
        float edge = smoothstep(1.05, 0.80, abs(v) + ruff), hem = smoothstep(0.55, 0.95, abs(v) + ruff);
        float thick = edge * (0.20 + 0.50 * folds * folds + 0.34 * fine * fine + 0.25 * hem) * smoothstep(0.42, 0.10, p.y);
        float3 tint = mix(float3(1.0, 0.44, 0.20), float3(1.0, 0.76, 0.58), clamp(folds + 0.5 * hem, 0.0, 1.0));
        float lit = (0.55 + 0.50 * folds * fine + 0.3 * hem) * exp(-hang * 1.2) * (1 - 0.45 * smoothstep(-0.9, 1.0, v));
        behind(inner, tint * (warm * lit * (0.86 - 0.13 * a) + cool * 0.4), clamp(thick * 0.80, 0.0, 0.86));
    }
    // Stomach: a soft ruffled shape that glows through the bell.
    float2 g = (p - float2(0, 0.33)) / float2(0.50, 0.23);
    float lump = smoothstep(1.0, 0.2, length(g) + 0.35 * noise(p * 6 + seed));
    if (lump > 0) behind(inner, float3(1.0, 0.42, 0.14) * (warm * 0.42 * (0.7 + 0.5 * noise(p * float2(16, 9)))), lump * 0.55);

    // Tentacles, thin as string. The ones at the back come after the arms.
    for (int i = 0; i < 24; i++) {
        float4 r = rnd4(int2(i, int(seed * 10))); float f = (i + 0.6 * r.x) / 24 * 6.2832, z = sin(f);
        float root = (top - 0.94 * H) * cos(e) - z * sin(e) * bell(1, q), d = root - p.y; if (d < 0) continue;
        float far = 3.2 + 2.6 * r.y; if (d > far) continue;
        float rim = bell(1, squeeze(t - d * 0.22)) * cos(f), x = rim * (1 - 0.30 * smoothstep(0.0, 3.0, d)) + sway(p.y, t, seed + 0.25 * cos(f) + 0.3 * r.z)
            + (0.035 + 0.045 * d) * sin(d * (2.2 + 1.6 * r.w) - t * 1.3 + r.z * 6.28) * smoothstep(0.0, 0.8, d);
        float w = 0.0082 * (1 - 0.55 * d / far) * (1 + 0.35 * noise(float2(d * 9, i))), a = smoothstep(w * 2.0, w * 0.2, abs(p.x - x) * 0.92) * (1 - smoothstep(0.5, 1.0, d / far)) * (0.75 + 0.35 * noise(float2(d * 2.2, i + 40)));
        float3 c = mix(float3(0.80, 0.17, 0.05), float3(1.0, 0.45, 0.20), r.x) * (warm * 0.42 * exp(-d * 0.15) + cool * 0.4);
        if (z < 0) behind(front, c, a * 0.85); else behind(rear, c * 0.65, a * 0.6);
    }
    // The bell itself: walk through it and stop at the front and the back wall.
    float3 fwd = float3(0, sin(e), cos(e)), up = float3(0, cos(e), -sin(e)); float last = 1, sPrev = -1.6; int wall = 0; bool filled = false;
    if (p.y > -0.75 && abs(p.x) < 1.15) for (int i = 0; i < 80; i++) {
        float s = -1.6 + 3.2 * i / 79.0; float3 c = float3(p.x, 0, 0) + up * p.y + fwd * s;
        float u = (top - c.y) / H, gap = length(c.xz) - (u < 0 ? 0.0 : bell(u, q));
        if (gap * last < 0 && i > 0) {
            c -= fwd * (s - sPrev) * gap / (gap - last); u = (top - c.y) / H;
            float ang = atan2(c.z, c.x) + seed, lobe = abs(cos(ang * 16));
            if (u < 0.965 + 0.05 * lobe && u > 0) {
                if (wall > 0 && !filled) { behind(shell, inner.rgb / max(inner.a, 1e-3), inner.a); filled = true; }
                float slope = (bell(u + 0.02, q) - bell(u - 0.02, q)) / (0.04 * H), side = length(c.xz);
                float3 n = normalize(float3(c.x / side, slope, c.z / side)); float face = abs(dot(n, fwd));
                float rays = pow(0.5 + 0.5 * cos(ang * 16 + 0.5 * noise(float2(ang * 6, u * 5))), 5.0) * smoothstep(0.10, 0.45, u) * (0.75 + 0.5 * noise(float2(ang * 20, u * 9)));
                float dots = smoothstep(0.35, 0.8, noise(float3(c * 26))) * 0.25;
                float tau = 0.085 + 0.30 * rays + 0.10 * dots + 0.30 * smoothstep(0.90, 0.985, u) + 0.05 * noise(c * 5);
                float3 skin = mix(float3(1.0, 0.50, 0.17), float3(0.72, 0.13, 0.035), clamp(rays * 1.2 + dots, 0.0, 1.0));
                float wrap = 0.40 + 0.60 * max(dot(n, key) * 0.6 + 0.4, 0.0), rimlight = pow(1 - face, 3.0);
                float3 lit = skin * (warm * wrap * (wall == 0 ? 0.85 : 0.6) + cool) + float3(1.0, 0.80, 0.62) * rimlight * 0.55 * wrap;
                if (wall == 0) lit += float3(0.9, 0.95, 1.0) * 1.6 * pow(max(dot(n, normalize(key - fwd)), 0.0), 60.0);
                behind(shell, lit, (1 - exp(-tau / max(face, 0.10))) * smoothstep(0.01, 0.17, face));
            }
            wall++;
        }
        last = gap; sPrev = s;
    }
    if (!filled) behind(shell, inner.rgb / max(inner.a, 1e-3), inner.a);
    o = front; o.rgb += (1 - o.a) * shell.rgb; o.a += (1 - o.a) * shell.a; o.rgb += (1 - o.a) * rear.rgb; o.a += (1 - o.a) * rear.a;
    return o;
}
float2 spin(float2 p, float a) { return float2(p.x * cos(a) + p.y * sin(a), p.y * cos(a) - p.x * sin(a)); }
fragment float4 jelly(V in [[stage_in]], constant Shot& u [[buffer(0)]]) {
    float2 p = place(in, u); float t = u.time;
    // Water: light from above, soft shafts, and the dark below.
    float2 s = p - float2(-0.12, 0.85); float ang = atan2(s.x, -s.y);
    float shafts = 0.75 + 0.35 * noise(float2(ang * 9 + t * 0.05, t * 0.08)) + 0.20 * noise(float2(ang * 23 - t * 0.07, 3 + t * 0.1));
    float3 col = mix(float3(0.0012, 0.010, 0.060), float3(0.006, 0.105, 0.42), smoothstep(-0.55, 0.62, p.y + 0.16 * noise(p * 1.6 + t * 0.03)));
    col *= mix(1.0, shafts, smoothstep(-0.3, 0.5, p.y) * 0.75) * (1 - 0.35 * smoothstep(0.1, 0.5, length(p * float2(1.3, 0.7))));
    // Three others, further away and out of focus.
    float3 at[3] = { float3(0.19, 0.31, 0.050), float3(-0.215, -0.16, 0.036), float3(0.215, -0.30, 0.028) };
    for (int k = 0; k < 3; k++) {
        float4 sum = 0; float2 c = at[k].xy + float2(0.006 * sin(t * 0.3 + k), 0.012 * t * at[k].z * 10 - 0.02);
        if (abs(p.x - c.x) > 0.16 || abs(p.y - c.y) > 0.30) continue;
        for (int i = 0; i < 16; i++) {
            float a = 6.2832 * (dither(in, u, 3) + i * 0.618034), r = 0.0078 * sqrt((i + dither(in, u, 4)) / 16);
            sum += nettle(spin(p + r * float2(cos(a), sin(a)) - c, 0.25 - 0.3 * k) / at[k].z, t * 0.9 + k * 1.1, 3.0 + k) / 16;
        }
        sum.rgb *= float3(0.42, 0.50, 0.62) * (0.62 - 0.12 * k);
        col = col * (1 - sum.a * 0.85) + sum.rgb * 0.85;
    }
    float4 big = nettle(spin(p - float2(-0.035, 0.145 + 0.010 * squeeze(t) + 0.004 * t), -0.20) / 0.152, t, 1.0);
    col = col * (1 - big.a) + big.rgb;
    // Tiny things that float in the water, some near the lens and blurred into discs.
    for (int layer = 0; layer < 4; layer++) {
        float cell = 0.040 + 0.055 * layer; float2 g = (p + float2(0.010 * sin(t * 0.2 + layer), -0.006 * t * (1 + layer))) / cell + layer * 5.7; int2 i = int2(floor(g));
        float4 r = rnd4(i, layer + 60); if (r.w > 0.42) continue;
        float2 d = (g - float2(i) - 0.2 - 0.6 * r.xy) * cell; float R = layer < 2 ? 0.0009 + 0.0010 * r.z : 0.0035 + 0.0045 * r.z;
        col += float3(0.35, 0.62, 0.95) * (layer < 2 ? 0.34 * r.z : 0.035) * smoothstep(R, R * (layer < 2 ? 0.2 : 0.75), length(d)) * (0.4 + 0.6 * smoothstep(-0.5, 0.4, p.y));
    }
    return float4(min(col, 40.0), 1);
}
"""#

// MARK: - Tulips: a bulb field in April. Rays are traced through the plants with a real lens, so the blur is real too.

private let tulipsCode = #"""
constant float CELL = 0.094, RIDGE = 0.74;
constant float3 SUN = float3(-0.594, 0.594, 0.543);
struct Plant { float3 foot; float2 lean; float size, turn, open; float4 r; bool there; };
Plant plantAt(int2 c, float t) {
    Plant o; o.r = rnd4(c, 1); float4 q = rnd4(c, 2);
    float2 at = (float2(c) + 0.5 + (o.r.xy - 0.5) * 0.50) * CELL;
    // Plants stand on ridges, five or six next to each other, with a furrow in between.
    float side = abs(fract(at.x / RIDGE + 0.5) - 0.5) * RIDGE;
    o.there = side < 0.285 && q.w > 0.05;
    o.foot = float3(at.x, 0.335 + 0.085 * o.r.z + 0.02 * noise(at * 1.5) - 0.05 * smoothstep(0.2, 0.3, side), at.y);
    o.lean = (q.xy - 0.5) * 0.36 + 0.03 * float2(sin(t * 1.4 + at.x * 3 + at.y * 2), sin(t * 1.1 + at.y * 3));
    o.size = 0.056 + 0.016 * q.z; o.turn = o.r.w * 6.2832; o.open = 0.05 + 0.30 * q.x * q.x;
    return o;
}
float3 petalColour(float x) {
    int k = int(floor(x / RIDGE + 0.5)) % 6; k = k < 0 ? k + 6 : k;
    float3 c[6] = { float3(0.42, 0.022, 0.024), float3(0.90, 0.49, 0.015), float3(0.82, 0.17, 0.34), float3(0.26, 0.022, 0.24), float3(0.86, 0.17, 0.010), float3(0.80, 0.77, 0.68) };
    return c[k];
}
// Radius of the cup at height v, for a flower one unit tall.
float cup(float v, float open) { return 0.40 * sqrt(max(1 - pow(1 - min(v / 0.45, 1.0), 2.3), 0.0)) * (1 - (0.36 - open) * smoothstep(0.40, 1.0, v)); }
float petal(float v, float tip) { float a = clamp((v - 0.30) / (tip - 0.30), 0.0, 1.0); return 1.10 * pow(max(1 - pow(a, 2.4), 0.0), 0.62); }

struct Hit { float s; float3 n, colour, glow; float open; };
// Flower: walk through its bounding egg and look for a petal where the ray crosses the cup.
bool flower(Plant f, float3 ro, float3 rd, thread Hit& h) {
    float3 o = ro - f.foot, d = rd; o.xz -= f.lean * o.y; d.xz -= f.lean * d.y; o /= f.size; d /= f.size;
    float3 k = float3(1 / 0.47, 1 / 0.56, 1 / 0.47), a = (o - float3(0, 0.5, 0)) * k, b = d * k;
    float B = dot(a, b), A = dot(b, b), D = B * B - A * (dot(a, a) - 1); if (D < 0) return false;
    float s0 = (-B - sqrt(D)) / A, s1 = (-B + sqrt(D)) / A; if (s1 < 0 || s0 > h.s) return false;
    float last = 0, before = s0;
    for (int i = 0; i <= 14; i++) {
        float s = mix(s0, s1, i / 14.0); float3 q = o + d * s; float g = length(q.xz) - cup(q.y, f.open);
        if (i > 0 && g * last < 0 && q.y > -0.02) {
            float m = mix(before, s, last / (last - g)); q = o + d * m;
            float v = q.y, ang = atan2(q.z, q.x) - f.turn, third = 2.0944, dev = ang - third * round(ang / third), side = abs(dev);
            float ruffle = 0.05 * noise(float2(v * 5 + f.turn * 9, dev > 0 ? 3.0 : 8.0));
            float wo = petal(v, 0.99) + ruffle, wi = petal(v, 1.04) + ruffle; bool outer = side < wo; float off = 1.0472 - side;
            if (m > 0 && m < h.s && (outer || off < wi)) {
                bool inside = last < 0; float across = outer ? dev / max(wo, 0.05) : (dev > 0 ? -off : off) / max(wi, 0.05);
                float3 radial = normalize(float3(q.x, 0, q.z)), tang = float3(-radial.z, 0, radial.x);
                float slope = (cup(v + 0.02, f.open) - cup(v - 0.02, f.open)) / 0.04;
                float3 n = normalize(radial + tang * 0.45 * across - float3(0, slope, 0));
                float3 base = petalColour(f.foot.x) * (0.86 + 0.28 * f.r.z);
                float veins = noise(float2(across * 16 + f.r.x * 30, v * 2.2)) * 0.6 + noise(float2(across * 38, v * 3.0 + f.r.y * 20)) * 0.4;
                float3 c = base * (1 + 0.20 * veins);
                c = mix(c, base * 0.7 + float3(0.34, 0.24, 0.20), 0.34 * smoothstep(0.70, 1.0, abs(across)) + 0.16 * smoothstep(0.75, 1.0, v));
                c = mix(c, base * 0.5 + float3(0.34, 0.30, 0.08), 0.60 * smoothstep(0.22, 0.0, v));
                h.open = (outer ? 1.0 : mix(0.50, 1.0, smoothstep(0.0, 0.40, side - wo))) * (inside ? 0.45 : 1.0) * mix(0.72, 1.0, smoothstep(0.0, 0.5, v));
                h.s = m; h.n = inside ? -n : n; h.colour = c; h.glow = c * mix(c, float3(1), 0.25) * 0.95;
                return true;
            }
        }
        last = g; before = s;
    }
    return false;
}
// Two upright leaves and the stem.
void greens(Plant f, float3 ro, float3 rd, thread Hit& h) {
    for (int i = 0; i < 3; i++) {
        float a = f.turn * 1.7 + i * 2.1 + f.r.y, tall = 0.19 + 0.11 * fract(f.r.x * 7 + i * 0.41); float3 n = float3(cos(a), -0.16, sin(a));
        float3 at = float3(f.foot.x, 0, f.foot.z) + float3(cos(a), 0, sin(a)) * 0.012;
        float s = dot(at - ro, n) / dot(rd, n); if (s < 0.05 || s > h.s) continue;
        float3 q = ro + rd * s - at; float v = q.y / tall, x = q.x * -sin(a) + q.z * cos(a) + 0.012 * v * v * (f.r.w - 0.5); if (v < 0 || v > 1) continue;
        float w = 0.024 * pow(v + 0.03, 0.35) * pow(1 - v, 0.55) * 1.5; if (abs(x) > w) continue;
        float cup_ = x / w; float3 m = normalize(n + 0.55 * cup_ * float3(-sin(a), 0, cos(a)));
        h.s = s; h.n = dot(m, rd) > 0 ? -m : m; h.open = smoothstep(-0.05, 0.40, q.y);
        h.colour = float3(0.085, 0.165, 0.085) * (1 + 0.18 * noise(float2(x * 900, v * 3 + f.turn)) + 0.25 * noise(float2(f.turn * 9, v * 3))) * (1 + 0.5 * smoothstep(0.75, 1.0, abs(cup_)));
        h.glow = float3(0.13, 0.26, 0.035);
    }
    float2 e = ro.xz - f.foot.xz, d = rd.xz; float A = dot(d, d), B = dot(e, d), D = B * B - A * (dot(e, e) - 1.7e-5); if (D < 0) return;
    float s = (-B - sqrt(D)) / A, y = ro.y + rd.y * s; if (s < 0 || s > h.s || y > f.foot.y + 0.006 || y < 0) return;
    float3 q = ro + rd * s; h.s = s; h.n = normalize(float3(q.x - f.foot.x, 0, q.z - f.foot.z)); h.colour = float3(0.17, 0.27, 0.10); h.glow = float3(0.05, 0.10, 0.02); h.open = smoothstep(0.0, 0.42, y);
}
// Walks from plant to plant along a ray.
struct Walk { int2 c, step_; float2 next, delta; };
Walk walk(float3 q, float3 rd) {
    Walk w; w.c = int2(floor(q.xz / CELL)); float2 d = select(rd.xz, float2(1e-6), abs(rd.xz) < 1e-6);
    w.step_ = int2(sign(d)); w.delta = abs(CELL / d); w.next = ((float2(w.c) + select(float2(0), float2(1), d > 0)) * CELL - q.xz) / d; return w;
}
void go(thread Walk& w) { if (w.next.x < w.next.y) { w.c.x += w.step_.x; w.next.x += w.delta.x; } else { w.c.y += w.step_.y; w.next.y += w.delta.y; } }
float sunny(float3 q, float t) {
    float light = 1; Walk w = walk(q, SUN); int2 own = w.c;
    for (int i = 0; i < 7; i++, go(w)) {
        Plant f = plantAt(w.c, t); if (!f.there || (all(w.c == own) && q.y > f.foot.y - 0.01)) continue;
        float3 k = float3(1 / 0.42, 1 / 0.52, 1 / 0.42) / f.size, a = (q - f.foot - float3(0, 0.5 * f.size, 0)) * k, b = SUN * k;
        float B = dot(a, b), A = dot(b, b), D = B * B - A * (dot(a, a) - 1); if (D > 0 && B < 0) light *= mix(1.0, 0.22, smoothstep(0.0, 0.5, D / A));
        if (q.y < 0.25) light *= 0.86;
    }
    return light;
}
// Fair weather clouds with flat bottoms, each at its own height, in kilometres.
float cumulus(float3 p, int octaves) {
    float h = p.y - 1.25 - 0.22 * noise(p.xz * 0.45 + 5.0), cover = fbm(p.xz * 0.30 + float2(4.1, 9.3), 2) * 1.5;
    float d = fbm(p * float3(1.25, 1.5, 1.25) + 3.0, octaves, 0.56);
    return clamp((d * 0.95 + cover - 0.10 - 0.62 * h) * 3.6, 0.0, 1.0) * smoothstep(0.0, 0.10, h);
}
float3 heaven(float3 rd, float jitter, float t) {
    float haze = 7e-6; float3 blue = mix(sky(rd, SUN, haze) * 1.25, float3(2.0, 2.45, 2.9), 0.75 * exp(-max(rd.y, 0.0) * 11.0)), light = sunlight(SUN, haze), col = blue;
    if (rd.y > 0.035) {
        float near = 1.05 / rd.y, far = min(2.2 / rd.y, 40.0), alpha = 1; int n = 48; float ds = (far - near) / n, s = near + ds * jitter; float3 sum = 0;
        for (int i = 0; i < n && alpha > 0.03; i++, s += ds) {
            float3 q = rd * s + float3(t * 0.004, 0, 0); float d = cumulus(q, 5); if (d < 0.01) continue;
            float shade = 0; for (int j = 1; j < 5; j++) shade += cumulus(q + SUN * 0.05 * j * j, 3) * 0.05 * (2 * j - 1);
            float3 lit = light * (0.30 * exp(-shade * 6.5) + 0.105 * exp(-shade * 1.1)) + float3(0.55, 0.72, 1.0) * 0.62;
            float a = 1 - exp(-d * min(ds, 0.30) * 9.0 * smoothstep(30.0, 14.0, near)); sum += alpha * a * mix(lit, blue, 1 - exp(-s * 0.028)); alpha *= 1 - a;
        }
        col = col * alpha + sum;
    }
    return col;
}
// The far side of the field: a row of trees and a windmill. Alpha tells how much of the sky it covers.
void paint(thread float4& o, float3 c, float a) { o = mix(o, float4(c, 1), a); }
float4 horizon(float2 p, float t) {
    float trees = 0.010 + 0.007 * noise(float2(p.x * 21, 1)) + 0.005 * noise(float2(p.x * 70, 2)) + 0.012 * smoothstep(0.25, 0.75, noise(float2(p.x * 9 + 3, 4)));
    float4 o = 0; float e = 0.0007; paint(o, float3(0.23, 0.33, 0.34) * (0.9 + 0.5 * noise(p * 160)), smoothstep(e, -e, p.y - trees));
    float2 m = p - float2(0.150, 0.0), a = m - float2(-0.001, 0.060); float light = m.x < -0.001 ? 1.5 : 0.75;
    paint(o, float3(0.42, 0.31, 0.24) * light, smoothstep(e, -e, max(abs(m.x) - mix(0.0145, 0.0075, clamp(m.y / 0.057, 0.0, 1.0)), max(-m.y, m.y - 0.057))));
    paint(o, float3(0.55, 0.53, 0.50) * light, smoothstep(e, -e, max(abs(m.x) - 0.0165, abs(m.y - 0.021) - 0.0010)));
    paint(o, float3(0.24, 0.22, 0.20) * light, smoothstep(e, -e, ellipse(m - float2(0, 0.058), float2(0.0095, 0.0068))));
    for (int k = 0; k < 4; k++) {
        float w = 0.5 + k * 1.5708 + t * 0.5; float2 q = float2(a.x * cos(w) + a.y * sin(w), a.y * cos(w) - a.x * sin(w));
        paint(o, float3(0.50, 0.44, 0.38), 0.8 * smoothstep(e, -e, max(abs(q.y - 0.0018) - 0.0030, max(0.008 - q.x, q.x - 0.052))));
        paint(o, float3(0.30, 0.26, 0.22), smoothstep(e, -e, max(abs(q.y) - 0.0008, max(-q.x, q.x - 0.053))));
    }
    return o;
}
fragment float4 tulips(V in [[stage_in]], constant Shot& u [[buffer(0)]]) {
    const int N = 12; float t = u.time; float2 p0 = place(in, u) + float2(0, -0.17);
    float4 seed = rnd4(int3(int2(in.pos.xy), 77)); float3 sum = 0, light = sunlight(SUN, 7e-6); float open = 0; float2 far = p0;
    for (int i = 0; i < N; i++) {
        // A new spot on the lens and in the pixel for every ray. What lies in the focus plane stays sharp.
        float n = u.index * N + i; float4 r = fract(seed + n * float4(0.75487767, 0.56984029, 0.61803399, 0.38196601));
        float2 p = p0 + (r.zw - 0.5) / u.size.y, lens = 0.0100 * sqrt(r.x) * float2(cos(6.2832 * r.y), sin(6.2832 * r.y)); float focus = 1.75;
        float3 ro = float3(0.03, 0.86, 0) + float3(lens, 0), rd = normalize(float3(p, 1.1) * focus / 1.1 - float3(lens, 0));
        float s = (0.505 - ro.y) / rd.y;
        if (rd.y > -0.0016 || s * rd.z > 230) {
            float2 q = p - lens * 1.1 / focus; float4 o = horizon(q, t); sum += o.rgb * o.a; open += 1 - o.a; far = mix(p, q, 0.22); continue;
        }
        Hit h; h.s = -ro.y / rd.y; h.n = float3(0, 1, 0); h.open = 0.42; h.glow = 0;
        float3 g = ro + rd * h.s; h.colour = float3(0.115, 0.080, 0.052) * (1 + 0.45 * fbm(g.xz * 16, 3)); float soil = h.s;
        Walk w = walk(ro + rd * s, rd); float reach = 1e9;
        for (int k = 0; k < 44; k++) {
            if (s + min(w.next.x, w.next.y) - CELL * 1.6 > h.s) break;
            Plant f = plantAt(w.c, t);
            if (f.there) { flower(f, ro, rd, h); if (ro.y + rd.y * (s + min(w.next.x, w.next.y)) < 0.36) greens(f, ro, rd, h); }
            go(w);
        }
        float3 q = ro + rd * h.s; float lit = sunny(q + h.n * 0.002, t), d = dot(h.n, SUN);
        float3 dome = mix(float3(0.30, 0.34, 0.20) * 1.5, float3(0.72, 0.95, 1.35) * 1.35, 0.5 + 0.5 * h.n.y);
        float3 c = h.colour * (light / 3.1416 * max(d, 0.0) * lit + dome * h.open) + h.glow * light / 3.1416 * max(-d, 0.0) * lit * 0.62;
        c += (h.s < soil ? 0.055 : 0.0) * light * lit * pow(max(dot(h.n, normalize(SUN - rd)), 0.0), 14.0);
        sum += mix(c, float3(0.95, 1.25, 1.6), 1 - exp(-h.s * 0.0028));
    }
    if (open > 0) { float3 rd = normalize(float3(far, 1.1)); sum += heaven(rd, dither(in, u), t) * open; }
    return float4(min(sum / N * 0.30, 40.0), 1);
}
"""#
#endif
