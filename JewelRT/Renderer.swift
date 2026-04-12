import Metal
import MetalKit
import MetalPerformanceShaders
import ModelIO
import simd

// MARK: - Float4x4 helpers

private extension simd_float4x4 {
    init(scaling s: SIMD3<Float>) {
        self = matrix_identity_float4x4
        self.columns.0.x = s.x
        self.columns.1.y = s.y
        self.columns.2.z = s.z
    }
    init(translating t: SIMD3<Float>) {
        self = matrix_identity_float4x4
        self.columns.3 = SIMD4(t.x, t.y, t.z, 1)
    }
}

// MARK: - Per-model data held on the CPU

private struct ModelEntry {
    let vertexBuf: MTLBuffer             // local-space vertices (for primAS)
    let normals: [SIMD3<Float>]          // local-space normals (for merged GPU buffer)
    let adjustedIndices: [UInt32]        // indices with normalBaseOffset applied (for merged GPU buffer)
    let triCount: Int
    let indexOffset: Int                 // start element in merged index buffer
    let halfHeight: Float                // world-space half-height (Z), for camera centering
    let xOffset: Float                   // world X position of this model's centre
    var material: MaterialType
    let transform: simd_float4x4
    let normalMatrix: simd_float4x4
    let primAS: any MTLAccelerationStructure
}

// MARK: - Renderer

final class Renderer: NSObject, MTKViewDelegate, @unchecked Sendable {

    // MARK: Metal objects
    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    var rtPipeline:      MTLComputePipelineState!
    var displayPipeline: MTLRenderPipelineState!

    // MARK: Scene
    private var models: [ModelEntry] = []
    var selectedModelIndex: Int = 0

    // MARK: Acceleration structures
    var instanceAS:  (any MTLAccelerationStructure)?
    var floorPrimAS: (any MTLAccelerationStructure)?

    // MARK: Floor GPU buffers
    var floorVertexBuf: MTLBuffer!
    var floorIndexBuf:  MTLBuffer!

    // MARK: Merged model GPU buffers (rebuilt on each append)
    var mergedNormalBuf:  MTLBuffer?
    var mergedIndexBuf:   MTLBuffer?
    var modelInstanceBuf: MTLBuffer?

    // MARK: Environment HDR texture
    var envTexture: MTLTexture!

    // MARK: Frame state
    var uniformBuf:           MTLBuffer!
    var outputTexture:        MTLTexture!
    var accumulationTexture:  MTLTexture!
    var bloomThresholdTexture: MTLTexture!
    var bloomBlurTexture:      MTLTexture!
    var glitterTexture:        MTLTexture!

    // MARK: Bloom pipeline
    var bloomThresholdPipeline: MTLRenderPipelineState!
    var glitterPipeline:        MTLRenderPipelineState!

    var frameIndex:        UInt32 = 0
    var viewportSize       = CGSize.zero
    var exposure:          Float  = 0.6
    var glitterStrength:   Float  = 0.005
    var floorReflection:   Bool   = false
    var floorEnabled:      Bool   = true

    // MARK: Scene scale — shared across all models so ring + stone align correctly
    private var sceneScale: Float = 1.0
    private var sceneFloorZ: Float = 0.0  // minZ of the primary model in world space

    // MARK: Camera orbit
    var orbitY: Float = 0.0
    var orbitX: Float = Float.pi / 8
    var orbitDist: Float = 0.55

    // MARK: - Init

    init?(mtkView: MTKView) {
        guard let dev = mtkView.device,
              let queue = dev.makeCommandQueue() else { return nil }
        device = dev
        commandQueue = queue
        super.init()

        guard device.supportsRaytracing else {
            print("⚠️  Ray tracing not supported on this device.")
            return nil
        }

        mtkView.delegate = self
        mtkView.colorPixelFormat  = .bgra8Unorm
        mtkView.depthStencilPixelFormat = .invalid
        mtkView.framebufferOnly   = false
        mtkView.preferredFramesPerSecond = 60

        setupPipelines()
        setupFloor()
        setupEnvTexture()
        setupUniforms()
    }

    // MARK: - Pipeline setup

    private func setupPipelines() {
        let library = device.makeDefaultLibrary()!
        let rtFn = library.makeFunction(name: "rayTracingKernel")!
        rtPipeline = try! device.makeComputePipelineState(function: rtFn)

        // Bloom threshold pipeline — writes bright HDR pixels to bloomThresholdTexture
        let btd = MTLRenderPipelineDescriptor()
        btd.vertexFunction   = library.makeFunction(name: "displayVertex")
        btd.fragmentFunction = library.makeFunction(name: "bloomThresholdFragment")
        btd.colorAttachments[0].pixelFormat = .rgba16Float
        bloomThresholdPipeline = try! device.makeRenderPipelineState(descriptor: btd)

        // Glitter star-filter pipeline — 4-point diffraction star on metal highlights
        let gld = MTLRenderPipelineDescriptor()
        gld.vertexFunction   = library.makeFunction(name: "displayVertex")
        gld.fragmentFunction = library.makeFunction(name: "glitterFragment")
        gld.colorAttachments[0].pixelFormat = .rgba16Float
        glitterPipeline = try! device.makeRenderPipelineState(descriptor: gld)

        // Display / merge pipeline — adds bloom + glitter, applies exposure + ACES + gamma
        let rpd = MTLRenderPipelineDescriptor()
        rpd.vertexFunction   = library.makeFunction(name: "displayVertex")
        rpd.fragmentFunction = library.makeFunction(name: "displayFragment")
        rpd.colorAttachments[0].pixelFormat = .bgra8Unorm
        displayPipeline = try! device.makeRenderPipelineState(descriptor: rpd)
    }

    // MARK: - Floor geometry + AS

    private func setupFloor() {
        let s: Float = 8.0
        let verts: [SIMD3<Float>] = [
            SIMD3(-s, -s, 0), SIMD3( s, -s, 0),
            SIMD3( s,  s, 0), SIMD3(-s,  s, 0)
        ]
        let idxs: [UInt32] = [0, 2, 1,  0, 3, 2]

        floorVertexBuf = device.makeBuffer(bytes: verts,
                                           length: MemoryLayout<SIMD3<Float>>.stride * verts.count,
                                           options: .storageModeShared)
        floorIndexBuf  = device.makeBuffer(bytes: idxs,
                                           length: MemoryLayout<UInt32>.stride * idxs.count,
                                           options: .storageModeShared)

        let geoDesc           = MTLAccelerationStructureTriangleGeometryDescriptor()
        geoDesc.vertexBuffer  = floorVertexBuf
        geoDesc.vertexFormat  = .float3
        geoDesc.vertexStride  = MemoryLayout<SIMD3<Float>>.stride
        geoDesc.indexBuffer   = floorIndexBuf
        geoDesc.indexType     = .uint32
        geoDesc.triangleCount = 2

        let asDesc = MTLPrimitiveAccelerationStructureDescriptor()
        asDesc.geometryDescriptors = [geoDesc]

        let cb = commandQueue.makeCommandBuffer()!
        floorPrimAS = buildPrimAS(desc: asDesc, cb: cb)
        cb.commit()
        cb.waitUntilCompleted()
    }

    // MARK: - HDR environment texture

    private func setupEnvTexture() {
        guard let url = Bundle.main.url(forResource: "environment", withExtension: "hdr"),
              let (pixels, w, h) = Self.loadRGBE(url: url) else {
            makeFallbackEnvTexture(); return
        }
        // rgba32Float: 4 × Float32 per pixel — stores raw HDR values with no clamping
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float, width: w, height: h, mipmapped: false)
        desc.usage       = .shaderRead
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else {
            makeFallbackEnvTexture(); return
        }
        pixels.withUnsafeBytes { ptr in
            tex.replace(region: MTLRegionMake2D(0, 0, w, h),
                        mipmapLevel: 0,
                        withBytes: ptr.baseAddress!,
                        bytesPerRow: w * 16)   // 4 floats × 4 bytes = 16 bytes/pixel
        }
        envTexture = tex
    }

    /// Decode a Radiance HDR (.hdr) file — handles new-style RLE scanlines.
    /// Returns (linear-float RGBA pixels row-major, width, height).
    private static func loadRGBE(url: URL) -> ([Float], Int, Int)? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        var i = data.startIndex

        // ── Skip header until empty line ──────────────────────────────────────
        while i < data.endIndex {
            guard let nl = data[i...].firstIndex(of: 0x0A) else { return nil }
            let line = String(data: data[i..<nl], encoding: .ascii) ?? ""
            i = data.index(after: nl)
            if line.isEmpty { break }
        }

        // ── Resolution line: "-Y <h> +X <w>" ─────────────────────────────────
        guard let resNL = data[i...].firstIndex(of: 0x0A),
              let resLine = String(data: data[i..<resNL], encoding: .ascii) else { return nil }
        let parts = resLine.split(separator: " ")
        guard parts.count == 4,
              let h = Int(parts[1]), let w = Int(parts[3]) else { return nil }
        i = data.index(after: resNL)

        var pixels = [Float](repeating: 0, count: w * h * 4)

        for y in 0..<h {
            guard i + 4 <= data.endIndex else { break }

            // New-style RLE scanline header: bytes [2, 2, widthHi, widthLo]
            guard data[i] == 2 && data[i+1] == 2 else { return nil }
            let sw = (Int(data[i+2]) << 8) | Int(data[i+3])
            i = data.index(i, offsetBy: 4)

            // Decode 4 channels (R, G, B, E) separately
            var ch = [[UInt8]](repeating: [UInt8](repeating: 0, count: sw), count: 4)
            for c in 0..<4 {
                var x = 0
                while x < sw {
                    guard i < data.endIndex else { break }
                    let code = Int(data[i]); i = data.index(after: i)
                    if code > 128 {            // run
                        let count = code - 128
                        let val = data[i]; i = data.index(after: i)
                        for _ in 0..<count { ch[c][x] = val; x += 1 }
                    } else {                   // non-run
                        for _ in 0..<code { ch[c][x] = data[i]; i = data.index(after: i); x += 1 }
                    }
                }
            }

            // RGBE → linear float
            for x in 0..<sw {
                let e = Int(ch[3][x])
                let base = (y * w + x) * 4
                if e != 0 {
                    let scale = pow(2.0, Float(e) - 136.0)   // = 2^(e-128) / 256
                    pixels[base]   = Float(ch[0][x]) * scale
                    pixels[base+1] = Float(ch[1][x]) * scale
                    pixels[base+2] = Float(ch[2][x]) * scale
                }
                pixels[base+3] = 1.0
            }
        }
        return (pixels, w, h)
    }

    /// 1×1 mid-grey fallback so the shader binding is never nil.
    private func makeFallbackEnvTexture() {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float, width: 1, height: 1, mipmapped: false)
        desc.usage       = .shaderRead
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { return }
        var pixel: [Float] = [0.5, 0.5, 0.5, 1.0]
        pixel.withUnsafeBytes { ptr in
            tex.replace(region: MTLRegionMake2D(0, 0, 1, 1),
                        mipmapLevel: 0,
                        withBytes: ptr.baseAddress!,
                        bytesPerRow: 16)
        }
        envTexture = tex
    }

    private func setupUniforms() {
        uniformBuf = device.makeBuffer(length: MemoryLayout<Uniforms>.stride,
                                       options: .storageModeShared)
    }

    // MARK: - Model loading (public API)

    /// Replace all models with a freshly loaded one and reset camera.
    func loadModel(url: URL) throws {
        models.removeAll()
        mergedNormalBuf  = nil
        mergedIndexBuf   = nil
        modelInstanceBuf = nil
        instanceAS       = nil
        selectedModelIndex = 0
        sceneScale  = 1.0
        sceneFloorZ = 0.0

        let data = try ModelLoader.load(url: url, device: device)
        try addModelEntry(data: data, isPrimary: true)

        // Reset camera to sensible default for the first model
        orbitDist = 0.55
        orbitX    = Float.pi / 8
        orbitY    = 0
        frameIndex = 0
    }

    /// Append a new model alongside existing ones (no camera reset).
    func appendModel(url: URL) throws {
        let data = try ModelLoader.load(url: url, device: device)
        try addModelEntry(data: data, isPrimary: false)
        selectedModelIndex = models.count - 1
        frameIndex = 0
    }

    // MARK: - Internal model entry construction

    private func addModelEntry(data: ModelData, isPrimary: Bool) throws {
        let modelIndex = models.count
        let xOffset: Float = 0.0

        let (transform, normalMatrix, halfHeight) = computeTransform(bounds: data.bounds,
                                                                      xOffset: xOffset,
                                                                      isPrimary: isPrimary)

        // Normal base offset: this model's normals start after all previous models' normals
        let normalBase = models.reduce(0) { $0 + $1.normals.count }
        // Index element offset: this model's triangle indices start here in the merged buffer
        let indexBase  = models.reduce(0) { $0 + $1.adjustedIndices.count }

        // Shift each index by normalBase so it references the right slot in the merged normal buffer
        let adjustedIndices = data.indices.map { $0 + UInt32(normalBase) }

        // Vertex GPU buffer (local space — used only for primAS)
        let vertBuf = device.makeBuffer(bytes: data.vertices,
                                        length: MemoryLayout<SIMD3<Float>>.stride * data.vertices.count,
                                        options: .storageModeShared)!

        // Index GPU buffer with local (un-adjusted) indices — primAS uses these directly
        let idxBuf = device.makeBuffer(bytes: data.indices,
                                       length: MemoryLayout<UInt32>.stride * data.indices.count,
                                       options: .storageModeShared)!

        guard let primAS = buildModelPrimAS(vertexBuf: vertBuf, indexBuf: idxBuf,
                                            triCount: data.indices.count / 3)
        else { throw ModelLoaderError.emptyGeometry }

        let entry = ModelEntry(
            vertexBuf:       vertBuf,
            normals:         data.normals,
            adjustedIndices: adjustedIndices,
            triCount:        data.indices.count / 3,
            indexOffset:     indexBase,
            halfHeight:      halfHeight,
            xOffset:         xOffset,
            material:        .gold,
            transform:       transform,
            normalMatrix:    normalMatrix,
            primAS:          primAS
        )
        models.append(entry)

        rebuildMergedBuffers()
        rebuildModelInstanceBuf()
        buildInstanceAS()
    }

    // MARK: - Transform helpers

    private func computeTransform(bounds: MDLAxisAlignedBoundingBox, xOffset: Float, isPrimary: Bool)
        -> (transform: simd_float4x4, normalMatrix: simd_float4x4, halfHeight: Float)
    {
        let minB   = SIMD3<Float>(bounds.minBounds.x, bounds.minBounds.y, bounds.minBounds.z)
        let maxB   = SIMD3<Float>(bounds.maxBounds.x, bounds.maxBounds.y, bounds.maxBounds.z)

        let scale: Float
        let floorZ: Float   // Z translation to put the model on the floor

        if isPrimary {
            // Primary model defines the scene scale and floor reference
            let extent = maxB - minB
            let maxDim = max(max(extent.x, extent.y), extent.z)
            scale  = 0.12 / max(maxDim, 1e-6)
            floorZ = minB.z * scale
            sceneScale  = scale
            sceneFloorZ = floorZ
        } else {
            // Appended models (e.g. gemstone for a ring) share the same scale
            // and floor reference so they sit at the exact same Z as the primary.
            scale  = sceneScale
            floorZ = sceneFloorZ
        }

        let cx = (minB.x + maxB.x) * 0.5 * scale
        let cy = (minB.y + maxB.y) * 0.5 * scale
        let halfHeight = (maxB.z - minB.z) * 0.5 * scale

        let transform = simd_float4x4(translating: SIMD3(xOffset - cx, -cy, -floorZ))
                      * simd_float4x4(scaling: SIMD3(repeating: scale))
        let normalMatrix = simd_transpose(simd_inverse(transform))

        return (transform, normalMatrix, halfHeight)
    }

    // MARK: - Primitive AS building

    private func buildModelPrimAS(vertexBuf: MTLBuffer, indexBuf: MTLBuffer,
                                   triCount: Int) -> (any MTLAccelerationStructure)? {
        let geoDesc           = MTLAccelerationStructureTriangleGeometryDescriptor()
        geoDesc.vertexBuffer  = vertexBuf
        geoDesc.vertexFormat  = .float3
        geoDesc.vertexStride  = MemoryLayout<SIMD3<Float>>.stride
        geoDesc.indexBuffer   = indexBuf
        geoDesc.indexType     = .uint32
        geoDesc.triangleCount = triCount

        let asDesc = MTLPrimitiveAccelerationStructureDescriptor()
        asDesc.geometryDescriptors = [geoDesc]

        let cb = commandQueue.makeCommandBuffer()!
        let as_ = buildPrimAS(desc: asDesc, cb: cb)
        cb.commit()
        cb.waitUntilCompleted()
        return as_
    }

    private func buildPrimAS(desc: MTLPrimitiveAccelerationStructureDescriptor,
                              cb: MTLCommandBuffer) -> (any MTLAccelerationStructure)? {
        let sizes   = device.accelerationStructureSizes(descriptor: desc)
        guard let as_ = device.makeAccelerationStructure(size: sizes.accelerationStructureSize),
              let scratch = device.makeBuffer(length: max(sizes.buildScratchBufferSize, 1),
                                              options: .storageModePrivate) else { return nil }
        let enc = cb.makeAccelerationStructureCommandEncoder()!
        enc.build(accelerationStructure: as_,
                  descriptor: desc,
                  scratchBuffer: scratch,
                  scratchBufferOffset: 0)
        enc.endEncoding()
        return as_
    }

    // MARK: - Merged GPU buffer rebuild

    private func rebuildMergedBuffers() {
        guard !models.isEmpty else { return }
        var allNormals: [SIMD3<Float>] = []
        var allIndices: [UInt32]       = []
        for entry in models {
            allNormals.append(contentsOf: entry.normals)
            allIndices.append(contentsOf: entry.adjustedIndices)
        }
        mergedNormalBuf = device.makeBuffer(bytes: allNormals,
                                            length: MemoryLayout<SIMD3<Float>>.stride * allNormals.count,
                                            options: .storageModeShared)
        mergedIndexBuf  = device.makeBuffer(bytes: allIndices,
                                            length: MemoryLayout<UInt32>.stride * allIndices.count,
                                            options: .storageModeShared)
    }

    private func rebuildModelInstanceBuf() {
        guard !models.isEmpty else { return }
        var instances: [ModelInstanceData] = models.map { entry in
            let mat = entry.material
            var mi = ModelInstanceData()
            mi.baseColorMetallic = SIMD4(mat.baseColor.x, mat.baseColor.y,
                                         mat.baseColor.z, mat.metallic)
            mi.roughnessIor    = SIMD4(mat.roughness, mat.ior, 0, 0)
            mi.clearcoatParams = SIMD4(mat.clearcoat, mat.clearcoatRoughness, 0, 0)
            mi.normalMatrix    = entry.normalMatrix
            mi.indexOffset     = UInt32(entry.indexOffset)
            mi.triCount        = UInt32(entry.triCount)
            mi.isStone         = mat.isStone ? 1 : 0
            mi.pad             = 0
            return mi
        }
        modelInstanceBuf = device.makeBuffer(bytes: &instances,
                                             length: MemoryLayout<ModelInstanceData>.stride * instances.count,
                                             options: .storageModeShared)
    }

    // MARK: - Instance AS

    private func buildInstanceAS() {
        guard !models.isEmpty, let fAS = floorPrimAS else { return }

        var prims: [any MTLAccelerationStructure] = models.map { $0.primAS }
        prims.append(fAS)

        var insts: [MTLAccelerationStructureInstanceDescriptor] = []
        for (i, entry) in models.enumerated() {
            var inst = MTLAccelerationStructureInstanceDescriptor()
            inst.accelerationStructureIndex = UInt32(i)
            inst.mask    = 0xFF
            inst.options = .opaque
            inst.transformationMatrix = makePackedTransform(entry.transform)
            insts.append(inst)
        }

        // Floor — always last
        var floorInst = MTLAccelerationStructureInstanceDescriptor()
        floorInst.accelerationStructureIndex = UInt32(models.count)
        floorInst.mask    = 0xFF
        floorInst.options = .opaque
        floorInst.transformationMatrix = makePackedTransform(matrix_identity_float4x4)
        insts.append(floorInst)

        let instBuf = device.makeBuffer(
            bytes: &insts,
            length: MemoryLayout<MTLAccelerationStructureInstanceDescriptor>.stride * insts.count,
            options: .storageModeShared)!

        let iDesc = MTLInstanceAccelerationStructureDescriptor()
        iDesc.instancedAccelerationStructures = prims
        iDesc.instanceCount = insts.count
        iDesc.instanceDescriptorBuffer = instBuf

        let sizes   = device.accelerationStructureSizes(descriptor: iDesc)
        guard let iAS = device.makeAccelerationStructure(size: sizes.accelerationStructureSize),
              let scratch = device.makeBuffer(length: max(sizes.buildScratchBufferSize, 1),
                                              options: .storageModePrivate) else { return }

        let cb  = commandQueue.makeCommandBuffer()!
        let enc = cb.makeAccelerationStructureCommandEncoder()!
        enc.build(accelerationStructure: iAS,
                  descriptor: iDesc,
                  scratchBuffer: scratch,
                  scratchBufferOffset: 0)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()

        instanceAS = iAS
    }

    /// MTLPackedFloat4x3 via raw byte writes (iOS 26 SDK: labeled init unavailable)
    private func makePackedTransform(_ m: simd_float4x4) -> MTLPackedFloat4x3 {
        var t = MTLPackedFloat4x3()
        let src = [m.columns.0, m.columns.1, m.columns.2, m.columns.3]
        withUnsafeMutableBytes(of: &t) { raw in
            for (i, col) in src.enumerated() {
                raw.storeBytes(of: col.x, toByteOffset: i * 12 + 0, as: Float.self)
                raw.storeBytes(of: col.y, toByteOffset: i * 12 + 4, as: Float.self)
                raw.storeBytes(of: col.z, toByteOffset: i * 12 + 8, as: Float.self)
            }
        }
        return t
    }

    // MARK: - Textures

    private func rebuildTextures(size: CGSize) {
        let w = Int(size.width), h = Int(size.height)
        guard w > 0, h > 0 else { return }

        // Ray-traced accumulation buffers (full 32-bit HDR)
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float, width: w, height: h, mipmapped: false)
        d.storageMode = .private
        d.usage = [.shaderRead, .shaderWrite]
        outputTexture       = device.makeTexture(descriptor: d)
        accumulationTexture = device.makeTexture(descriptor: d)

        // Bloom textures — 16-bit float is plenty for the blur intermediates
        let bd = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        bd.storageMode = .private
        bd.usage = [.shaderRead, .shaderWrite, .renderTarget]
        bloomThresholdTexture = device.makeTexture(descriptor: bd)
        bloomBlurTexture      = device.makeTexture(descriptor: bd)
        glitterTexture        = device.makeTexture(descriptor: bd)
    }

    // MARK: - Camera & material controls

    func orbit(deltaX: Float, deltaY: Float) {
        orbitY += deltaX * 0.005
        orbitX += deltaY * 0.005
        orbitX  = max(-Float.pi / 2.2, min(Float.pi / 2.2, orbitX))
        frameIndex = 0
    }

    func zoom(scale: Float) {
        orbitDist = max(0.05, min(5.0, orbitDist / scale))
        frameIndex = 0
    }

    /// Set material on the currently selected model.
    func setMaterial(_ m: MaterialType) {
        guard selectedModelIndex < models.count else { return }
        models[selectedModelIndex].material = m
        rebuildModelInstanceBuf()
        frameIndex = 0
    }

    func selectModel(at index: Int) {
        guard index < models.count else { return }
        selectedModelIndex = index
        frameIndex = 0
    }

    /// Material of the currently selected model (for syncing UI).
    var selectedModelMaterial: MaterialType {
        guard selectedModelIndex < models.count else { return .gold }
        return models[selectedModelIndex].material
    }

    var modelCount: Int { models.count }

    // MARK: - Uniforms

    private func sceneCenter() -> SIMD3<Float> {
        guard !models.isEmpty else { return .zero }
        var sumX: Float = 0
        var sumZ: Float = 0
        for entry in models {
            sumX += entry.xOffset
            sumZ += entry.halfHeight
        }
        return SIMD3(sumX / Float(models.count), 0, sumZ / Float(models.count))
    }

    private func cameraPosition() -> SIMD3<Float> {
        let center = sceneCenter()
        let cosX = cos(orbitX), sinX = sin(orbitX)
        let cosY = cos(orbitY), sinY = sin(orbitY)
        return center + SIMD3(
            orbitDist * cosX * sinY,
            orbitDist * cosX * cosY,
            orbitDist * sinX)
    }

    private func updateUniforms(size: CGSize) {
        let center  = sceneCenter()
        let camPos  = cameraPosition()
        let target  = center
        let forward = simd_normalize(target - camPos)
        let worldUp = SIMD3<Float>(0, 0, 1)
        let right   = simd_normalize(simd_cross(forward, worldUp))
        let up      = simd_cross(right, forward)

        let fovY: Float = Float.pi / 4.0
        let tanHalf = tan(fovY * 0.5)

        var u = Uniforms()
        u.width      = UInt32(size.width)
        u.height     = UInt32(size.height)
        u.frameIndex = frameIndex
        u.modelCount = UInt32(models.count)

        u.cameraOrigin  = SIMD4(camPos.x,  camPos.y,  camPos.z,  tanHalf)
        u.cameraForward = SIMD4(forward.x, forward.y, forward.z, 0)
        u.cameraRight   = SIMD4(right.x,   right.y,   right.z,   0)
        u.cameraUp      = SIMD4(up.x,      up.y,      up.z,      0)

        let keyDir = simd_normalize(SIMD3<Float>(-0.55, -0.30, -1.0))
        u.lightDirIntensity = SIMD4(keyDir.x, keyDir.y, keyDir.z, 4.5)
        u.lightColor        = SIMD4(1.00, 0.95, 0.85, 0)

        let fillDir = simd_normalize(SIMD3<Float>(0.75, 0.25, -0.50))
        u.fillLightDirIntensity = SIMD4(fillDir.x, fillDir.y, fillDir.z, 1.4)
        u.fillLightColor        = SIMD4(0.65, 0.80, 1.00, 0)

        let rimDir = simd_normalize(SIMD3<Float>(0.10, 0.92, -0.30))
        u.rimLightDirIntensity = SIMD4(rimDir.x, rimDir.y, rimDir.z, 2.0)
        u.rimLightColor        = SIMD4(1.00, 0.80, 0.42, 0)

        u.envParams        = SIMD4(0.8, exposure, 0, 0)
        u.floorReflection  = floorReflection ? 1 : 0
        u.floorEnabled     = floorEnabled     ? 1 : 0

        uniformBuf.contents().storeBytes(of: u, as: Uniforms.self)
    }

    // MARK: - MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        viewportSize = size
        rebuildTextures(size: size)
        frameIndex = 0
    }

    func draw(in view: MTKView) {
        guard let cb = commandQueue.makeCommandBuffer(),
              let drawable = view.currentDrawable,
              let outTex   = outputTexture,
              let accTex   = accumulationTexture,
              viewportSize.width > 0 else { return }

        updateUniforms(size: viewportSize)

        // ── Ray tracing pass ────────────────────────────────────────────────
        if let iAS      = instanceAS,
           let mNorm    = mergedNormalBuf,
           let mIdx     = mergedIndexBuf,
           let mInstBuf = modelInstanceBuf
        {
            let comp = cb.makeComputeCommandEncoder()!
            comp.setComputePipelineState(rtPipeline)
            comp.setBuffer(uniformBuf, offset: 0, index: 0)
            comp.setAccelerationStructure(iAS, bufferIndex: 1)
            comp.setBuffer(mNorm,      offset: 0, index: 2)
            comp.setBuffer(mIdx,       offset: 0, index: 3)
            comp.setBuffer(mInstBuf,   offset: 0, index: 4)
            comp.setTexture(outTex,     index: 0)
            comp.setTexture(accTex,     index: 1)
            comp.setTexture(envTexture, index: 2)

            comp.useResource(iAS, usage: .read)
            for entry in models { comp.useResource(entry.primAS, usage: .read) }
            if let fpAS = floorPrimAS { comp.useResource(fpAS, usage: .read) }

            let tgs = MTLSize(width: 8, height: 8, depth: 1)
            let tgc = MTLSize(
                width:  (Int(viewportSize.width)  + 7) / 8,
                height: (Int(viewportSize.height) + 7) / 8,
                depth: 1)
            comp.dispatchThreadgroups(tgc, threadsPerThreadgroup: tgs)
            comp.endEncoding()

            frameIndex += 1
        }

        // ── Bloom threshold pass ─────────────────────────────────────────────
        // Extracts HDR pixels above luminance 1.8 (bright specular + gem facets).
        if let bloomThr = bloomThresholdTexture {
            let btRpd = MTLRenderPassDescriptor()
            btRpd.colorAttachments[0].texture    = bloomThr
            btRpd.colorAttachments[0].loadAction  = .dontCare
            btRpd.colorAttachments[0].storeAction = .store

            let btEnc = cb.makeRenderCommandEncoder(descriptor: btRpd)!
            btEnc.setRenderPipelineState(bloomThresholdPipeline)
            btEnc.setFragmentTexture(outTex, index: 0)
            var threshold: Float = 1.8
            btEnc.setFragmentBytes(&threshold, length: MemoryLayout<Float>.stride, index: 0)
            btEnc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
            btEnc.endEncoding()
        }

        // ── Bloom blur pass (MPS Gaussian, sigma 8) ──────────────────────────
        if let bloomThr = bloomThresholdTexture, let bloomBlur = bloomBlurTexture {
            let blur = MPSImageGaussianBlur(device: device, sigma: 8.0)
            blur.encode(commandBuffer: cb,
                        sourceTexture: bloomThr,
                        destinationTexture: bloomBlur)
        }

        // ── Glitter star-filter pass ─────────────────────────────────────────
        // Builds a 4-point diffraction star around bright metal highlights.
        if let glitterTex = glitterTexture {
            let grpd = MTLRenderPassDescriptor()
            grpd.colorAttachments[0].texture    = glitterTex
            grpd.colorAttachments[0].loadAction  = .dontCare
            grpd.colorAttachments[0].storeAction = .store

            let gEnc = cb.makeRenderCommandEncoder(descriptor: grpd)!
            gEnc.setRenderPipelineState(glitterPipeline)
            gEnc.setFragmentTexture(outTex, index: 0)
            var texSize = SIMD2<Float>(Float(viewportSize.width), Float(viewportSize.height))
            gEnc.setFragmentBytes(&texSize, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
            gEnc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
            gEnc.endEncoding()
        }

        // ── Display pass — merge scene + bloom + glitter, tone map ───────────
        guard let rpd = view.currentRenderPassDescriptor else {
            cb.present(drawable); cb.commit(); return
        }
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0.05, green: 0.04, blue: 0.06, alpha: 1)

        let rend = cb.makeRenderCommandEncoder(descriptor: rpd)!
        rend.setRenderPipelineState(displayPipeline)
        var exp = exposure
        rend.setFragmentBytes(&exp, length: MemoryLayout<Float>.stride, index: 0)
        var gs = glitterStrength
        rend.setFragmentBytes(&gs,  length: MemoryLayout<Float>.stride, index: 1)
        rend.setFragmentTexture(outTex,           index: 0)
        rend.setFragmentTexture(bloomBlurTexture, index: 1)
        rend.setFragmentTexture(glitterTexture,   index: 2)
        rend.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        rend.endEncoding()

        cb.present(drawable)
        cb.commit()
    }
}
