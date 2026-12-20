import Foundation
import Observation

/// 一篇公開出去的文章。拿到網址的人不用登入就能看。
public struct ArticleShare: Identifiable, Codable, Equatable, Sendable {
  public let code: String
  public var item: String?  // 伺服器上最新的編號；nil＝文章已不在書庫
  public var title: String?, author: String?
  public var marks: Bool, notes: Bool, s2t: Bool
  public var url: String
  public var created: Double?  // 伺服器開這個網址的時間，毫秒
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
    created = c.maybe(Double.self, .created)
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
  case another  // 同一篇有兩個網址都開著，只有較新的改得到
  case unsure  // 送出去了，但不知道成功沒
  case leftOpen  // 意外開出的新網址還沒收回，之後會自動再收
  case tookBack  // 意外開出的新網址，已經收回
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

/// 還沒有定論、要讓使用者知道的事。
public enum ShareNotice: Sendable {
  case leftOpen  // 有一個不該開的網址還沒收回
  case tookBack  // 遲到的動作又開了網址，已經關掉
  case creating  // 按過建立，沒有回音
  case changing  // 改過設定，沒有回音
  case reopening  // 已經停了，但之前還有動作沒有回音
}

@MainActor @Observable public final class Sharing {
  // 送出去還沒有回音的建立或修改。晚到的建立可能又開出網址；修改帶了代號，只改得到那一個，開不出新的。
  struct Late: Codable {
    var count = 0
    var until = Date.distantPast  // 過了這個時間再問一次，才算沒事
    var code: String?  // 開著也沒關係的那個網址
    var wanted = false  // 使用者按了建立，開出來就是要的
    var marks = false, notes = false, s2t = false
    var quiet: Bool?  // 看起來做完了，不用再提醒，但帳要留到時間到
    var limit: Limit?  // 使用者最後按的；背景跟著改簡轉繁不算按
    var before: Before?  // 最早那個還沒有回音的動作送出之前
    var creates: Int?  // 沒有回音的裡面有幾個是建立；舊版存的沒有這個數，當成都是
    func matches(_ s: ArticleShare) -> Bool { s.marks == marks && s.notes == notes && s.s2t == s2t }
    var mayOpen: Bool { creates != 0 }
    // 那個動作碰不碰得到這個網址。只有修改沒回音時，別的代號跟它無關。
    func reaches(_ s: ArticleShare) -> Bool { mayOpen || s.code == code }
    // 沒有人要的網址。隔了很久才開的，是別台刻意開的，不可以收；原本就開著的也不是它開的。
    func isStray(_ s: ArticleShare) -> Bool {
      mayOpen && !wanted && s.code != code && before?.had(s) != true && (s.created ?? 0) / 1000 <= until.timeIntervalSince1970 + 600
    }
  }
  struct Limit: Codable {
    let marks: Bool, notes: Bool
    func isExceeded(by s: ArticleShare) -> Bool { s.marks && !marks || s.notes && !notes }
  }
  struct Before: Codable {
    let codes: Set<String>  // 這台當時就知道開著的
    // 不比開的時間：手機時鐘可能不準，會把誤開的看成早就開著。沒見過的寧可關掉並提醒。
    func had(_ s: ArticleShare) -> Bool { codes.contains(s.code) }
  }
  static let patience: TimeInterval = 120
  struct Saved: Codable {
    var enabled = false
    var shares = [ArticleShare]()
    var revoke: Set<String>?
    var late: [String: Late]?
  }
  var revoke = Set<String>()  // 沒有人按建立卻開出來的，收回成功才拿掉
  var late = [String: Late]()
  var tookBack = Set<String>()  // 哪幾篇剛替使用者關掉過，看過就清
  public internal(set) var stopping = Set<String>()  // 按了停止，還在排隊或還沒有答案
  public internal(set) var unreadable = 0  // 清單裡看不懂的有幾筆，它們可能還公開著
  @ObservationIgnored var watch: Task<Void, Never>?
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
    sharing.revoke = saved.revoke ?? []
    sharing.late = saved.late ?? [:]
  }
  private func saveShares() {
    let saved = Sharing.Saved(enabled: sharing.enabled, shares: sharing.shares, revoke: sharing.revoke, late: sharing.late)
    // 存不進去時記憶體裡還有，這次開著仍會照做。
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
      keep(list)
      return nil
    } catch { return ShareTrouble(error) }
  }
  private func shareList() async throws -> Rows<ArticleShare> {
    try JSONDecoder().decode(Rows<ArticleShare>.self, from: await fetch("/api/shares"))
  }
  // 有看不懂的，就不能說原本那幾個已經停了，先留著。
  private func keep(_ list: Rows<ArticleShare>) {
    let known = Set(list.good.map(\.code))
    sharing.shares = list.good + (list.bad.isEmpty ? [] : sharing.shares.filter { !known.contains($0.code) })
    sharing.unreadable = list.bad.count
    saveShares()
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
  private func lateKey(_ id: String) -> String? {
    let now = currentID(for: id)
    return sharing.late.keys.first { currentID(for: $0) == now }
  }
  // code 是要改的那個網址；nil＝使用者按了建立。送出之前就先記下，App 中途被關掉也查得到。
  private func put(_ id: String, _ code: String?, marks: Bool, notes: Bool, pressed: Bool = true) async throws -> ArticleShare {
    let key = lateKey(id) ?? currentID(for: id), before = sharing.late[key], s2t = s2t(for: id)
    let creates = before.map { $0.creates ?? $0.count } ?? 0
    // 為別的網址按的，不可以套到這一個。
    let last = before.flatMap { $0.mayOpen || $0.code == code ? $0.limit : nil }
    sharing.late[key] = .init(
      count: (before?.count ?? 0) + 1, until: .now + Sharing.patience, code: code, wanted: code == nil,
      marks: marks, notes: marks && notes, s2t: s2t,
      limit: pressed ? .init(marks: marks, notes: marks && notes) : last, before: before?.before ?? openNow(id),
      creates: creates + (code == nil ? 1 : 0))
    saveShares()
    do {
      let new = try await write(id, code, marks: marks, notes: marks && notes, s2t: s2t)
      landed(key, code ?? new.code, created: code == nil)
      return new
    } catch {
      if Self.undecided(error) { watchShares() } else {
        sharing.late[key] = before
        saveShares()
      }
      if let e = error as? HTTPFailure, [400, 404].contains(e.code) { throw ShareTrouble.missing }
      throw error
    }
  }
  // 帶了代號，伺服器就只改那一個，對不上回 409，不會新建。不帶代號（建立）才會開出新網址。
  private func write(_ id: String, _ code: String?, marks: Bool, notes: Bool, s2t: Bool) async throws -> ArticleShare {
    struct Body: Encodable { let marks, notes, s2t: Bool, code: String? }
    let body = Body(marks: marks, notes: notes, s2t: s2t, code: code)
    let data = try await send("/api/share/" + currentID(for: id), JSONEncoder().encode(body), "PUT")
    return try JSONDecoder().decode(ArticleShare.self, from: data)
  }
  private func openNow(_ id: String) -> Sharing.Before {
    let now = currentID(for: id)
    return .init(codes:Set(sharing.shares.filter { $0.item.map(currentID) == now }.map(\.code)))
  }
  // 遲到的動作把使用者拿掉的畫線或備註又打開了：改回最後按的。只往不公開的方向改，其他照伺服器現在的樣子。
  private func narrow(_ id: String, _ found: ArticleShare, _ limit: Sharing.Limit) async throws {
    let before = openNow(id)
    sharing.late[id]?.until = .now + Sharing.patience  // 這一次也可能沒有回音，多盯一陣子
    saveShares()
    let new = try await write(
      id, found.code, marks: found.marks && limit.marks, notes: found.notes && limit.notes, s2t: found.s2t)
    remember(id, new)
    if new.code != found.code, !before.had(new) { try await takeBack(id, new) }
  }
  // 伺服器現在的樣子跟最後那個動作一樣。可能是它做完了，也可能是別的動作做的，所以帳留著。
  private func seen(_ id: String, _ code: String) {
    guard let key = lateKey(id) else { return }
    sharing.late[key]?.code = code
    sharing.late[key]?.wanted = false
    sharing.late[key]?.quiet = true
    saveShares()
  }
  // 有一個動作確定做完了。更早的可能還在路上，帳要留著。
  private func landed(_ id: String, _ code: String, created: Bool) {
    guard let key = lateKey(id), var late = sharing.late[key] else { return }
    late.count -= 1
    if created { late.creates = late.creates.map { $0 - 1 } }
    late.code = code
    late.wanted = false
    late.quiet = true
    sharing.late[key] = late.count > 0 ? late : nil
    saveShares()
  }

  /// 這一篇現在有沒有分享，以伺服器說的為準。
  @discardableResult public func checkShare(_ id: String) async throws(ShareTrouble) -> ArticleShare? {
    let before = sharing.edition
    do {
      let found = try await ask(id)
      if before == sharing.edition {
        remember(id, found)
        if let found, let late = lateKey(id).flatMap({ sharing.late[$0] }) {
          if late.isStray(found) { Task { await settleShares() } } else if late.reaches(found), late.matches(found) { seen(id, found.code) }
        }
      }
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
  private func alone(waits: Bool = false, _ work: () async throws -> Void) async throws(ShareTrouble) {
    guard canChangeShares else { throw .readOnly }
    while waits, sharing.busy {
      do { try await Task.sleep(for: .milliseconds(50)) } catch { throw ShareTrouble(error) }
    }
    guard !sharing.busy else { return }
    sharing.busy = true
    sharing.edition += 1
    defer {
      sharing.busy = false
      sharing.edition += 1
      if sharing.watch == nil { watchShares() }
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
        let mine = lateKey(id).flatMap { sharing.late[$0] }
        remember(id, there)
        if let mine, mine.wanted, mine.matches(there) {  // 上次按的其實成功了
          seen(id, there.code)
          if there.marks == marks, there.notes == (marks && notes) { return }
        } else if let key = lateKey(id), mine?.reaches(there) == true {
          sharing.late[key]?.code = there.code
          sharing.late[key]?.wanted = false
          saveShares()
        }
        throw ShareTrouble.changed
      }
      await fetchSetting(currentID(for: id))  // 從清單直接分享時，這台可能還不知道這篇的簡轉繁設定
      do { remember(id, try await put(id, nil, marks: marks, notes: notes)) } catch {
        guard Self.undecided(error) else { throw error }
        guard let now = try? await ask(id) as ArticleShare?? else { throw ShareTrouble.unsure }
        remember(id, now)
        // 現在沒有，不等於沒送到：可能晚一點才做。
        guard let now, let late = lateKey(id).flatMap({ sharing.late[$0] }), late.matches(now) else { throw ShareTrouble.unsure }
        seen(id, now.code)
      }
    }
  }

  /// 改帶什麼，網址不變。別台已經關掉或重開過就不改，也不可以順手又公開一次。
  public func changeShare(_ id: String, _ share: ArticleShare, marks: Bool, notes: Bool) async throws(ShareTrouble) {
    try await alone {
      let there = try await ask(id)
      guard there?.code == share.code else { throw try await whyNot(id, share.code) }
      remember(id, there)
      try await replace(id, share.code, marks: marks, notes: notes)
    }
  }
  // 這個網址改不到，不等於停了：同一篇可能有兩個網址，伺服器只認較新的。清單說沒有，才算停了。
  private func whyNot(_ id: String, _ code: String) async throws -> ShareTrouble {
    guard let list = try? await shareList() else { return .unsure }
    keep(list)
    guard let old = list.good.first(where: { $0.code == code }) else {
      if !list.bad.isEmpty { return .unsure }  // 看不懂的那筆可能就是它
      sharing.asked = sharing.asked.filter { $0.value != code }
      return .changed
    }
    guard let item = old.item, let new = list.good.first(where: { $0.item == item }), new.code != code else { return .missing }
    sharing.asked[currentID(for: id)] = new.code
    return .another
  }
  private func replace(_ id: String, _ code: String, marks: Bool, notes: Bool, pressed: Bool = true) async throws {
    let before = openNow(id)
    do {
      let new = try await put(id, code, marks: marks, notes: notes, pressed: pressed)
      remember(id, new)
      if before.had(new), new.code != code { throw ShareTrouble.changed }
      if new.code != code { try await takeBack(id, new) }  // 回音說是這一次開的。現在的伺服器不會，萬一換回舊版才會
    } catch let e as HTTPFailure where e.code == 409 {
      throw try await whyNot(id, code)
    } catch {
      guard Self.undecided(error) else { throw error }
      guard let now = try? await ask(id) as ArticleShare?? else { throw ShareTrouble.unsure }
      remember(id, now)
      guard let now, let late = lateKey(id).flatMap({ sharing.late[$0] }) else { throw ShareTrouble.unsure }
      guard now.code == code else {
        if !before.had(now), late.isStray(now) { try await takeBack(id, now) }
        throw ShareTrouble.changed  // 修改開不出新網址，這是別台開的
      }
      guard late.matches(now) else { throw ShareTrouble.unsure }
      seen(id, code)
    }
  }
  // 沒有人要的網址：收回；收不回就記著，之後再收。
  private func takeBack(_ id: String, _ share: ArticleShare) async throws {
    sharing.revoke.insert(share.code)
    saveShares()
    guard await revoked(share.code) else {
      remember(id, share)
      throw ShareTrouble.leftOpen
    }
    throw ShareTrouble.tookBack
  }
  // 伺服器有好好回答，不管有沒有這個碼，它都已經不在了。
  private func revoked(_ code: String) async -> Bool {
    struct Answer: Decodable { let ok: Bool }
    guard let data = try? await send("/api/shares/" + code, Data(), "DELETE"),
      (try? JSONDecoder().decode(Answer.self, from: data)) != nil
    else { return false }
    sharing.revoke.remove(code)
    sharing.shares.removeAll { $0.code == code }
    sharing.asked = sharing.asked.filter { $0.value != code }
    saveShares()
    return true
  }

  /// 停止分享，舊網址永久失效。剛好在忙就排在後面，一定會送。
  public func stopShare(_ share: ArticleShare) async throws(ShareTrouble) {
    struct Answer: Decodable { let ok: Bool }
    sharing.stopping.insert(share.code)
    defer { sharing.stopping.remove(share.code) }
    try await alone(waits: true) {
      var problem: Error?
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
      keep(list)
      if list.good.contains(where: { $0.code == share.code }) {
        throw problem is HTTPFailure || problem == nil ? ShareTrouble.server : .unsure
      }
      if problem != nil, !list.bad.isEmpty { throw ShareTrouble.unsure }  // 看不懂的那筆可能就是它
      forget(share)
      if let item = share.item, list.good.contains(where: { $0.item == item }) { throw ShareTrouble.changed }
    }
  }
  private func forget(_ share: ArticleShare) {
    // 之前還有動作沒有回音：建立晚到會再開一個。從現在起再盯一陣子。
    for (key, late) in sharing.late where late.code == share.code || share.item.map(currentID) == currentID(for: key) {
      sharing.late[key]?.wanted = false
      sharing.late[key]?.until = .now + Sharing.patience
      watchShares()
    }
    sharing.shares.removeAll { $0.code == share.code }
    sharing.asked = sharing.asked.filter { $0.value != share.code }
    saveShares()
  }

  /// 這一篇還有什麼沒有定論。
  public func shareNotice(_ id: String) -> ShareNotice? {
    let now = share(for: id)
    if let now, sharing.revoke.contains(now.code) { return .leftOpen }
    if sharing.tookBack.contains(currentID(for: id)) { return .tookBack }
    guard !sharing.busy, let late = lateKey(id).flatMap({ sharing.late[$0] }) else { return nil }
    if let now { return late.quiet == true || !late.reaches(now) ? nil : .changing }
    return late.wanted ? .creating : late.mayOpen ? .reopening : nil
  }
  /// 設定清單用：任何一篇有要講的。
  public var sharesNotice: ShareNotice? {
    !sharing.revoke.isEmpty ? .leftOpen : !sharing.tookBack.isEmpty ? .tookBack : nil
  }
  public func sawShareNotice(_ id: String? = nil) {
    if let id { sharing.tookBack.remove(currentID(for: id)) } else { sharing.tookBack = [] }
  }

  // 還有沒定論的，就隔一會兒問一次，越隔越久。App 關掉也沒關係，下次更新書目會接著問。
  private func watchShares() {
    guard !sharing.late.isEmpty || !sharing.revoke.isEmpty else { return }
    sharing.watch?.cancel()
    sharing.watch = Task { [weak self] in
      for seconds in [1, 2, 4, 8, 15, 30, 61, 60] {
        do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
        guard let self else { return }
        await self.settleShares()
        if Task.isCancelled { return }
        if self.sharing.late.isEmpty, self.sharing.revoke.isEmpty { break }
      }
      self?.sharing.watch = nil
      if self?.sharing.late.values.contains(where: { $0.until > .now }) == true { self?.watchShares() }  // 中途延長過
    }
  }
  func settleShares() async {
    guard canChangeShares, sharing.enabled, !sharing.busy else { return }
    if !sharing.revoke.isEmpty {
      try? await alone { for code in sharing.revoke.sorted() { guard await revoked(code) else { return } } }
    }
    for id in sharing.late.keys.sorted() {
      let before = sharing.edition, start = Date()
      guard !sharing.busy, let found = try? await ask(id) as ArticleShare??, before == sharing.edition,
        let late = sharing.late[id]
      else { return }
      if let found, late.isStray(found) {
        try? await alone { try await takeBack(id, found) }
        if !sharing.revoke.contains(found.code) { sharing.tookBack.insert(currentID(for: id)) }
        continue  // 不確定是不是那個遲到的動作開的，所以繼續盯到時間到
      }
      remember(id, found)
      // 最後按的還沒有回音時先等，它可能正要做；時間到了還是比較公開，才動手。
      if let found, let limit = late.limit, late.wanted || found.code == late.code, limit.isExceeded(by: found),
        late.quiet == true || start >= late.until
      {
        do { try await alone { try await narrow(id, found, limit) } } catch {
          if error == .tookBack { sharing.tookBack.insert(currentID(for: id)) }
        }
        continue
      }
      if let found, late.reaches(found) {
        if late.matches(found) { seen(id, found.code) }
        sharing.late[id]?.code = found.code
        sharing.late[id]?.wanted = false
      }
      if start >= late.until { sharing.late[id] = nil }
      saveShares()
    }
  }

  // 改了簡轉繁，已經分享的那一篇也要跟著改。只改現有的，絕不因此公開。沒改成的下次更新書目再試。
  func followShares() async {
    guard canChangeShares, sharing.enabled else { return }
    await settleShares()
    for id in (annotations.settings.follow ?? []).subtracting(annotations.settings.pending).sorted() {
      guard !sharing.busy else { return }
      let value = s2t(for: id)
      do {
        try await alone {
          let there = try await ask(id)
          remember(id, there)
          if let there, there.s2t != value { try await replace(id, there.code, marks: there.marks, notes: there.notes, pressed: false) }
        }
      } catch {
        if error == .tookBack { sharing.tookBack.insert(currentID(for: id)) }
        guard [.changed, .another, .missing, .tookBack].contains(error) else { return }
      }
      if s2t(for: id) == value, lateKey(id).map({ sharing.late[$0]?.quiet == true }) ?? true, share(for: id).map({ $0.s2t == value }) ?? true { followed(id) }
    }
  }
}
