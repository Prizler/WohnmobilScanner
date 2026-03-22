import Foundation
import simd
import ARKit

/// Enthält die gesammelten Mesh-Daten eines Scans
struct MeshData {
    var vertices: [SIMD3<Float>]
    var normals: [SIMD3<Float>]
    var faces: [[UInt32]]               // Jedes Face ist ein Array von Vertex-Indizes
    var classifications: [ARMeshClassification]
    var textureCoordinates: [SIMD2<Float>] = []

    var vertexCount: Int { vertices.count }
    var faceCount: Int { faces.count }

    var isEmpty: Bool { vertices.isEmpty }

    /// Bounding Box der gesamten Mesh-Daten
    var boundingBox: BoundingBox? {
        guard !vertices.isEmpty else { return nil }

        var minPoint = vertices[0]
        var maxPoint = vertices[0]

        for vertex in vertices {
            minPoint = min(minPoint, vertex)
            maxPoint = max(maxPoint, vertex)
        }

        return BoundingBox(min: minPoint, max: maxPoint)
    }

    /// Filtert Mesh-Daten nach Klassifikation
    func filtered(by classification: ARMeshClassification) -> MeshData {
        var filteredVertices: [SIMD3<Float>] = []
        var filteredNormals: [SIMD3<Float>] = []
        var filteredFaces: [[UInt32]] = []
        var filteredClassifications: [ARMeshClassification] = []

        var vertexMapping: [UInt32: UInt32] = [:]

        for (faceIndex, faceClassification) in classifications.enumerated() {
            guard faceClassification == classification else { continue }
            guard faceIndex < faces.count else { continue }

            let face = faces[faceIndex]
            var newFace: [UInt32] = []

            for oldIndex in face {
                if let newIndex = vertexMapping[oldIndex] {
                    newFace.append(newIndex)
                } else {
                    let newIndex = UInt32(filteredVertices.count)
                    vertexMapping[oldIndex] = newIndex
                    filteredVertices.append(vertices[Int(oldIndex)])
                    if Int(oldIndex) < normals.count {
                        filteredNormals.append(normals[Int(oldIndex)])
                    }
                    newFace.append(newIndex)
                }
            }

            filteredFaces.append(newFace)
            filteredClassifications.append(faceClassification)
        }

        return MeshData(
            vertices: filteredVertices,
            normals: filteredNormals,
            faces: filteredFaces,
            classifications: filteredClassifications
        )
    }

    /// Filtert Mesh-Daten auf eine bestimmte Höhe (für Bodenscan mit Wandanschluss)
    func filteredByHeight(maxHeight: Float, referenceFloorY: Float) -> MeshData {
        var filteredVertices: [SIMD3<Float>] = []
        var filteredNormals: [SIMD3<Float>] = []
        var filteredFaces: [[UInt32]] = []

        var vertexMapping: [UInt32: UInt32] = [:]

        for face in faces {
            // Prüfe ob alle Vertices des Face unter der maximalen Höhe liegen
            let allWithinHeight = face.allSatisfy { index in
                let vertex = vertices[Int(index)]
                return (vertex.y - referenceFloorY) <= maxHeight
            }

            guard allWithinHeight else { continue }

            var newFace: [UInt32] = []
            for oldIndex in face {
                if let newIndex = vertexMapping[oldIndex] {
                    newFace.append(newIndex)
                } else {
                    let newIndex = UInt32(filteredVertices.count)
                    vertexMapping[oldIndex] = newIndex
                    filteredVertices.append(vertices[Int(oldIndex)])
                    if Int(oldIndex) < normals.count {
                        filteredNormals.append(normals[Int(oldIndex)])
                    }
                    newFace.append(newIndex)
                }
            }

            filteredFaces.append(newFace)
        }

        return MeshData(
            vertices: filteredVertices,
            normals: filteredNormals,
            faces: filteredFaces,
            classifications: []
        )
    }
}
