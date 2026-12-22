import Foundation
import UniformTypeIdentifiers
import WebKit

@MainActor
final class LocalReader: NSObject, WKURLSchemeHandler, WKNavigationDelegate, WKScriptMessageHandler
{
  nonisolated static let page = URL(string: "tandem://local/index.html")!
  private let root: URL
  private var content: Content?  // 預先備好的頁面還不知道要給哪一篇
  private(set) var isLoaded = false
  private var resources = [String: URL]()
  private var waiting = Set<ObjectIdentifier>()  // 等著抓那一章的請求
  var fetchChapter: ((Int) async -> Trouble?)?
  init(root: URL) {
    self.root = root
    super.init()
    for name in ["index.html", "reader.css", "reader.js"] {
      resources["/" + name] = Bundle.module.url(
        forResource: name, withExtension: nil, subdirectory: "Reader")
    }
    for folder in ["fonts", "fonts/noto-serif-tc", "fonts/lxgw-wenkai-tc"] {
      for type in ["css", "woff2"] {
        for file in Bundle.module.urls(forResourcesWithExtension: type, subdirectory: "Reader/" + folder) ?? [] {
          resources["/\(folder)/\(file.lastPathComponent)"] = file
        }
      }
    }
  }
  func use(_ new: Content) {
    content = new
    add(new)
  }
  // 同一版檔案補了新圖時更新對照。回傳是否真的多了東西。
  @discardableResult func add(_ new: Content) -> Bool {
    guard new.folder == content?.folder else { return false }
    let before = resources.count
    content = new
    for path in new.files.keys {
      if let file = new.url(path, root: root) {
        resources[Outside.isOutside(path) ? Outside.local(path) : Self.key(path)] = file
      }
    }
    return resources.count > before
  }
  // 內文寫的網址和 WebKit 要的網址，編碼方式可能不同，一律解開再比。
  nonisolated private static func key(_ path: String) -> String { path.removingPercentEncoding ?? path }
  func file(for url: URL) -> URL? {
    Self.file(for: url, in: resources)
  }
  nonisolated private static func file(for url: URL, in resources: [String: URL]) -> URL? {
    guard url.scheme == "tandem", url.host == "local" else { return nil }
    return resources[key(url.path(percentEncoded: true) + (url.query.map { "?" + $0 } ?? ""))]
  }
  func load(_ view: WKWebView) {
    isLoaded = false
    view.load(URLRequest(url: Self.page))
  }
  func makeView() -> WKWebView {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.setURLSchemeHandler(self, forURLScheme: "tandem")
    config.userContentController.add(self, name: "reader")
    let view = MarkWebView(frame: .zero, configuration: config)
    view.navigationDelegate = self
    #if os(visionOS)
      // 視窗很寬，上下捲動時一行字最寬 760 點；網頁裡提到這台時也叫眼鏡
      config.userContentController.addUserScript(WKUserScript(
        source: "window.device='\(Device.name)';document.documentElement.style.setProperty('--widest','760px')",
        injectionTime: .atDocumentStart, forMainFrameOnly: true))
    #endif
    #if os(iOS) || os(visionOS)
      // 捲動的是頁面裡的內文卡，外層不捲，邊界由 ReaderStyle 的留白決定。
      view.isOpaque = false
      view.backgroundColor = .clear
      view.scrollView.isScrollEnabled = false
      view.scrollView.contentInsetAdjustmentBehavior = .never
    #endif
    return view
  }
  func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
    guard let url = task.request.url else { return }
    if let file = file(for: url) {
      reply(task, url, file)
    } else if let n = missingChapter(url), let fetchChapter {
      let key = ObjectIdentifier(task)
      waiting.insert(key)
      Task {
        let trouble = await fetchChapter(n)
        // 網頁已經不要了就不能再回話。
        guard waiting.remove(key) != nil else { return }
        if let file = file(for: url) {
          reply(task, url, file)
        } else {
          task.didReceive(
            HTTPURLResponse(
              url: url, statusCode: trouble == .content ? 410 : 503, httpVersion: "HTTP/1.1",
              headerFields: nil)!)
          task.didFinish()
        }
      }
    } else {
      task.didFailWithError(URLError(.fileDoesNotExist))
    }
  }
  private func missingChapter(_ url: URL) -> Int? {
    let parts = url.pathComponents
    guard url.scheme == "tandem", url.host == "local", parts.count == 5,
      parts[1] == "api", parts[2] == "doc", let n = Int(parts[4]), content?.rest?.contains(n) == true || content?.lost?.contains(n) == true
    else { return nil }
    return n
  }
  // 內文先在背景把外站圖的網址換成本機的，附上每張圖的寬高，再交出去。
  private func reply(_ task: any WKURLSchemeTask, _ url: URL, _ file: URL) {
    guard url.path.hasPrefix("/api/md/") || url.path.hasPrefix("/api/doc/") else {
      return answer(task, url, file, try? Data(contentsOf: file, options: .mappedIfSafe))
    }
    let key = ObjectIdentifier(task)
    waiting.insert(key)
    Task {
      let data = await Self.text(file, resources)
      guard waiting.remove(key) != nil else { return }
      answer(task, url, file, data)
    }
  }
  @concurrent private static func text(_ file: URL, _ resources: [String: URL]) async -> Data? {
    guard let data = try? Data(contentsOf: file) else { return nil }
    return await Outside.localized(data) { src in
      URL(string: src, relativeTo: page).flatMap { Self.file(for: $0.absoluteURL, in: resources) }.flatMap(Outside.size(of:))
    }
  }
  private func answer(_ task: any WKURLSchemeTask, _ url: URL, _ file: URL, _ data: Data?) {
    guard let data else {
      task.didFailWithError(URLError(.fileDoesNotExist))
      return
    }
    var extra = [String: String]()
    let mime: String
    switch url.path {
    case "/index.html": mime = "text/html"
    case "/reader.js": mime = "application/javascript"
    case "/reader.css", "/fonts/fonts.css": mime = "text/css"
    case let p where p.hasPrefix("/fonts/"): mime = "font/woff2"
    case let p where p.hasPrefix("/api/css/"): mime = "text/css"
    case let p where p.hasPrefix("/api/vtt/"): mime = "text/vtt"
    case let p
    where p.hasPrefix("/api/file/") || p.hasPrefix("/api/img/") || p.hasPrefix("/api/cover/"):
      let type = UTType(filenameExtension: url.pathExtension)
      mime =
        type?.conforms(to: .image) == true || type?.conforms(to: .font) == true
        ? type?.preferredMIMEType ?? "application/octet-stream" : "application/octet-stream"
    case let p where p.hasPrefix("/outside/"):
      mime = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
      // 圖裡的程式本來就不會跑；就算被當成網頁打開，也什麼都不准做。
      extra = ["X-Content-Type-Options": "nosniff", "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; sandbox"]
    default: mime = "application/json"
    }
    // 一定要帶狀態碼，不然頁面裡的 fetch 會當成失敗。
    task.didReceive(
      HTTPURLResponse(
        url: url, statusCode: 200, httpVersion: "HTTP/1.1",
        headerFields: [
          "Content-Type": mime + "; charset=utf-8", "Content-Length": String(data.count),
        ].merging(extra) { $1 })!)
    task.didReceive(data)
    task.didFinish()
  }
  func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
    waiting.remove(ObjectIdentifier(task))
  }
  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async
    -> WKNavigationActionPolicy
  {
    action.request.url == Self.page
      && action.targetFrame?.isMainFrame == true ? .allow : .cancel
  }
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    isLoaded = true
    loaded?()
  }
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { terminated?() }
  func userContentController(
    _ controller: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    if message.frameInfo.isMainFrame, let body = message.body as? [String: Any] { received?(body) }
  }
  var loaded: (() -> Void)?
  var terminated: (() -> Void)?
  var received: (([String: Any]) -> Void)?
}
