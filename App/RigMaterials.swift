import Foundation
import ImageIO
import MetalKit
import StudioKit

/// Immutable GPU resources for one rig. Poses update positions and normals, while
/// the mesh's UVs, textures and primitive ranges stay constant across frames.
/// The worker completes all texture writes before handing the resources to
/// the main actor. Metal resource protocols do not declare Sendable.
final class RigMaterials: @unchecked Sendable {
    struct Part {
        let range: Range<Int>
        let albedo, normal, roughness: MTLTexture
        let factor: SIMD4<Float>
        let options: SIMD4<Float>
        let blended: Bool
    }
    let coordinates: MTLBuffer
    let parts: [Part]

    init(surface: RigSurface, device: MTLDevice) throws {
        guard let buffer = surface.uv.withUnsafeBytes({ raw -> MTLBuffer? in
            guard let base = raw.baseAddress, raw.count > 0 else { return nil }
            return device.makeBuffer(bytes: base, length: raw.count, options: .storageModeShared)
        }) else { throw StudioError("Could not allocate rig texture coordinates.") }
        coordinates = buffer
        let loader = MTKTextureLoader(device: device)
        var cache = [TextureKey: MTLTexture]()
        // A compressed image's byte count is not a bound on its decoded size.
        var pixelsRemaining = 48 * 1024 * 1024
        func texture(_ data: Data?, srgb: Bool = false) throws -> MTLTexture {
            try Task.checkCancellation()
            let key = TextureKey(bytes: data, srgb: srgb)
            if let prior = cache[key] { return prior }
            let result: MTLTexture
            if let data {
                guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let type = CGImageSourceGetType(source) as String?,
                      ["public.png","public.jpeg"].contains(type),
                      CGImageSourceGetCount(source) == 1,
                      let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                      let width = info[kCGImagePropertyPixelWidth] as? Int,
                      let height = info[kCGImagePropertyPixelHeight] as? Int,
                      (1...4096).contains(width), (1...4096).contains(height),
                      width * height <= pixelsRemaining else {
                    throw StudioError("Use embedded PNG or JPEG maps up to 4096 pixels per side and 48 megapixels in total.")
                }
                pixelsRemaining -= width * height
                result = try loader.newTexture(data: data, options: [
                    .SRGB: srgb, .origin: MTKTextureLoader.Origin.topLeft,
                    .generateMipmaps: true, .textureUsage: MTLTextureUsage.shaderRead.rawValue
                ])
            } else {
                // Metal requires a bound texture even for inactive shader inputs.
                let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                                  width: 1, height: 1, mipmapped: false)
                spec.storageMode = .shared
                guard let white = device.makeTexture(descriptor: spec) else {
                    throw StudioError("Could not allocate the preview material.")
                }
                var pixel = UInt32.max
                white.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &pixel, bytesPerRow: 4)
                result = white
            }
            cache[key] = result
            return result
        }

        func load(_ p: RigSurface.Part) throws -> Part {
            let isCornea = p.blended && p.name.lowercased().contains("cornea")
            let options = SIMD4<Float>(p.normal == nil ? 0 : 1, p.roughness == nil ? 0 : 1,
                                       isCornea ? 1 : 0, p.blended ? 1 : 0)
            return try Part(range: p.range, albedo: texture(p.baseColor, srgb: true), normal: texture(p.normal),
                            roughness: texture(p.roughness), factor: p.factor, options: options, blended: p.blended)
        }
        // Opaque skin, eyes and teeth establish depth before any cornea is drawn.
        parts = try surface.parts.filter { !$0.blended }.map(load) + surface.parts.filter(\.blended).map(load)
    }

    private struct TextureKey: Hashable {
        let bytes: Data?
        let srgb: Bool
    }
}
