import Foundation
import ModelIO
import MetalKit

/// Exportiert Mesh-Daten als OBJ-Datei mit maximaler Qualität
class OBJExportService {

    private let fileManager = FileManager.default

    private var scansDirectory: URL {
        let documentsPath = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        let scansPath = documentsPath.appendingPathComponent("WohnmobilScans", isDirectory: true)

        if !fileManager.fileExists(atPath: scansPath.path) {
            try? fileManager.createDirectory(at: scansPath, withIntermediateDirectories: true)
        }

        return scansPath
    }

    // MARK: - OBJ-Export

    /// Exportiert Mesh-Daten als OBJ-Datei
    func exportToOBJ(mesh: MeshData, name: String, config: ExportConfig) -> URL? {
        let fileName = sanitizeFileName(name)
        let objURL = scansDirectory.appendingPathComponent("\(fileName).obj")
        let mtlURL = scansDirectory.appendingPathComponent("\(fileName).mtl")

        // OBJ-Datei schreiben
        var objContent = "# WohnmobilScanner OBJ Export\n"
        objContent += "# Vertices: \(mesh.vertexCount)\n"
        objContent += "# Faces: \(mesh.faceCount)\n"
        objContent += "# Exportiert: \(ISO8601DateFormatter().string(from: Date()))\n\n"

        if config.includeTextures {
            objContent += "mtllib \(fileName).mtl\n"
            objContent += "usemtl default\n\n"
        }

        // Vertices schreiben
        objContent += "# Vertices\n"
        for vertex in mesh.vertices {
            objContent += String(format: "v %.8f %.8f %.8f\n", vertex.x, vertex.y, vertex.z)
        }
        objContent += "\n"

        // Normalen schreiben
        if config.includeNormals && !mesh.normals.isEmpty {
            objContent += "# Normals\n"
            for normal in mesh.normals {
                objContent += String(format: "vn %.6f %.6f %.6f\n", normal.x, normal.y, normal.z)
            }
            objContent += "\n"
        }

        // Texturkoordinaten schreiben
        if !mesh.textureCoordinates.isEmpty {
            objContent += "# Texture Coordinates\n"
            for texCoord in mesh.textureCoordinates {
                objContent += String(format: "vt %.6f %.6f\n", texCoord.x, texCoord.y)
            }
            objContent += "\n"
        }

        // Faces schreiben (1-basierte Indizes in OBJ)
        objContent += "# Faces\n"
        for face in mesh.faces {
            var faceStr = "f"
            for index in face {
                let oneBasedIndex = index + 1
                if config.includeNormals && !mesh.normals.isEmpty {
                    faceStr += " \(oneBasedIndex)//\(oneBasedIndex)"
                } else {
                    faceStr += " \(oneBasedIndex)"
                }
            }
            objContent += faceStr + "\n"
        }

        // Dateien schreiben
        do {
            try objContent.write(to: objURL, atomically: true, encoding: .utf8)

            // MTL-Datei (Material)
            if config.includeTextures {
                let mtlContent = """
                # WohnmobilScanner Material
                newmtl default
                Ka 0.2 0.2 0.2
                Kd 0.8 0.8 0.8
                Ks 0.0 0.0 0.0
                Ns 0.0
                d 1.0
                illum 1
                """
                try mtlContent.write(to: mtlURL, atomically: true, encoding: .utf8)
            }

            return objURL
        } catch {
            print("OBJ-Export fehlgeschlagen: \(error.localizedDescription)")
            return nil
        }
    }

    /// Exportiert mit ModelIO für maximale Kompatibilität
    func exportWithModelIO(mesh: MeshData, name: String) -> URL? {
        let fileName = sanitizeFileName(name)
        let url = scansDirectory.appendingPathComponent("\(fileName).obj")

        // MDLMesh aus Daten erstellen
        let allocator = MTKMeshBufferAllocator(device: MTLCreateSystemDefaultDevice()!)

        let vertexData = Data(bytes: mesh.vertices, count: mesh.vertices.count * MemoryLayout<SIMD3<Float>>.stride)
        let vertexBuffer = allocator.newBuffer(with: vertexData, type: .vertex)

        let vertexDescriptor = MDLVertexDescriptor()
        vertexDescriptor.attributes[0] = MDLVertexAttribute(
            name: MDLVertexAttributePosition,
            format: .float3,
            offset: 0,
            bufferIndex: 0
        )

        if !mesh.normals.isEmpty {
            let normalData = Data(bytes: mesh.normals, count: mesh.normals.count * MemoryLayout<SIMD3<Float>>.stride)
            vertexDescriptor.attributes[1] = MDLVertexAttribute(
                name: MDLVertexAttributeNormal,
                format: .float3,
                offset: 0,
                bufferIndex: 1
            )
        }

        vertexDescriptor.layouts[0] = MDLVertexBufferLayout(stride: MemoryLayout<SIMD3<Float>>.stride)

        // Index-Buffer
        let indices = mesh.faces.flatMap { $0 }
        let indexData = Data(bytes: indices, count: indices.count * MemoryLayout<UInt32>.stride)
        let indexBuffer = allocator.newBuffer(with: indexData, type: .index)

        let submesh = MDLSubmesh(
            indexBuffer: indexBuffer,
            indexCount: indices.count,
            indexType: .uInt32,
            geometryType: .triangles,
            material: nil
        )

        let mdlMesh = MDLMesh(
            vertexBuffer: vertexBuffer,
            vertexCount: mesh.vertexCount,
            descriptor: vertexDescriptor,
            submeshes: [submesh]
        )

        // Asset erstellen und exportieren
        let asset = MDLAsset()
        asset.add(mdlMesh)

        do {
            try asset.export(to: url)
            return url
        } catch {
            print("ModelIO-Export fehlgeschlagen: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Scan-Verwaltung

    func listSavedScans() -> [SavedScan] {
        guard let files = try? fileManager.contentsOfDirectory(
            at: scansDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .creationDateKey],
            options: .skipsHiddenFiles
        ) else {
            return []
        }

        return files
            .filter { $0.pathExtension == "obj" }
            .compactMap { url -> SavedScan? in
                let attributes = try? fileManager.attributesOfItem(atPath: url.path)
                let fileSize = attributes?[.size] as? Int64 ?? 0
                let creationDate = attributes?[.creationDate] as? Date ?? Date()

                let name = url.deletingPathExtension().lastPathComponent
                let mode: ScanMode = name.lowercased().contains("boden") ? .floor : .surface

                // Vertex/Face Count aus OBJ-Datei Header lesen
                var vertexCount = 0
                var faceCount = 0
                if let content = try? String(contentsOf: url, encoding: .utf8) {
                    let lines = content.prefix(10).split(separator: "\n")
                    for line in lines {
                        if line.contains("Vertices:") {
                            vertexCount = Int(line.split(separator: ":").last?.trimmingCharacters(in: .whitespaces) ?? "0") ?? 0
                        }
                        if line.contains("Faces:") {
                            faceCount = Int(line.split(separator: ":").last?.trimmingCharacters(in: .whitespaces) ?? "0") ?? 0
                        }
                    }
                }

                return SavedScan(
                    id: UUID(),
                    name: name,
                    date: creationDate,
                    mode: mode,
                    fileURL: url,
                    fileSize: fileSize,
                    vertexCount: vertexCount,
                    faceCount: faceCount
                )
            }
            .sorted { $0.date > $1.date }
    }

    func deleteScan(_ scan: SavedScan) {
        try? fileManager.removeItem(at: scan.fileURL)

        // Auch zugehörige MTL-Datei löschen
        let mtlURL = scan.fileURL.deletingPathExtension().appendingPathExtension("mtl")
        try? fileManager.removeItem(at: mtlURL)
    }

    func shareScan(_ scan: SavedScan) -> [URL] {
        var urls = [scan.fileURL]
        let mtlURL = scan.fileURL.deletingPathExtension().appendingPathExtension("mtl")
        if fileManager.fileExists(atPath: mtlURL.path) {
            urls.append(mtlURL)
        }
        return urls
    }

    // MARK: - Hilfsmethoden

    private func sanitizeFileName(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return name
            .components(separatedBy: allowed.inverted)
            .joined(separator: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
    }
}
