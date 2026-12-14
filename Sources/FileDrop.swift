import Foundation
import UniformTypeIdentifiers

enum FileDrop {
    static let type = UTType.fileURL.identifier

    @MainActor static func resolve(_ provider: NSItemProvider) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type, options: nil) { value, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                let url: URL?
                switch value {
                case let file as URL:
                    url = file
                case let data as Data:
                    url = URL(dataRepresentation: data, relativeTo: nil)
                case let text as String:
                    url = URL(string: text)
                default:
                    url = nil
                }
                guard let url, url.isFileURL, !url.hasDirectoryPath else {
                    continuation.resume(throwing: DropError.invalidFile)
                    return
                }
                continuation.resume(returning: url)
            }
        }
    }

    private enum DropError: LocalizedError {
        case invalidFile

        var errorDescription: String? {
            "请从访达拖入一个本地视频文件，例如 MP4 或 MOV。"
        }
    }
}
