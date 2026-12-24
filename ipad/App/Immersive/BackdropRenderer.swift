// SPDX-License-Identifier: GPL-3.0-or-later
import Metal
import QuartzCore
import simd

/// What the backdrop looks like at one moment.
struct BackdropScene: Equatable {
    /// in points; the field goes by it, not by the pixels
    var size: SIMD2<Float> = [1, 1]
    /// the blur's standard deviation in points
    var blur: Float = 16
    var time: Float = 37
    /// sub-bass, bass, upper bass, vocal
    var energy: SIMD4<Float> = .zero
    var lead: Float = 0
    /// five colours in sRGB
    var colors: [SIMD4<Float>] = Array(repeating: [0, 0, 0, 1], count: 5)

    /// The scale at which the blur is about two texels, where 13 taps cover it.
    var renderScale: Float { blur > 2 ? max(1 / 8, 2 / blur) : 1 }
    var textureWidth: Int { max(1, Int((size.x * renderScale).rounded(.up))) }
    var textureHeight: Int { max(1, Int((size.y * renderScale).rounded(.up))) }
}

/// The four passes of qml/immersive/LiquidBackdrop.qml, whose shaders these
/// are: the field drawn small, blurred across and down there, and stretched
/// over the window with its shade.
final class BackdropRenderer {
    private struct Field {
        var energy: SIMD4<Float>
        var c0, c1, c2, c3, c4: SIMD4<Float>
        var itemSize: SIMD2<Float>
        var time: Float
        var lead: Float
    }

    private struct Blur {
        var texelStep: SIMD2<Float>
        var sigma: Float
        var unused: Float = 0
    }

    static let format = MTLPixelFormat.bgra8Unorm

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let field, blur, composite: MTLRenderPipelineState
    private var small: [MTLTexture] = []

    init(device: MTLDevice) throws {
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw CocoaError(.featureUnsupported) }
        self.queue = queue
        let library = try device.makeLibrary(source: Self.shaders, options: nil)
        func pipeline(_ fragment: String) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "backdropVertex")
            descriptor.fragmentFunction = library.makeFunction(name: fragment)
            descriptor.colorAttachments[0].pixelFormat = Self.format
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        field = try pipeline("liquidField")
        blur = try pipeline("backdropBlur")
        composite = try pipeline("backdropComposite")
    }

    /// Draws `scene` over the whole of `target`; `finish` may present it.
    func render(_ scene: BackdropScene, to target: MTLTexture, finish: (MTLCommandBuffer) -> Void = { _ in }) {
        prepare(width: scene.textureWidth, height: scene.textureHeight)
        guard small.count == 3, scene.colors.count == 5, let commands = queue.makeCommandBuffer() else { return }
        var uniforms = Field(
            energy: scene.energy,
            c0: scene.colors[0], c1: scene.colors[1], c2: scene.colors[2], c3: scene.colors[3], c4: scene.colors[4],
            itemSize: scene.size, time: scene.time, lead: scene.lead
        )
        pass(commands, field, to: small[0]) {
            $0.setFragmentBytes(&uniforms, length: MemoryLayout<Field>.stride, index: 0)
        }
        let sigma = scene.blur * scene.renderScale
        var across = Blur(texelStep: [1 / Float(scene.textureWidth), 0], sigma: sigma)
        pass(commands, blur, from: small[0], to: small[1]) {
            $0.setFragmentBytes(&across, length: MemoryLayout<Blur>.stride, index: 0)
        }
        var down = Blur(texelStep: [0, 1 / Float(scene.textureHeight)], sigma: sigma)
        pass(commands, blur, from: small[1], to: small[2]) {
            $0.setFragmentBytes(&down, length: MemoryLayout<Blur>.stride, index: 0)
        }
        pass(commands, composite, from: small[2], to: target) { _ in }
        finish(commands)
        commands.commit()
    }

    private func pass(_ commands: MTLCommandBuffer, _ pipeline: MTLRenderPipelineState, from source: MTLTexture? = nil,
                      to target: MTLTexture, uniforms: (MTLRenderCommandEncoder) -> Void) {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = target
        descriptor.colorAttachments[0].loadAction = .dontCare
        descriptor.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.setRenderPipelineState(pipeline)
        if let source { encoder.setFragmentTexture(source, index: 0) }
        uniforms(encoder)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    private func prepare(width: Int, height: Int) {
        if let first = small.first, first.width == width, first.height == height { return }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: Self.format, width: width, height: height, mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        small = (0 ..< 3).compactMap { _ in device.makeTexture(descriptor: descriptor) }
    }

    /// shaders/liquid_backdrop.frag, backdrop_blur.frag and
    /// backdrop_composite.frag, line for line. Compiled by the device when the
    /// player first opens: a build machine need not have Metal's compiler.
    static let shaders = """
    #include <metal_stdlib>
    using namespace metal;

    struct Varying {
        float4 position [[position]];
        float2 uv;
    };

    vertex Varying backdropVertex(uint id [[vertex_id]]) {
        float2 corner = float2(float((id << 1) & 2), float(id & 2));
        Varying out;
        out.position = float4(corner * float2(2, -2) + float2(-1, 1), 0, 1);
        out.uv = corner;
        return out;
    }

    struct Field {
        // sub-bass, bass, upper bass, vocal
        float4 energy;
        float4 c0, c1, c2, c3, c4;
        float2 itemSize;
        float time;
        float lead;
    };

    // value noise. cheap enough to run several octaves per pixel at 30 hz.
    static float liquidHash(float2 p) {
        p = fract(p * float2(123.34, 456.21));
        p += dot(p, p + 45.32);
        return fract(p.x * p.y);
    }

    static float liquidNoise(float2 p) {
        float2 cell = floor(p);
        float2 f = fract(p);
        // smoothstep the cell interpolation, so octaves stack without visible grid.
        f = f * f * (3.0 - 2.0 * f);

        float a = liquidHash(cell);
        float b = liquidHash(cell + float2(1.0, 0.0));
        float c = liquidHash(cell + float2(0.0, 1.0));
        float d = liquidHash(cell + float2(1.0, 1.0));

        return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
    }

    static float2 liquidRotate(float2 p, float angle) {
        float c = cos(angle);
        float s = sin(angle);
        return float2(c * p.x - s * p.y, s * p.x + c * p.y);
    }

    static float liquidFbm(float2 p) {
        float total = 0.0;
        float amplitude = 0.5;
        for (int octave = 0; octave < 5; octave++) {
            total += amplitude * liquidNoise(p);
            p *= 2.03;
            amplitude *= 0.5;
        }
        return total;
    }

    fragment float4 liquidField(Varying in [[stage_in]], constant Field &u [[buffer(0)]]) {
        float subBass = u.energy.x;
        float bass = u.energy.y;
        float upperBass = u.energy.z;
        float vocal = u.energy.w;
        float lead = u.lead;
        float time = u.time;

        float2 position = in.uv * u.itemSize;
        float2 uv = position / max(u.itemSize.y, 1.0);
        float2 centred = uv - float2(u.itemSize.x / max(u.itemSize.y, 1.0), 1.0) * 0.5;

        // offsetting a noise sample by a constant translates the field.
        float2 domainA = liquidRotate(centred, time * 0.011) * 1.6;
        float2 domainB = liquidRotate(centred, time * -0.008) * 1.6;

        float warpQ = 3.2 * (1.0 + 0.30 * sin(time * 0.037)) + (subBass + bass) * 0.14;
        float warpR = 3.2 * (1.0 + 0.30 * cos(time * 0.029)) + upperBass * 0.10;

        float2 flowA = float2(sin(time * 0.053), cos(time * 0.041)) * (0.18 + subBass * 0.30);
        float2 flowB = float2(cos(time * 0.037), sin(time * 0.061)) * (0.18 + bass * 0.30);
        float2 flowC = float2(sin(time * 0.029), sin(time * 0.047)) * (0.16 + upperBass * 0.28);
        float2 flowD = float2(cos(time * 0.043), cos(time * 0.031)) * (0.16 + vocal * 0.38);
        float2 flowE = float2(sin(time * 0.067), cos(time * 0.023)) * (0.14 + lead * 0.42);

        float2 q = float2(liquidFbm(domainA + flowA),
                          liquidFbm(domainA + float2(5.2, 1.3) + flowB));

        float2 r = float2(liquidFbm(domainB + warpQ * q + float2(1.7, 9.2) + flowC),
                          liquidFbm(domainB + warpQ * q + float2(8.3, 2.8) + flowD));

        float pattern = liquidFbm(domainA + warpR * r + flowE);

        // layered against three different fields rather than one, so every colour
        // owns a region instead of the later ones washing over the earlier.
        float4 base = mix(u.c0, u.c1, smoothstep(0.22, 0.58, pattern));
        base = mix(base, u.c2, smoothstep(0.52, 0.86, pattern));
        base = mix(base, u.c3, smoothstep(0.46, 0.92, r.x));
        base = mix(base, u.c4, smoothstep(0.50, 0.94, q.y));

        // a bright filament where the warped field turns over on itself, which is
        // what reads as the edge of a poured band.
        float seam = smoothstep(0.86, 1.0, abs(r.x - r.y) * 2.4);
        base += float4(float3(seam * 0.5), 0.0);

        // vignette, so the field settles into the dark ground at the edges.
        float falloff = 1.0 - smoothstep(0.35, 0.95, length(in.uv - 0.5));

        float4 ground = float4(0.009, 0.009, 0.012, 1.0);
        return mix(ground, base, 0.35 + 0.4 * falloff);
    }

    struct Blur {
        // one texel along the blur's direction
        float2 texelStep;
        // the standard deviation, in texels
        float sigma;
        float unused;
    };

    constexpr sampler smooth(coord::normalized, address::clamp_to_edge, filter::linear);

    // beyond the edge it reads the dark ground
    static float4 tap(texture2d<float> source, float2 uv) {
        float2 inside = step(float2(0.0), uv) * step(uv, float2(1.0));
        return mix(float4(0.009, 0.009, 0.012, 1.0), source.sample(smooth, uv), inside.x * inside.y);
    }

    fragment float4 backdropBlur(Varying in [[stage_in]], constant Blur &u [[buffer(0)]],
                                 texture2d<float> source [[texture(0)]]) {
        if (u.sigma < 0.05) {
            return tap(source, in.uv);
        }
        float spread = -0.5 / (u.sigma * u.sigma);
        float4 total = tap(source, in.uv);
        float weights = 1.0;
        for (int i = 1; i <= 6; i++) {
            float weight = exp(float(i * i) * spread);
            float2 offset = u.texelStep * float(i);
            total += weight * (tap(source, in.uv + offset) + tap(source, in.uv - offset));
            weights += 2.0 * weight;
        }
        return total / weights;
    }

    static float dither(float2 pixel) {
        return fract(52.9829189 * fract(dot(pixel, float2(0.06711056, 0.00583715)))) - 0.5;
    }

    // the blurred field brought up to full size: a little more saturation, the
    // shade that darkens the top and more so the bottom, and the black wash over
    // all of it, dithered so the dark gradients do not band once stretched.
    fragment float4 backdropComposite(Varying in [[stage_in]], texture2d<float> source [[texture(0)]]) {
        float3 rgb = source.sample(smooth, in.uv).rgb;
        float luma = dot(rgb, float3(0.2126, 0.7152, 0.0722));
        rgb = clamp(mix(float3(luma), rgb, 1.08), 0.0, 1.0);

        float y = in.uv.y;
        float shade = y < 0.5 ? mix(0.26, 0.0, y * 2.0) : mix(0.0, 0.46, y * 2.0 - 1.0);
        rgb *= (1.0 - shade) * 0.8;
        rgb += dither(in.position.xy) / 255.0;

        return float4(rgb, 1.0);
    }
    """
}
