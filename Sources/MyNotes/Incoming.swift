import AppKit
import MyNotesCore

/// Something pasted or dropped that a note can point to.
enum IncomingItem {
    case web(String, title: String?)
    case file(URL)
    /// A message dragged out of Mail: its link and, when Mail gave it, the subject.
    case email(String, title: String?)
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
    ///   - plainText: also accept text that is nothing but web addresses, or nothing but the paths of files and
    ///     folders on this Mac, as when an address is copied from the address bar or a path from a terminal.
    ///   - images: also accept a picture that has no file, saving it as an attachment.
    static func items(from pasteboard: NSPasteboard, plainText: Bool, images: Bool = false) -> [IncomingItem] {
        var result: [IncomingItem] = []
        let files = (pasteboard.pasteboardItems ?? []).contains { $0.string(forType: .fileURL) != nil }
        if images, !files, pasteboard.availableType(from: [.png, .tiff]) != nil {
            // A picture copied from a web page comes with its address, and a screenshot with nothing else:
            // both are the picture. Copied text that merely has a picture of itself alongside stays text.
            let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let isJustAnAddress = !text.isEmpty && ReferenceFactory.webAddresses(inPasted: text)?.count == 1
            if text.isEmpty || isJustAnAddress, let saved = savePicture(from: pasteboard) {
                return [.file(saved)]
            }
        }
        for item in pasteboard.pasteboardItems ?? [] {
            if let string = item.string(forType: .fileURL), let url = URL(string: string) {
                result.append(.file((url as NSURL).filePathURL ?? url))
            } else if let string = item.string(forType: .URL), let url = URL(string: string) {
                if url.isFileURL {
                    result.append(.file((url as NSURL).filePathURL ?? url))
                } else if ReferenceFactory.messageURL(from: string) != nil {
                    result.append(.email(string, title: item.string(forType: urlName)))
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
        if result.isEmpty, plainText, let text, let links = ReferenceFactory.messageAddresses(inPasted: text) {
            result = links.map { .email($0.absoluteString, title: nil) }
        }
        if result.isEmpty, plainText, let text, let paths = ReferenceFactory.existingPaths(inPasted: text) {
            result = paths.map { .file($0) }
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
