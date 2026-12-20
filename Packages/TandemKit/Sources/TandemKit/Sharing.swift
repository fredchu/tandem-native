import Foundation
import Observation

/// 一篇公開出去的文章。拿到網址的人不用登入就能看。
public struct ArticleShare: Identifiable, Codable, Equatable, Sendable {
  public let code: String
  public var item: String?  // 伺服器上最新的編號；nil＝文章已不在書庫
  public var title: String?, author: String?
  public var marks: Bool, notes: Bool, s2t: Bool
  public var url: String
  public var id: String { code }

  /// 傳出去的字，跟網頁版一樣：「標題｜作者」換行加網址；沒作者或標題已含作者就不加。
  public var message: String {
    guard let title, !title.isEmpty else { return url }
    guard let author, !author.isEmpty, !title.contains(author) else { return title + "\n" + url }
    return title + "｜" + author + "\n" + url
  }
}
extension ArticleShare {
  // 帶了什麼看不懂就整筆不要，不可以猜。網址與代號缺一不可。
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    code = try c.decode(String.self, forKey: .code)
    url = try c.decode(String.self, forKey: .url)
    marks = try c.decode(Bool.self, forKey: .marks)
    notes = try c.decode(Bool.self, forKey: .notes)
    s2t = try c.decode(Bool.self, forKey: .s2t)
    item = c.maybe(String.self, .item)
    title = c.maybe(String.self, .title)
    author = c.maybe(String.self, .author)
    guard code.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil, !url.isEmpty else {
      throw ReaderError.unreadable
    }
  }
}

public enum ShareTrouble: Error, Equatable, Sendable {
  case offline, refused, server  // 確定沒做成
  case readOnly  // 這台不准寫
  case missing  // 文章不在伺服器上
  case disabled  // 伺服器沒開放分享
  case changed  // 別台先動過，畫面已換成伺服器現在的樣子
  case unsure  // 送出去了，但不知道成功沒
  init(_ error: Error) {
    if let known = error as? ShareTrouble { self = known; return }
    if let e = error as? HTTPFailure, e.code == 405 { self = .readOnly; return }
    switch Trouble(error) {
    case .identity: self = .refused
    case .offline, .timeout, .cancelled: self = .offline
    case .content, .server, .storage: self = .server
    }
  }
}

@MainActor @Observable public final class Sharing {
  struct Saved: Codable {
    var enabled = false
    var shares = [ArticleShare]()
  }
  public internal(set) var enabled = false  // 最後一次問到的答案，沒網路時沿用
  public internal(set) var shares = [ArticleShare]()
  public internal(set) var busy = false  // 一次只送一個動作，連按不會送兩次
  @ObservationIgnored var edition = 0  // 每次改動加一；之前問的答案就不算數
  @ObservationIgnored var asked = [String: String]()  // 伺服器先換了新編號時，這台的舊編號對到哪個分享
  @ObservationIgnored var send: ((String, Data, String) async throws -> Data)?
}

extension LibraryStore {
  public var canChangeShares: Bool { env?.allowsWrites == true }

  /// 有文字的才能分享；純聲音沒有字可給。
  public func canShare(_ item: LibraryItem) -> Bool { sharing.enabled && item.kind != .audio }

  public func share(for id: String) -> ArticleShare? {
    let now = currentID(for: id)
    return sharing.shares.first { $0.code == sharing.asked[now] || $0.item.map(currentID) == now }
  }

  /// 這台有幾筆畫線或備註還沒送到伺服器，對方看到的是舊的。
  public func unsentMarks(_ id: String) -> Int {
    let now = currentID(for: id)
    let waiting = annotations.queue.pending + annotations.queue.failed
    return Set(waiting.filter { currentID(for: $0.mark.item) == now }.map(\.mark.id)).count
  }

  func loadShares(_ db: Disk) {
    guard let saved: Sharing.Saved = try? db.read("sharing") else { return }
    sharing.enabled = saved.enabled
    sharing.shares = saved.shares
  }
  private func saveShares() {
    let saved = Sharing.Saved(enabled: sharing.enabled, shares: sharing.shares)
    // 只是方便沒網路時看，存不進去也不影響什麼。
    try? disk?.queue.write { try Disk.set($0, "sharing", saved) }
  }
  private func remember(_ id: String, _ found: ArticleShare?) {
    let now = currentID(for: id), old = share(for: id)
    sharing.asked[now] = found?.code
    if let found, let i = sharing.shares.firstIndex(where: { $0.code == found.code }) {
      sharing.shares[i] = found
    } else {
      sharing.shares.removeAll { $0.code == old?.code }
      if let found { sharing.shares.insert(found, at: 0) }
    }
    saveShares()
  }
  private func turnOff() {
    sharing.enabled = false
    sharing.shares = []
    sharing.asked = [:]
    saveShares()
  }

  /// 問伺服器有沒有開放分享、現在分享了哪些。回傳沒問到的原因。
  @discardableResult public func refreshShares() async -> ShareTrouble? {
    struct Me: Decodable {
      enum Keys: CodingKey { case publicBase }
      let open: Bool
      init(from decoder: Decoder) throws {
        open = try decoder.container(keyedBy: Keys.self).maybe(String.self, .publicBase)?.isEmpty == false
      }
    }
    let before = sharing.edition
    do {
      guard try JSONDecoder().decode(Me.self, from: await fetch("/api/me")).open else {
        if before == sharing.edition { turnOff() }
        return nil
      }
      let list = try await shareList()
      guard before == sharing.edition else { return nil }
      sharing.enabled = true
      sharing.shares = list
      saveShares()
      return nil
    } catch { return ShareTrouble(error) }
  }
  private func shareList() async throws -> [ArticleShare] {
    try JSONDecoder().decode(Rows<ArticleShare>.self, from: await fetch("/api/shares")).good
  }

  // 沒分享時伺服器回空物件。看不懂不可以當成沒分享。
  private func ask(_ id: String) async throws -> ArticleShare? {
    struct Answer: Decodable {
      enum Keys: CodingKey { case code }
      let share: ArticleShare?
      init(from decoder: Decoder) throws {
        let empty = try !decoder.container(keyedBy: Keys.self).contains(.code)
        share = empty ? nil : try ArticleShare(from: decoder)
      }
    }
    do {
      return try JSONDecoder().decode(Answer.self, from: await fetch("/api/share/" + currentID(for: id))).share
    } catch let e as HTTPFailure where e.code == 404 { throw ShareTrouble.disabled }
  }
  private func send(_ path: String, _ body: Data, _ method: String) async throws -> Data {
    guard let env, env.allowsWrites else { throw ShareTrouble.readOnly }
    if let send = sharing.send { return try await send(path, body, method) }
    return try await Transport.send(env, path, body, method: method)
  }
  private func put(_ id: String, marks: Bool, notes: Bool) async throws -> ArticleShare {
    let body = ["marks": marks, "notes": marks && notes, "s2t": s2t(for: id)]
    do {
      let data = try await send("/api/share/" + currentID(for: id), JSONEncoder().encode(body), "PUT")
      return try JSONDecoder().decode(ArticleShare.self, from: data)
    } catch let e as HTTPFailure where [400, 404].contains(e.code) { throw ShareTrouble.missing }
  }

  /// 這一篇現在有沒有分享，以伺服器說的為準。
  @discardableResult public func checkShare(_ id: String) async throws(ShareTrouble) -> ArticleShare? {
    let before = sharing.edition
    do {
      let found = try await ask(id)
      if before == sharing.edition { remember(id, found) }
      return share(for: id)
    } catch { throw report(error) }
  }
  private func report(_ error: Error) -> ShareTrouble {
    let trouble = ShareTrouble(error)
    if trouble == .disabled { turnOff() }
    if trouble == .refused { judgeSingle(.identity) }
    return trouble
  }

  // 動手期間，先前問的答案都不算數。
  private func alone(_ work: () async throws -> Void) async throws(ShareTrouble) {
    guard canChangeShares else { throw .readOnly }
    guard !sharing.busy else { return }
    sharing.busy = true
    sharing.edition += 1
    defer {
      sharing.busy = false
      sharing.edition += 1
    }
    do { try await work() } catch { throw report(error) }
  }
  // 有些錯確定沒送到。其他的可能已經做了，要再問一次才知道。
  private static func undecided(_ error: Error) -> Bool {
    if error is ShareTrouble { return false }
    if let e = error as? HTTPFailure { return e.code >= 500 || e.code == 408 }
    if let e = error as? URLError {
      return ![.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed, .badURL]
        .contains(e.code)
    }
    return true
  }

  /// 公開這一篇。只有使用者當下按了才可以叫；沒網路就失敗，不排隊補送。
  public func createShare(_ id: String, marks: Bool, notes: Bool) async throws(ShareTrouble) {
    try await alone {
      if let there = try await ask(id) {
        remember(id, there)
        throw ShareTrouble.changed
      }
      await fetchSetting(currentID(for: id))  // 從清單直接分享時，這台可能還不知道這篇的簡轉繁設定
      do { remember(id, try await put(id, marks: marks, notes: notes)) } catch {
        guard Self.undecided(error) else { throw error }
        guard let now = try? await ask(id) as ArticleShare?? else { throw ShareTrouble.unsure }
        remember(id, now)
        if now == nil { throw error }
      }
    }
  }

  /// 改帶什麼，網址不變。別台已經關掉或重開過就不改，也不可以順手又公開一次。
  public func changeShare(_ id: String, _ share: ArticleShare, marks: Bool, notes: Bool) async throws(ShareTrouble) {
    try await alone {
      let there = try await ask(id)
      remember(id, there)
      guard there?.code == share.code else { throw ShareTrouble.changed }
      try await replace(id, share.code, marks: marks, notes: notes)
    }
  }
  private func replace(_ id: String, _ code: String, marks: Bool, notes: Bool) async throws {
    do {
      let new = try await put(id, marks: marks, notes: notes)
      guard new.code == code else {
        // 剛好在這一瞬間被別台關掉，伺服器就開了新的。沒有人按建立，收回。
        _ = try? await send("/api/shares/" + new.code, Data(), "DELETE")
        remember(id, try await ask(id))
        throw ShareTrouble.changed
      }
      remember(id, new)
    } catch {
      guard Self.undecided(error) else { throw error }
      guard let now = try? await ask(id) as ArticleShare?? else { throw ShareTrouble.unsure }
      remember(id, now)
      guard now?.code == code else { throw ShareTrouble.changed }
      if now?.marks != marks || now?.notes != (marks && notes) { throw error }
    }
  }

  /// 停止分享，舊網址永久失效。
  public func stopShare(_ share: ArticleShare) async throws(ShareTrouble) {
    struct Answer: Decodable { let ok: Bool }
    try await alone {
      var problem: Error = ShareTrouble.server
      do {
        let data = try await send("/api/shares/" + share.code, Data(), "DELETE")
        if try JSONDecoder().decode(Answer.self, from: data).ok {
          forget(share)
          return
        }
      } catch {
        guard Self.undecided(error) else { throw error }
        problem = error
      }
      // 伺服器說沒有這個碼，或不知道停了沒：看現在的清單，可能別台關掉後又重開了。
      guard let list = try? await shareList() else { throw ShareTrouble.unsure }
      sharing.shares = list
      saveShares()
      if list.contains(where: { $0.code == share.code }) { throw problem }
      forget(share)
      if let item = share.item, list.contains(where: { $0.item == item }) { throw ShareTrouble.changed }
    }
  }
  private func forget(_ share: ArticleShare) {
    sharing.shares.removeAll { $0.code == share.code }
    sharing.asked = sharing.asked.filter { $0.value != share.code }
    saveShares()
  }

  // 改了簡轉繁，已經分享的那一篇也要跟著改。只改現有的，絕不因此公開。沒改成的下次更新書目再試。
  func followShares() async {
    guard canChangeShares, sharing.enabled else { return }
    for id in (annotations.settings.follow ?? []).subtracting(annotations.settings.pending).sorted() {
      guard !sharing.busy else { return }
      let value = s2t(for: id)
      do {
        try await alone {
          let there = try await ask(id)
          remember(id, there)
          if let there, there.s2t != value { try await replace(id, there.code, marks: there.marks, notes: there.notes) }
        }
      } catch {
        guard [.changed, .missing].contains(error) else { return }
      }
      if s2t(for: id) == value, share(for: id).map({ $0.s2t == value }) ?? true { followed(id) }
    }
  }
}
