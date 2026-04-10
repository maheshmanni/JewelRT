import Metal
import MetalKit
import ModelIO
import simd

struct ModelData {
    let vertices: [SIMD3<Float>]
    let normals:  [SIMD3<Float>]
    let indices:  [UInt32]
    let bounds:   MDLAxisAlignedBoundingBox
}

enum ModelLoaderError: Error, LocalizedError {
    case noMeshFound
    case emptyGeometry

    var errorDescription: String? {
        switch self {
        case .noMeshFound:   return "No mesh found in file."
        case .emptyGeometry: return "Model contains no geometry."
        }
    }
}

enum ModelLoader {

    static func load(url: URL, device: MTLDevice) throws -> ModelData {
        let allocator = MTKMeshBufferAllocator(device: device)

        // Request separate position and normal streams
        let vd = MDLVertexDescriptor()
        vd.attributes[0] = MDLVertexAttribute(
            name: MDLVertexAttributePosition,
            format: .float3, offset: 0, bufferIndex: 0)
        vd.attributes[1] = MDLVertexAttribute(
            name: MDLVertexAttributeNormal,
            format: .float3, offset: 0, bufferIndex: 1)
        vd.layouts[0] = MDLVertexBufferLayout(stride: MemoryLayout<SIMD3<Float>>.stride)
        vd.layouts[1] = MDLVertexBufferLayout(stride: MemoryLayout<SIMD3<Float>>.stride)

        let asset = MDLAsset(url: url,
                             vertexDescriptor: vd,
                             bufferAllocator: allocator)

        // Convert from whatever up-axis the file uses to Z-up (our world space).
        // OBJ files are typically Y-up; without this some models float or sink.
        asset.upAxis = SIMD3<Float>(0, 0, 1)

        var allVerts:   [SIMD3<Float>] = []
        var allNormals: [SIMD3<Float>] = []
        var allIndices: [UInt32]       = []

        // Walk every MDLMesh in the asset
        let meshes = asset.childObjects(of: MDLMesh.self).compactMap { $0 as? MDLMesh }
        if meshes.isEmpty { throw ModelLoaderError.noMeshFound }

        for mesh in meshes {
            // Ensure vertex normals exist
            if !mesh.vertexDescriptor.attributes.compactMap({ $0 as? MDLVertexAttribute })
                .contains(where: { $0.name == MDLVertexAttributeNormal }) {
                mesh.addNormals(withAttributeNamed: MDLVertexAttributeNormal,
                                creaseThreshold: 0.5)
            }

            let vertexCount = mesh.vertexCount
            let indexOffset = UInt32(allVerts.count)

            // Position buffer (stream 0)
            let posMap = mesh.vertexBuffers[0].map()
            let posPtr = posMap.bytes.bindMemory(to: SIMD3<Float>.self, capacity: vertexCount)
            for i in 0..<vertexCount { allVerts.append(posPtr[i]) }

            // Normal buffer (stream 1 if separate, else stream 0)
            let normIndex = mesh.vertexBuffers.count > 1 ? 1 : 0
            let normMap   = mesh.vertexBuffers[normIndex].map()
            let normPtr   = normMap.bytes.bindMemory(to: SIMD3<Float>.self, capacity: vertexCount)
            for i in 0..<vertexCount { allNormals.append(normalize(normPtr[i])) }

            // Index buffers from each submesh
            for case let submesh as MDLSubmesh in mesh.submeshes ?? [] {
                let idxCount = submesh.indexCount
                let idxMap   = submesh.indexBuffer.map()

                switch submesh.indexType {
                case .uInt32:
                    let p = idxMap.bytes.bindMemory(to: UInt32.self, capacity: idxCount)
                    for i in 0..<idxCount { allIndices.append(p[i] + indexOffset) }
                case .uInt16:
                    let p = idxMap.bytes.bindMemory(to: UInt16.self, capacity: idxCount)
                    for i in 0..<idxCount { allIndices.append(UInt32(p[i]) + indexOffset) }
                case .uInt8:
                    let p = idxMap.bytes.bindMemory(to: UInt8.self, capacity: idxCount)
                    for i in 0..<idxCount { allIndices.append(UInt32(p[i]) + indexOffset) }
                default:
                    break
                }
            }
        }

        if allVerts.isEmpty || allIndices.isEmpty { throw ModelLoaderError.emptyGeometry }

        // Compute bounds from actual loaded vertices — asset.boundingBox can be
        // stale or in the wrong coordinate space after upAxis is applied.
        var minB = allVerts[0], maxB = allVerts[0]
        for v in allVerts {
            minB = min(minB, v)
            maxB = max(maxB, v)
        }
        var box = MDLAxisAlignedBoundingBox()
        box.minBounds = SIMD3<Float>(minB.x, minB.y, minB.z)
        box.maxBounds = SIMD3<Float>(maxB.x, maxB.y, maxB.z)

        return ModelData(vertices: allVerts,
                         normals:  allNormals,
                         indices:  allIndices,
                         bounds:   box)
    }
}
