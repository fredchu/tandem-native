import CryptoKit
import Foundation
import ImageIO
import Synchronization
import UniformTypeIdentifiers

// 內文裡放在別的網站的圖。抓圖清單和內文顯示用同一個函式認網址，兩邊才對得起來。
enum Outside {
  private static let tags = try! NSRegularExpression(
    // 每個標籤都整個吃掉，寫在註解或別人屬性裡的 <img> 才不會被當成圖。
    pattern: #"<!--(?s:.*?)-->|<([a-z][^\s>/]*+)((?:[^>"']++|"[^"]*+"|'[^']*+')*+)>"#, options: .caseInsensitive)
  private static let attributes = try! NSRegularExpression(
    pattern: #"([^\s"'>/=]++)(?:\s*+=\s*+(?:"([^"]*+)"|'([^']*+)'|([^\s"'>]++)))?"#)

  static func isOutside(_ path: String) -> Bool { !path.hasPrefix("/") }
  static func site(_ path: String) -> String { URL(string: path)?.host()?.lowercased() ?? "" }
  // 內文用的本機網址。
  static func local(_ path: String) -> String {
    "/outside/" + SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  static func images(in html: String) -> Set<String> { edit(html).found }
  // 把內文裡的外站圖換成本機網址，附上量得到的圖多寬多高。兩樣都沒有就原樣送回。
  @concurrent static func localized(_ data: Data, size: @Sendable (String) -> [Int]? = { _ in nil }) async -> Data {
    guard var doc = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      let html = doc["html"] as? String
    else { return data }
    let text = edit(html).text
    // 一張要讀一次檔，圖多時同時讀
    let pictures = Array(Set(sources(in: text)))
    let found = Mutex([String: [Int]]())
    DispatchQueue.concurrentPerform(iterations: pictures.count) { i in
      if let one = size(pictures[i]) { found.withLock { $0[pictures[i]] = one } }
    }
    let sizes = found.withLock { $0 }
    guard text != html || !sizes.isEmpty else { return data }
    doc["html"] = text
    if !sizes.isEmpty { doc["sizes"] = sizes }
    return (try? JSONSerialization.data(withJSONObject: doc)) ?? data
  }

  // 內文裡每張圖的 src，已解開 &amp; 這類寫法，跟網頁讀到的一樣。
  private static func sources(in html: String) -> [String] {
    let source = html as NSString
    return tags.matches(in: html, range: NSRange(location: 0, length: source.length)).compactMap { tag in
      guard tag.range(at: 1).location != NSNotFound, source.substring(with: tag.range(at: 1)).lowercased() == "img" else { return nil }
      let body = source.substring(with: tag.range(at: 2))
      for a in attributes.matches(in: body, range: NSRange(location: 0, length: (body as NSString).length)) {
        guard (body as NSString).substring(with: a.range(at: 1)).lowercased() == "src" else { continue }
        return (2...4).map(a.range(at:)).first { $0.location != NSNotFound }.map { unescape((body as NSString).substring(with: $0)) }
      }
      return nil
    }
  }
  // 只讀檔頭，不解開整張圖。讀不出來的（例如 svg）回 nil，網頁照舊等它載完。
  static func size(of file: URL) -> [Int]? {
    guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
      let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = info[kCGImagePropertyPixelWidth] as? Int, let height = info[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0
    else { return nil }
    // 相機橫著存的照片，顯示時會轉正
    return (info[kCGImagePropertyOrientation] as? Int ?? 1) >= 5 ? [height, width] : [width, height]
  }

  private static func edit(_ html: String) -> (text: String, found: Set<String>) {
    let source = html as NSString
    var found = Set<String>()
    var text = ""
    var end = 0
    for tag in tags.matches(in: html, range: NSRange(location: 0, length: source.length)) {
      guard tag.range(at: 1).location != NSNotFound else { continue }
      let name = source.substring(with: tag.range(at: 1)).lowercased()
      guard name == "img" || name == "source" else { continue }
      let body = source.substring(with: tag.range(at: 2)) as NSString
      var values = [String: String]()
      var kept = ""
      for a in attributes.matches(in: body as String, range: NSRange(location: 0, length: body.length)) {
        let key = body.substring(with: a.range(at: 1)).lowercased()
        let value = (2...4).map(a.range(at:)).first { $0.location != NSNotFound }.map(body.substring)
        if values[key] == nil { values[key] = value ?? "" }
        if !["src", "srcset", "sizes"].contains(key) { kept += " " + body.substring(with: a.range) }
      }
      let choices = candidates(values["srcset"] ?? "")
      var new: String?
      if name == "source" {
        // 別的尺寸在外站：拿掉，讓它用 img 那張。影片的 source 沒有 srcset，不會動到。
        if choices.contains(where: { address($0.url) != nil }) { new = "" }
      } else {
        let src = values["src"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let url = address(src) ?? (src.isEmpty || src.hasPrefix("data:") ? best(choices) : nil) {
          found.insert(url)
          new = "<img\(kept) src=\"\(local(url))\">"
        } else if !src.isEmpty, choices.contains(where: { address($0.url) != nil }) {
          new = "<img\(kept) src=\"\(src.replacingOccurrences(of: "\"", with: "&quot;"))\">"
        }
      }
      guard let new else { continue }
      text += source.substring(with: NSRange(location: end, length: tag.range.location - end)) + new
      end = NSMaxRange(tag.range)
    }
    guard end > 0 else { return (html, found) }
    return (text + source.substring(from: end), found)
  }
  private static func unescape(_ raw: String) -> String {
    var text = raw
    // &amp; 最後才解，免得把 &amp;quot; 解兩次。
    for (code, mark) in [("&quot;", "\""), ("&#34;", "\""), ("&#39;", "'"), ("&#x27;", "'"), ("&#38;", "&"), ("&#x26;", "&"), ("&amp;", "&")] {
      text = text.replacingOccurrences(of: code, with: mark, options: .caseInsensitive)
    }
    return text
  }
  // 寫在內文裡的網址 → 完整網址。不是外站的回 nil。
  static func address(_ raw: String) -> String? {
    var text = unescape(raw.trimmingCharacters(in: .whitespacesAndNewlines))
    if text.hasPrefix("//") { text = "https:" + text }
    guard text.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) != nil,
      var parts = URLComponents(string: text), parts.host?.isEmpty == false
    else { return nil }
    parts.fragment = nil
    parts.scheme = parts.scheme?.lowercased()
    return parts.string
  }
  // srcset：網址裡可能有逗號，所以照空白切，不照逗號切。
  private static func candidates(_ srcset: String) -> [(url: String, size: Double)] {
    var out = [(url: String, size: Double)]()
    var fresh = true
    for word in srcset.split(whereSeparator: \.isWhitespace) {
      let ends = word.hasSuffix(",")
      if fresh {
        out.append((String(ends ? word.dropLast() : word), 1))
      } else if let size = Double(word.prefix { $0.isNumber || $0 == "." }) {
        out[out.count - 1].size = size
      }
      fresh = ends
    }
    return out
  }
  // 手機用不到太大張的：不超過 1600 的裡面最大的；都超過就最小的。
  private static func best(_ choices: [(url: String, size: Double)]) -> String? {
    let sorted = choices.sorted { $0.size < $1.size }
    return (sorted.last { $0.size <= 1600 } ?? sorted.first).flatMap { address($0.url) }
  }

  // 真的是圖才回副檔名。看內容，不相信網站說的。
  static func kind(_ data: Data) -> String? {
    if let source = CGImageSourceCreateWithData(data as CFData, nil), let name = CGImageSourceGetType(source),
      let type = UTType(name as String), type.conforms(to: .image)
    {
      return type.preferredFilenameExtension
    }
    let head = String(decoding: data.prefix(4096), as: UTF8.self)
    let svg = #/^\u{FEFF}?\s*(?:<\?xml[^>]*>\s*|<!--(?s:.*?)-->\s*)*(?:<svg[\s>]|<!DOCTYPE\s+svg)/#.ignoresCase()
    return head.prefixMatch(of: svg) == nil ? nil : "svg"
  }
}

// 對外站的連線。跟我們伺服器的連線完全分開：不存也不送 cookie、憑證、快取，請求只有網址。
struct OutsideFetch: Sendable {
  static let limit = 20_000_000
  static let session: URLSession = session()
  static func session(_ change: (URLSessionConfiguration) -> Void = { _ in }) -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.httpShouldSetCookies = false
    config.httpCookieAcceptPolicy = .never
    config.urlCredentialStorage = nil
    config.urlCache = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.timeoutIntervalForRequest = 8  // 這麼久沒有新資料就算了
    config.timeoutIntervalForResource = 20
    change(config)
    return URLSession(configuration: config)
  }
  static func request(_ url: URL) -> URLRequest {
    var request = URLRequest(url: url, timeoutInterval: 8)
    request.httpShouldHandleCookies = false
    request.setValue("image/*", forHTTPHeaderField: "Accept")
    return request
  }
  var session = OutsideFetch.session
  var lookup: @Sendable (String) async -> [[UInt8]] = OutsideFetch.addresses

  func get(_ path: String) async throws -> Data {
    guard var url = URL(string: path) else { throw Trouble.content }
    let start = ContinuousClock.now
    for _ in 0..<5 {
      url = try await allowed(url)
      let data: Data, response: HTTPURLResponse
      do { (data, response) = try await Receiver().run(session, Self.request(url)) } catch let e as URLError {
        switch e.code {
        // 沒有安全連線可用，再試也一樣。
        case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
          .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
          .clientCertificateRequired, .appTransportSecurityRequiresSecureConnection, .unsupportedURL, .badServerResponse:
          throw Trouble.content
        default: throw e
        }
      }
      switch response.statusCode {
      case 200:
        let type = response.mimeType?.lowercased() ?? "application/octet-stream"
        guard type.hasPrefix("image/") || type.hasSuffix("/octet-stream"), Outside.kind(data) != nil else {
          throw Trouble.content
        }
        return data
      case 301, 302, 303, 307, 308:
        guard let to = response.value(forHTTPHeaderField: "Location"),
          let next = URL(string: to, relativeTo: url)?.absoluteURL
        else { throw Trouble.content }
        guard ContinuousClock.now - start < .seconds(20) else { throw Trouble.timeout }
        url = next  // 下一圈重新檢查，請求也從頭做一份
      case 408, 429, 500...: throw Trouble.server
      default: throw Trouble.content
      }
    }
    throw Trouble.content
  }

  // 只准 https 和外面的網站；http 的換成 https。
  func allowed(_ url: URL) async throws -> URL {
    guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
      let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
      parts.user == nil, parts.password == nil
    else { throw Trouble.content }
    if scheme == "http" {
      parts.scheme = "https"
      if parts.port == 80 { parts.port = nil }
    }
    guard let safe = parts.url, var host = safe.host(percentEncoded: false)?.lowercased() else { throw Trouble.content }
    while host.hasSuffix(".") { host.removeLast() }
    if let number = Self.number(host) {
      guard Self.isPublic(number) else { throw Trouble.content }
      return safe
    }
    let inner = ["localhost", "local", "internal", "lan", "home", "corp", "arpa", "ts.net"]
    guard host.contains("."), !inner.contains(where: { host.hasSuffix("." + $0) }) else { throw Trouble.content }
    let found = await lookup(host)
    guard !found.isEmpty else { throw Trouble.offline }
    // 名字看起來在外面，卻指到內網。也可能是公共 Wi-Fi 的登入頁，所以之後可以再試。
    guard found.allSatisfy(Self.isPublic) else { throw Trouble.server }
    return safe
  }
  // 直接寫數字的位址，含 127.1、0x7f000001 這些寫法。
  static func number(_ host: String) -> [UInt8]? {
    var four = in_addr()
    if inet_aton(host, &four) != 0 { return withUnsafeBytes(of: four) { Array($0) } }
    guard host.contains(":") else { return nil }
    var six = in6_addr()
    let bare = String(host.prefix { $0 != "%" })
    return inet_pton(AF_INET6, bare, &six) == 1 ? withUnsafeBytes(of: six) { Array($0) } : [0, 0, 0, 0]
  }
  static func isPublic(_ a: [UInt8]) -> Bool {
    if a.count == 4 {
      switch (a[0], a[1]) {
      case (0, _), (10, _), (127, _), (169, 254), (172, 16...31), (192, 168), (100, 64...127), (198, 18...19), (224..., _):
        return false
      case (192, 0): return a[2] != 0 && a[2] != 2
      case (198, 51): return a[2] != 100
      case (203, 0): return a[2] != 113
      default: return true
      }
    }
    guard a.count == 16 else { return false }
    // 電信網路把 IPv4 包在 IPv6 裡，看裡面那個。
    if a.prefix(12) == [0, 0x64, 0xff, 0x9b, 0, 0, 0, 0, 0, 0, 0, 0] { return isPublic(Array(a.suffix(4))) }
    // 外面的網站只會在 2000::/3；2002 是包著 IPv4 的舊格式，2001:0 和 2001:db8 不是真的網站。
    return a[0] & 0xe0 == 0x20 && a.prefix(2) != [0x20, 0x02]
      && a.prefix(4) != [0x20, 0x01, 0, 0] && a.prefix(4) != [0x20, 0x01, 0x0d, 0xb8]
  }
  // 查網址對到哪些位址。系統查名字可能卡很久，最多等五秒。
  static func addresses(_ host: String) async -> [[UInt8]] {
    await withCheckedContinuation { (done: CheckedContinuation<[[UInt8]], Never>) in
      let waiting = Mutex<CheckedContinuation<[[UInt8]], Never>?>(done)
      let box = Finish { found in waiting.withLock { w in defer { w = nil }; return w }?.resume(returning: found) }
      DispatchQueue.global(qos: .utility).async {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        var found = [[UInt8]]()
        if getaddrinfo(host, nil, &hints, &list) == 0 {
          var next = list
          while let one = next?.pointee {
            if one.ai_family == AF_INET {
              one.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { p in
                found.append(withUnsafeBytes(of: p.pointee.sin_addr) { Array($0) })
              }
            } else if one.ai_family == AF_INET6 {
              one.ai_addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { p in
                found.append(withUnsafeBytes(of: p.pointee.sin6_addr) { Array($0) })
              }
            }
            next = one.ai_next
          }
          freeaddrinfo(list)
        }
        box.call(found)
      }
      DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) { box.call([]) }
    }
  }
  private struct Finish: Sendable { let call: @Sendable ([[UInt8]]) -> Void }

  // 收一張圖。太大就中途停掉；不跟著轉址走；不回答任何要帳號的詢問。
  private final class Receiver: NSObject, URLSessionDataDelegate {
    private struct State {
      var data = Data()
      var problem: Trouble?
      var done: CheckedContinuation<(Data, HTTPURLResponse), Error>?
    }
    private let state = Mutex(State())
    func run(_ session: URLSession, _ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
      let task = session.dataTask(with: request)
      task.delegate = self
      return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { done in
          state.withLock { $0.done = done }
          task.resume()
        }
      } onCancel: { task.cancel() }
    }
    private func stop(_ task: URLSessionTask, _ trouble: Trouble) {
      state.withLock { $0.problem = $0.problem ?? trouble }
      task.cancel()
    }
    func urlSession(
      _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) { completionHandler(nil) }
    func urlSession(
      _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
      completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
      let server = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
      completionHandler(server ? .performDefaultHandling : .rejectProtectionSpace, nil)
    }
    func urlSession(
      _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
      completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
      if response.expectedContentLength > OutsideFetch.limit { stop(dataTask, .content) }
      completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
      let size = state.withLock { s in
        s.data.append(data)
        return s.data.count
      }
      if size > OutsideFetch.limit { stop(dataTask, .content) }
    }
    // 查名字之後位址可能被換掉：看實際連到哪，連到內網的東西不收。
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
      for one in metrics.transactionMetrics where !one.isProxyConnection {
        if let address = one.remoteAddress.flatMap(OutsideFetch.number), !OutsideFetch.isPublic(address) {
          stop(task, .server)
        }
      }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
      let (done, data, problem) = state.withLock { s in
        defer { s.done = nil }
        return (s.done, s.data, s.problem)
      }
      if let problem {
        done?.resume(throwing: problem)
      } else if let error {
        done?.resume(throwing: error)
      } else if let response = task.response as? HTTPURLResponse {
        done?.resume(returning: (data, response))
      } else {
        done?.resume(throwing: Trouble.content)
      }
    }
  }
}

// 連不上的網站先放著十分鐘，不要每一篇都去等它。
actor Resting {
  private var failures = [String: Int]()
  private var until = [String: Date]()
  func run(_ path: String, _ fetch: Fetch) async throws -> Data {
    let site = Outside.site(path)
    if let date = until[site], date > .now { throw Trouble.timeout }
    do {
      let data = try await fetch(path)
      failures[site] = nil
      return data
    } catch {
      switch Trouble(error) {
      case .content: failures[site] = nil
      // 是手機沒網路，不是那個網站的問題。
      case .offline where (error as? URLError)?.code == .notConnectedToInternet: break
      case .timeout, .server, .offline:
        failures[site, default: 0] += 1
        if failures[site]! >= 2 {
          failures[site] = nil
          until[site] = .now + 600
        }
      default: break
      }
      // 原本寫 http 的網站，改用 https 連不上：只試這一次。
      if path.hasPrefix("http:"), let code = (error as? URLError)?.code, [.timedOut, .cannotConnectToHost].contains(code) {
        throw Trouble.content
      }
      throw error
    }
  }
}
