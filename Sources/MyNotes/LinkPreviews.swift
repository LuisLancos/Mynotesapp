import AppKit
import CryptoKit
import MyNotesCore
import WebKit

/// Small pictures of web pages, shown on a link's card. The page's own preview picture is used when it
/// names one; otherwise the page is loaded out of sight and photographed. Pictures are kept on disk, so
/// each page is fetched once.
@MainActor
final class LinkPreviews {
    static let shared = LinkPreviews()

    private var memory: [String: NSImage] = [:]
    private var inFlight: [String: Task<NSImage?, Never>] = [:]
    private var failed: Set<String> = []

    static var directory: URL {
        AppDelegate.dataDirectory.appendingPathComponent("Previews", isDirectory: true)
    }

    private static func file(for address: String) -> URL {
        let name = SHA256.hash(data: Data(address.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name + ".jpg")
    }

    /// A preview already on hand, without going to the network.
    func cached(for address: String) -> NSImage? {
        if let image = memory[address] { return image }
        guard let image = NSImage(contentsOf: Self.file(for: address)) else { return nil }
        memory[address] = image
        return image
    }

    /// The preview for a page, fetched if there is none yet. Nil if the page gave nothing to show.
    func image(for address: String) async -> NSImage? {
        if let image = cached(for: address) { return image }
        guard !failed.contains(address), let url = URL(string: address),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        if let running = inFlight[address] { return await running.value }
        let task = Task { () -> NSImage? in
            var picture = await Self.declaredPicture(of: url)
            if picture == nil { picture = await PageCamera.shared.photograph(url) }
            guard let picture, let small = Self.shrink(picture) else { return nil }
            try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            try? small.jpeg.write(to: Self.file(for: address), options: .atomic)
            return small.image
        }
        inFlight[address] = task
        let image = await task.value
        inFlight[address] = nil
        if let image { memory[address] = image } else { failed.insert(address) }
        return image
    }

    /// The picture a page offers for previews of itself (the one shown when its link is shared).
    private static func declaredPicture(of url: URL) async -> Data? {
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("Mozilla/5.0 (Macintosh) MyNotes", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse).map({ (200..<400).contains($0.statusCode) }) ?? true
        else { return nil }
        let html = String(decoding: data.prefix(600_000), as: UTF8.self)
        guard let address = pictureAddress(in: html),
              let pictureURL = URL(string: address, relativeTo: response.url ?? url)?.absoluteURL,
              let scheme = pictureURL.scheme?.lowercased(), scheme == "http" || scheme == "https"
        else { return nil }
        var pictureRequest = URLRequest(url: pictureURL, timeoutInterval: 10)
        pictureRequest.setValue("Mozilla/5.0 (Macintosh) MyNotes", forHTTPHeaderField: "User-Agent")
        guard let (picture, _) = try? await URLSession.shared.data(for: pictureRequest),
              picture.count <= 12_000_000, NSBitmapImageRep(data: picture) != nil
        else { return nil }
        return picture
    }

    static func pictureAddress(in html: String) -> String? {
        let ns = html as NSString
        guard let tag = try? NSRegularExpression(pattern: "<meta\\b[^>]*>", options: [.caseInsensitive]),
              let attribute = try? NSRegularExpression(pattern: "([a-zA-Z:-]+)\\s*=\\s*(\"[^\"]*\"|'[^']*')")
        else { return nil }
        var found: [String: String] = [:]
        for match in tag.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let text = ns.substring(with: match.range)
            let inner = text as NSString
            var attributes: [String: String] = [:]
            for part in attribute.matches(in: text, range: NSRange(location: 0, length: inner.length)) {
                let value = inner.substring(with: part.range(at: 2))
                attributes[inner.substring(with: part.range(at: 1)).lowercased()] = String(value.dropFirst().dropLast())
            }
            guard let name = (attributes["property"] ?? attributes["name"])?.lowercased(),
                  let content = attributes["content"], !content.isEmpty, found[name] == nil else { continue }
            found[name] = HTMLEntities.decode(content)
        }
        return found["og:image:secure_url"] ?? found["og:image"] ?? found["og:image:url"] ?? found["twitter:image"] ?? found["twitter:image:src"]
    }

    /// Cards show previews small, so a small copy is all that is kept.
    private static func shrink(_ data: Data) -> (image: NSImage, jpeg: Data)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 640,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              cg.width >= 40, cg.height >= 40,
              let jpeg = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.8])
        else { return nil }
        return (NSImage(cgImage: cg, size: .zero), jpeg)
    }
}

/// Loads a page out of sight and takes its picture, one page at a time. Nothing the page stores
/// (cookies and the like) is kept.
@MainActor
final class PageCamera: NSObject, WKNavigationDelegate {
    static let shared = PageCamera()

    private var queue: [(URL, CheckedContinuation<Data?, Never>)] = []
    private var web: WKWebView?
    private var current: CheckedContinuation<Data?, Never>?
    private var timeout: DispatchWorkItem?

    func photograph(_ url: URL) async -> Data? {
        await withCheckedContinuation { continuation in
            queue.append((url, continuation))
            next()
        }
    }

    private func next() {
        guard current == nil, !queue.isEmpty else { return }
        let (url, continuation) = queue.removeFirst()
        current = continuation
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1200, height: 760), configuration: configuration)
        web.navigationDelegate = self
        self.web = web
        web.load(URLRequest(url: url, timeoutInterval: 12))
        let giveUp = DispatchWorkItem { [weak self] in self?.finish(nil) }
        timeout = giveUp
        DispatchQueue.main.asyncAfter(deadline: .now() + 18, execute: giveUp)
    }

    private func finish(_ data: Data?) {
        guard let continuation = current else { return }
        current = nil
        timeout?.cancel()
        timeout = nil
        web?.navigationDelegate = nil
        web?.stopLoading()
        web = nil
        continuation.resume(returning: data)
        next()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // A moment for pictures and fonts to settle before the photograph.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.web === webView else { return }
            let configuration = WKSnapshotConfiguration()
            configuration.snapshotWidth = 600
            webView.takeSnapshot(with: configuration) { [weak self] image, _ in
                Task { @MainActor in
                    guard let self, self.web === webView else { return }
                    self.finish(image?.tiffRepresentation)
                }
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if web === webView { finish(nil) }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if web === webView { finish(nil) }
    }

    /// Only the page itself is loaded: nothing is downloaded and no other app is opened.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let scheme = navigationAction.request.url?.scheme?.lowercased() ?? ""
        decisionHandler(["http", "https", "about", "data", "blob"].contains(scheme) && !navigationAction.shouldPerformDownload ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(navigationResponse.canShowMIMEType ? .allow : .cancel)
    }
}
