import Foundation
import ImageIO
import MarkdownCore

enum PreviewImageLoader {
    private static let session = URLSession(configuration: .ephemeral)

    @concurrent
    static func load(_ url: URL) async throws
        -> (bitmap: CGImage, size: CGSize)?
    {
        let limit = PreviewPolicy.byteLimit
        let data: Data
        if url.isFileURL {
            let path = url.resolvingSymlinksInPath().path
            let attributes = try FileManager.default.attributesOfItem(
                atPath: path
            )
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = attributes[.size] as? NSNumber,
                  size.int64Value <= limit else { return nil }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            data = try file.read(upToCount: limit + 1) ?? Data()
            guard data.count <= limit else { return nil }
        } else {
            let (bytes, response) = try await session.bytes(from: url)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  response.expectedContentLength <= limit else { return nil }
            var buffer = Data()
            for try await byte in bytes {
                guard buffer.count < limit else { return nil }
                buffer.append(byte)
            }
            data = buffer
        }
        try Task.checkCancellation()
        // Decode only the first frame, after inspecting its dimensions.
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(
            data as CFData, options
        ), let info = CGImageSourceCopyPropertiesAtIndex(
            source, 0, options
        ) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              PreviewPolicy.permitsSize(width: width, height: height),
              let bitmap = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        let size = PreviewPolicy.pointSize(
            width: bitmap.width, height: bitmap.height,
            dpiX: info[kCGImagePropertyDPIWidth] as? Double,
            dpiY: info[kCGImagePropertyDPIHeight] as? Double
        )
        return (bitmap, size)
    }
}
