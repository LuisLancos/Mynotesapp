import AppKit
import MyNotesCore
import SwiftUI
import WebKit

/// The rendered Markdown preview. Scripts in the document never run.
struct MarkdownWebView: NSViewRepresentable {
    var title: String
    var html: String
    var baseURL: URL
    var openLink: (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        context.coordinator.load(html, in: webView)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
        guard context.coordinator.shownBody != html else { return }
        context.coordinator.update(html, in: webView)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var parent: MarkdownWebView
        var shownBody: String?
        private var loaded = false
        private var pending: DispatchWorkItem?

        init(_ parent: MarkdownWebView) {
            self.parent = parent
        }

        func load(_ body: String, in webView: WKWebView) {
            shownBody = body
            loaded = false
            webView.loadHTMLString(MarkdownRenderer.page(title: parent.title, body: body), baseURL: parent.baseURL)
        }

        /// Replaces the page content in place, so the preview keeps its scroll position while you type.
        func update(_ body: String, in webView: WKWebView) {
            shownBody = body
            pending?.cancel()
            let work = DispatchWorkItem { [weak self, weak webView] in
                guard let self, let webView else { return }
                guard self.loaded,
                      let json = try? JSONSerialization.data(withJSONObject: [body]),
                      let array = String(data: json, encoding: .utf8)
                else {
                    self.load(body, in: webView)
                    return
                }
                webView.evaluateJavaScript("document.querySelector('article').innerHTML = \(array)[0]; true") { _, error in
                    if error != nil { self.load(body, in: webView) }
                }
            }
            pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loaded = true
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }
            // Links to a heading in the same document scroll the preview; everything else opens outside it.
            if url.fragment != nil, url.path == parent.baseURL.path || url.path == parent.baseURL.path + "/" || url.path.isEmpty {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
            parent.openLink(url)
        }
    }
}
