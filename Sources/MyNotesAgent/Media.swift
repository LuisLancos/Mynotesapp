import AppKit
import AVFoundation
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

/// What a note's card points to, as an agent is told about it.
public enum AttachmentKind: String {
    case picture, video, audio, pdf, text, document, file, folder, link, email

    public var label: String {
        switch self {
        case .picture: return "Picture"
        case .video: return "Video"
        case .audio: return "Audio"
        case .pdf: return "PDF"
        case .text: return "Text file"
        case .document: return "Document"
        case .file: return "File"
        case .folder: return "Folder"
        case .link: return "Link"
        case .email: return "Email"
        }
    }

    public static func of(path: String) -> AttachmentKind {
        let ext = (path as NSString).pathExtension.lowercased()
        if ["env", "md", "markdown", "txt", "log", "csv", "tsv", "yaml", "yml", "toml", "ini", "conf", "json", "xml", "sql", "sh", "py", "swift", "js", "ts", "tsx", "jsx", "java", "kt", "go", "rs", "rb", "php", "c", "h", "cpp", "hpp", "cs", "css", "scss", "html", "htm", "hujson", "ipynb"].contains(ext) {
            return .text
        }
        if ["rtf", "rtfd", "doc", "docx", "odt", "webarchive"].contains(ext) { return .document }
        guard let type = UTType(filenameExtension: ext) else { return .file }
        if type.conforms(to: .image) { return .picture }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .text) || type.conforms(to: .sourceCode) { return .text }
        return .file
    }
}

/// Reads pictures, videos and documents for agents: pictures made small enough to send, frames
/// from videos, the words in pictures and PDFs. Nothing here writes anything.
public enum Media {
    public struct Picture {
        public var data: Data
        public var mimeType: String
        public var pixelWidth: Int
        public var pixelHeight: Int
    }

    /// The picture at `url`, no longer than `maxSide` pixels on its long side, as PNG or JPEG.
    public static func picture(at url: URL, maxSide: Int) -> Picture? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let type = CGImageSourceGetType(source) as String?
        // Small PNG and JPEG files go as they are.
        if max(width, height) <= maxSide, width > 0,
           let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= 900_000,
           let type, type == UTType.png.identifier || type == UTType.jpeg.identifier,
           let data = try? Data(contentsOf: url) {
            return Picture(data: data, mimeType: type == UTType.png.identifier ? "image/png" : "image/jpeg",
                           pixelWidth: width, pixelHeight: height)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return encode(image)
    }

    /// A picture as PNG when it has see-through parts, otherwise as JPEG.
    public static func encode(_ image: CGImage) -> Picture? {
        let alpha = image.alphaInfo
        let clear = !(alpha == .none || alpha == .noneSkipFirst || alpha == .noneSkipLast)
        let type = clear ? UTType.png : UTType.jpeg
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return Picture(data: data as Data, mimeType: clear ? "image/png" : "image/jpeg",
                       pixelWidth: image.width, pixelHeight: image.height)
    }

    /// The words written in a picture, read on this Mac. Empty when there are none.
    public static func text(inPictureAt url: URL) -> String {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 2400,
              ] as CFDictionary) else { return "" }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    public struct VideoInfo {
        public var seconds: Double
        public var pixelWidth: Int
        public var pixelHeight: Int
        public var frames: [(seconds: Double, picture: Picture)]
    }

    /// How long a video is, and `count` frames spread through it.
    public static func video(at url: URL, frames count: Int, maxSide: Int) async -> VideoInfo? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration) else { return nil }
        let seconds = duration.seconds.isFinite ? duration.seconds : 0
        var size = CGSize.zero
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let natural = try? await track.load(.naturalSize),
           let transform = try? await track.load(.preferredTransform) {
            let turned = natural.applying(transform)
            size = CGSize(width: abs(turned.width), height: abs(turned.height))
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxSide, height: maxSide)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
        var frames: [(Double, Picture)] = []
        if count > 0 {
            let points: [Double] = count == 1 ? [min(1, seconds / 2)]
                : (0..<count).map { seconds * (0.1 + 0.8 * Double($0) / Double(count - 1)) }
            for point in points {
                if let (image, actual) = try? await generator.image(at: CMTime(seconds: point, preferredTimescale: 600)),
                   let picture = encode(image) {
                    frames.append((actual.seconds, picture))
                }
            }
        }
        return VideoInfo(seconds: seconds, pixelWidth: Int(size.width), pixelHeight: Int(size.height), frames: frames)
    }

    /// How long a sound file plays.
    public static func duration(ofAudioAt url: URL) async -> Double? {
        guard let duration = try? await AVURLAsset(url: url).load(.duration), duration.seconds.isFinite else { return nil }
        return duration.seconds
    }

    /// The text of a PDF, and how many pages it has.
    public static func pdf(at url: URL) -> (text: String, pages: Int)? {
        guard let document = PDFDocument(url: url) else { return nil }
        return (document.string ?? "", document.pageCount)
    }

    /// The words of a text file, or of a Word, RTF or similar document.
    public static func text(ofFileAt url: URL, kind: AttachmentKind) -> String? {
        if kind == .document {
            return (try? NSAttributedString(url: url, options: [:], documentAttributes: nil))?.string
        }
        if let text = try? String(contentsOf: url, encoding: .utf8) { return text }
        if let data = try? Data(contentsOf: url) { return String(decoding: data, as: UTF8.self) }
        return nil
    }

    public static func duration(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    public static func size(ofFileAt url: URL) -> String? {
        guard let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return nil }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
