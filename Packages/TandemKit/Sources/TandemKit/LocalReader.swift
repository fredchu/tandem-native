import Foundation
import UniformTypeIdentifiers
import WebKit

@MainActor
final class LocalReader: NSObject, WKURLSchemeHandler, WKNavigationDelegate, WKScriptMessageHandler
{
  let resources: [String: URL]
  weak var session: ReaderSession?
  init(content: Content, root: URL) {
    var urls = [String: URL]()
    for path in content.files.keys {
      if let file = content.url(path, root: root) { urls[path] = file }
    }
    for name in ["index.html", "reader.css", "reader.js"] {
      urls["/" + name] = Bundle.module.url(
        forResource: name, withExtension: nil, subdirectory: "Reader")
    }
    resources = urls
  }
  func makeView() -> WKWebView {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.setURLSchemeHandler(self, forURLScheme: "tandem")
    config.userContentController.add(self, name: "reader")
    let view = WKWebView(frame: .zero, configuration: config)
    view.navigationDelegate = self
    return view
  }
  func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
    guard let url = task.request.url, url.host == "local",
      let file = resources[url.path(percentEncoded: true) + (url.query.map { "?" + $0 } ?? "")],
      let data = try? Data(contentsOf: file, options: .mappedIfSafe)
    else {
      task.didFailWithError(URLError(.fileDoesNotExist))
      return
    }
    let mime: String
    switch url.path {
    case "/index.html": mime = "text/html"
    case "/reader.js": mime = "application/javascript"
    case "/reader.css": mime = "text/css"
    case let p where p.hasPrefix("/api/css/"): mime = "text/css"
    case let p where p.hasPrefix("/api/vtt/"): mime = "text/vtt"
    case let p
    where p.hasPrefix("/api/file/") || p.hasPrefix("/api/img/") || p.hasPrefix("/api/cover/"):
      let type = UTType(filenameExtension: url.pathExtension)
      mime =
        type?.conforms(to: .image) == true || type?.conforms(to: .font) == true
        ? type?.preferredMIMEType ?? "application/octet-stream" : "application/octet-stream"
    default: mime = "application/json"
    }
    task.didReceive(
      URLResponse(
        url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: "utf-8"))
    task.didReceive(data)
    task.didFinish()
  }
  func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async
    -> WKNavigationActionPolicy
  {
    action.request.url?.absoluteString == "tandem://local/index.html"
      && action.targetFrame?.isMainFrame == true ? .allow : .cancel
  }
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded?() }
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }
  func userContentController(
    _ controller: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    if message.frameInfo.isMainFrame, let body = message.body as? [String: Any] { received?(body) }
  }
  var loaded: (() -> Void)?
  var received: (([String: Any]) -> Void)?
}
