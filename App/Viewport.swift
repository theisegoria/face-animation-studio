import MetalKit
import SwiftUI
import StudioKit

struct Camera: Equatable {
    var yaw = Studio.yaw
    var pitch = Studio.pitch
    var zoom = 1.0
}

struct OrbitViewport: View {
    let mesh: Mesh
    let revision: Int
    @Binding var camera: Camera
    let onError: @MainActor (String) -> Void
    @State private var dragStart: Camera?

    var body: some View {
        Viewport(mesh:mesh,revision:revision,camera:camera,onError:onError)
            .gesture(DragGesture().onChanged { value in
                let start = dragStart ?? camera
                dragStart = start
                camera.yaw = start.yaw + value.translation.width * 0.008
                camera.pitch = max(-1.55,min(1.55,start.pitch+value.translation.height*0.008))
            }.onEnded { _ in dragStart = nil })
            .onTapGesture(count:2) { camera = Camera() }
    }
}

struct Viewport: NSViewRepresentable {
    let mesh: Mesh
    let revision: Int
    let camera: Camera
    let onError: @MainActor (String) -> Void

    func makeCoordinator() -> Renderer { Renderer() }
    func makeNSView(context: Context) -> MTKView {
        let view = MTKView()
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.colorPixelFormat = .bgra8Unorm_srgb
        view.depthStencilPixelFormat = .depth32Float
        view.clearColor = MTLClearColorMake(0.009, 0.013, 0.022, 1)
        do {
            try context.coordinator.prepare(view)
        } catch {
            let message = error.localizedDescription
            Task { @MainActor in onError(message) }
        }
        return view
    }
    static func dismantleNSView(_ view: MTKView, coordinator: Renderer) {
        coordinator.cancelLoading()
        view.delegate = nil
    }

    func updateNSView(_ view: MTKView, context: Context) {
        let renderer = context.coordinator
        if renderer.revision != revision {
            renderer.upload(mesh, to: view, onError: onError)
            renderer.revision = revision
        }
        renderer.camera = camera
        view.needsDisplay = true
    }
}

@MainActor final class Renderer: NSObject, MTKViewDelegate {
    var camera = Camera()
    var revision = -1
    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var vertices: MTLBuffer?
    private var depthState: MTLDepthStencilState?
    private var count = 0
    private var portrait, translucentPortrait: MTLRenderPipelineState?
    private var readOnlyDepth: MTLDepthStencilState?
    private var surface: RigSurface?
    private var materials: RigMaterials?
    private var loading: Task<Void,Never>?

    func cancelLoading() {
        loading?.cancel()
        loading = nil
    }

    func prepare(_ view: MTKView, multisample: Bool = true) throws {
        guard let gpu = MTLCreateSystemDefaultDevice(), let queue = gpu.makeCommandQueue(),
              let library = gpu.makeDefaultLibrary() else { throw StudioError("Metal is unavailable on this Mac.") }
        self.queue = queue
        view.device = gpu
        view.sampleCount = multisample && gpu.supportsTextureSampleCount(4) ? 4 : 1
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: "sceneVertex")
        desc.fragmentFunction = library.makeFunction(name: "sceneFragment")
        desc.colorAttachments[0].pixelFormat = view.colorPixelFormat
        desc.depthAttachmentPixelFormat = view.depthStencilPixelFormat
        desc.rasterSampleCount = view.sampleCount
        pipeline = try gpu.makeRenderPipelineState(descriptor: desc)
        let z = MTLDepthStencilDescriptor()
        z.depthCompareFunction = .less
        z.isDepthWriteEnabled = true
        depthState = gpu.makeDepthStencilState(descriptor: z)
        z.isDepthWriteEnabled = false
        readOnlyDepth = gpu.makeDepthStencilState(descriptor: z)

        desc.vertexFunction = library.makeFunction(name: "portraitVertex")
        desc.fragmentFunction = library.makeFunction(name: "portraitFragment")
        portrait = try gpu.makeRenderPipelineState(descriptor: desc)
        let blend = desc.colorAttachments[0]!
        blend.isBlendingEnabled = true
        blend.sourceRGBBlendFactor = .sourceAlpha
        blend.destinationRGBBlendFactor = .oneMinusSourceAlpha
        blend.sourceAlphaBlendFactor = .one
        blend.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        translucentPortrait = try gpu.makeRenderPipelineState(descriptor: desc)
        if multisample { view.delegate = self }
    }

    func upload(_ mesh: Mesh, to view: MTKView, onError: @escaping @MainActor (String) -> Void) {
        uploadVertices(mesh, to: view)
        guard mesh.surface !== surface else { return }
        cancelLoading()
        surface = mesh.surface
        materials = nil
        guard let current = surface, let device = view.device else { return }
        // Decode once per rig. Scrubbing a new pose must not reload any maps.
        let job = Task.detached(priority: .userInitiated) {
            try RigMaterials(surface: current, device: device)
        }
        loading = Task { [weak self, weak view] in
            do {
                let loaded = try await withTaskCancellationHandler {
                    try await job.value
                } onCancel: { job.cancel() }
                guard !Task.isCancelled, let self, self.surface === current else { return }
                self.materials = loaded
                view?.needsDisplay = true
            } catch {
                guard !Task.isCancelled, self?.surface === current else { return }
                onError(error.localizedDescription)
            }
        }
    }

    private func uploadVertices(_ mesh: Mesh, to view: MTKView) {
        count = mesh.vertices.count
        vertices = mesh.vertices.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress, bytes.count > 0 else { return nil }
            return view.device?.makeBuffer(bytes: base, length: bytes.count, options: .storageModeShared)
        }
    }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { view.needsDisplay = true }
    func draw(in view: MTKView) {
        let size = view.drawableSize
        guard size.width > 0, size.height > 0, let descriptor = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable, let command = queue?.makeCommandBuffer(),
              let encoder = command.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encode(encoder, aspect: Float(size.width / size.height))
        command.present(drawable)
        command.commit()
    }

    private func encode(_ encoder: MTLRenderCommandEncoder, aspect: Float) {
        if let vertices, let pipeline, count > 0 {
            var uniforms = SIMD4<Float>(Float(camera.yaw), Float(camera.pitch), Float(camera.zoom), aspect)
            encoder.setVertexBuffer(vertices, offset: 0, index: 0)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
            if let surface {
                guard surface.uv.count == count, let materials, let portrait, let translucentPortrait else {
                    encoder.endEncoding()
                    return
                }
                encoder.setVertexBuffer(materials.coordinates, offset: 0, index: 2)
                for part in materials.parts {
                    encoder.setRenderPipelineState(part.blended ? translucentPortrait : portrait)
                    encoder.setDepthStencilState(part.blended ? readOnlyDepth : depthState)
                    encoder.setFragmentTexture(part.albedo, index: 0)
                    encoder.setFragmentTexture(part.normal, index: 1)
                    encoder.setFragmentTexture(part.roughness, index: 2)
                    var properties = (part.factor, part.options)
                    encoder.setFragmentBytes(&properties, length: MemoryLayout.size(ofValue: properties), index: 0)
                    encoder.drawPrimitives(type: .triangle, vertexStart: part.range.lowerBound, vertexCount: part.range.count)
                }
            } else {
                encoder.setRenderPipelineState(pipeline)
                encoder.setDepthStencilState(depthState)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: count)
            }
        }
        encoder.endEncoding()
    }

    // test.sh checks the Debug app and release.sh the app inside the disk image.
    // A background -g launch may never acquire a drawable. Exercise the same vertex buffer,
    // shaders and encoding path in a texture and inspect its contents after GPU completion.
    static func verifySample(_ snapshot: Project) {
        guard let receipt = ProcessInfo.processInfo.environment["STUDIO_SMOKE_RESULT"] else { return }
        let sample = URL(fileURLWithPath: receipt).deletingLastPathComponent().appendingPathComponent("Sample.faceproject")
        let result: String
        do {
            let expected = try Project.read(Data(contentsOf: sample))
            guard expected == snapshot else { return }
            let preview = try Engine.preview(snapshot, mode: 0, time: 0.25)
            let renderer = Renderer()
            _ = try renderer.offscreen(preview.mesh)
            let triangles = preview.mesh.vertices.count / 3
            guard let url = Bundle.main.url(forResource: "S11", withExtension: "glb") else {
                throw StudioError("Missing the bundled S-11 sample.")
            }
            let rig = try FaceRig(contentsOf: url)
            let session = try Engine.Session(snapshot)
            let start = try session.preview(rig: rig, time: 0).mesh
            let blink = try session.preview(rig: rig, time: 0.51).mesh
            guard start.surface != nil, start.surface === blink.surface else {
                throw StudioError("Expected the two poses to reuse their textured surface.")
            }
            let a = try renderer.offscreen(start)
            let b = try renderer.offscreen(blink)
            guard Set(a).count > 1_000, zip(a,b).filter({ $0 != $1 }).count > 1_000 else {
                throw StudioError("The textured sample did not animate.")
            }
            result = "Sample: Metal frame completed (\(triangles) triangles, S-11 texture and motion checks passed)\n"
        } catch {
            result = "Sample failed: \(error.localizedDescription)\n"
        }
        try? String(ProcessInfo.processInfo.processIdentifier).write(toFile: receipt + ".pid", atomically: true, encoding: .utf8)
        try? result.write(toFile: receipt, atomically: true, encoding: .utf8)
        // The script started this process for the copied sample only. AppKit can
        // defer quit requests made during document loading indefinitely.
        exit(result.hasPrefix("Sample: Metal frame completed") ? EXIT_SUCCESS : EXIT_FAILURE)
    }

    private var testView: MTKView?
    func offscreen(_ mesh: Mesh, size: Int = 512) throws -> [UInt32] {
        let view = testView ?? MTKView()
        if testView == nil {
            view.colorPixelFormat = .bgra8Unorm_srgb
            view.depthStencilPixelFormat = .depth32Float
            try prepare(view, multisample: false)
            testView = view
        }
        uploadVertices(mesh, to: view)
        if surface !== mesh.surface {
            guard let gpu = view.device else { throw StudioError("Metal is unavailable on this Mac.") }
            materials = try mesh.surface.map { try RigMaterials(surface: $0, device: gpu) }
            surface = mesh.surface
        }
        func target(_ format: MTLPixelFormat, _ storage: MTLStorageMode) throws -> MTLTexture {
            let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: size, height: size, mipmapped: false)
            spec.storageMode = storage
            spec.usage = .renderTarget
            guard let texture = view.device?.makeTexture(descriptor: spec) else {
                throw StudioError("Could not allocate the Metal test target.")
            }
            return texture
        }
        let color = try target(view.colorPixelFormat, .shared)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0.009, 0.013, 0.022, 1)
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = try target(.depth32Float, .private)
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        guard count > 0, let command = queue?.makeCommandBuffer(),
              let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw StudioError("Could not encode the Metal test frame.")
        }
        encode(encoder, aspect: 1)
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { throw StudioError("GPU completion failed.") }
        var pixels = [UInt32](repeating: 0, count: size*size)
        pixels.withUnsafeMutableBytes { dst in
            color.getBytes(dst.baseAddress!, bytesPerRow: 4*size, from: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0)
        }
        guard let background = pixels.first, pixels.filter({ $0 != background }).count > 1000 else {
            throw StudioError("The scene did not cover enough pixels.")
        }
        return pixels
    }
}
