import AppKit
import MyNotesCore

/// Something pasted or dropped that a note can point to.
enum IncomingItem {
    case web(String, title: String?)
    case file(URL)
}

/// Reads links, files and pictures from a pasteboard, for both paste and drag-and-drop.
enum Incoming {
    private static let urlName = NSPasteboard.PasteboardType("public.url-name")
    static let dragTypes: [NSPasteboard.PasteboardType] = [.fileURL, .URL]

    /// Pictures pasted straight from the clipboard (a screenshot, for example) are kept here.
    static var attachmentsDirectory: URL {
        AppDelegate.dataDirectory.appendingPathComponent("Attachments", isDirectory: true)
    }

    /// - Parameters:
    ///   - plainText: also accept text that is nothing but web addresses, as when an address is copied from the address bar.
    ///   - images: also accept a picture that has no file, saving it as an attachment.
    static func items(from pasteboard: NSPasteboard, plainText: Bool, images: Bool = false) -> [IncomingItem] {
        var result: [IncomingItem] = []
        for item in pasteboard.pasteboardItems ?? [] {
            if let string = item.string(forType: .fileURL), let url = URL(string: string) {
                result.append(.file((url as NSURL).filePathURL ?? url))
            } else if let string = item.string(forType: .URL), let url = URL(string: string) {
                if url.isFileURL {
                    result.append(.file((url as NSURL).filePathURL ?? url))
                } else if ReferenceFactory.webURL(from: string) != nil {
                    result.append(.web(string, title: item.string(forType: urlName)))
                }
            }
        }
        if result.isEmpty,
           let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            result = urls.map { .file($0) }
        }
        let text = pasteboard.string(forType: .string)
        if result.isEmpty, plainText, let text, let urls = ReferenceFactory.webAddresses(inPasted: text) {
            result = urls.map { .web($0.absoluteString, title: nil) }
        }
        if result.isEmpty, images, text == nil, let saved = savePicture(from: pasteboard) {
            result = [.file(saved)]
        }
        return result
    }

    private static func savePicture(from pasteboard: NSPasteboard) -> URL? {
        var png = pasteboard.data(forType: .png)
        if png == nil, let tiff = pasteboard.data(forType: .tiff), let bitmap = NSBitmapImageRep(data: tiff) {
            png = bitmap.representation(using: .png, properties: [:])
        }
        guard let png else { return nil }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let directory = attachmentsDirectory
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var url = directory.appendingPathComponent("Pasted picture \(formatter.string(from: Date())).png")
            var n = 2
            while FileManager.default.fileExists(atPath: url.path) {
                url = directory.appendingPathComponent("Pasted picture \(formatter.string(from: Date())) \(n).png")
                n += 1
            }
            try png.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}
