import SwiftUI
import CoreTransferable
import UniformTypeIdentifiers

/// A picked video copied into an owned temp URL, so it survives after the PhotosPicker item
/// is released. Uses `FileRepresentation` per the modern Transferable pattern.
struct VideoFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { file in
            SentTransferredFile(file.url)
        } importing: { received in
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent("picked-\(UUID().uuidString).mov")
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: received.file, to: dest)
            return VideoFile(url: dest)
        }
    }
}
