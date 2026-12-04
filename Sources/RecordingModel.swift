import Foundation

struct RecordingItem: Identifiable, Codable, Equatable {
    let id: UUID
    var title: String
    var fileName: String
    var createdAt: Date
    var duration: TimeInterval
    var isFavorite: Bool
    var transcript: String
    var note: String

    var fileURL: URL {
        RecordingStore.documentsDirectory.appendingPathComponent(fileName)
    }

    var fileSizeText: String {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let size = attrs[.size] as? Int64 else {
            return "0 KB"
        }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}

enum RecordingStore {
    static var documentsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static var metadataURL: URL {
        documentsDirectory.appendingPathComponent("recordings_index.json")
    }

    static func load() -> [RecordingItem] {
        guard let data = try? Data(contentsOf: metadataURL),
              let decoded = try? JSONDecoder().decode([RecordingItem].self, from: data) else {
            return []
        }
        return decoded.filter { FileManager.default.fileExists(atPath: $0.fileURL.path) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    static func save(_ items: [RecordingItem]) {
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: metadataURL, options: .atomic)
        }
    }
}
