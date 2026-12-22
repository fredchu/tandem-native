import Foundation
import Observation

// 保留下載意圖和這次請求的編號。取消後即使舊回呼晚到，也不能蓋掉新的檔案。
struct AudioTransfer: Codable, Equatable, Sendable {
  var token = UUID().uuidString
  var path: String?
  var failure: String?
  var waits: Bool?  // 沒網路或沒登入才停的，連上後自己再試
  var state: LocalState { failure == nil ? .queued : .failed }

  static func valid(_ path: String, received: Int64, expected: Int64) -> Bool {
    guard received > 0, received == expected else { return false }
    // 示範站和正式站都把大小、修改時間放在 v。若網址已過期，不能把新版登記成舊版。
    if let version = URLComponents(string: path)?.queryItems?.first(where: { $0.name == "v" })?.value,
      version.contains("-"), let size = version.split(separator: "-").first.flatMap({ Int64($0) }) {
      return size == received
    }
    return true
  }
}

extension Record {
  mutating func inheritAudio(from old: inout Record) {
    guard entry.audio != nil, audioTransfer == nil, audio == nil,
      old.audio != nil || old.audioTransfer != nil else { return }
    audioTransfer = AudioTransfer()
    old.audioTransfer = nil
    audio = old.audio
    old.audio = nil
  }
}

@MainActor @Observable final class AudioJobs {
  var progress = [String: Double]()
  var failures = [String: String]()
  @ObservationIgnored var tasks = [String: URLSessionTask]()
  @ObservationIgnored var preparing = Set<String>()
  @ObservationIgnored var session: URLSession?
  @ObservationIgnored var completion: (() -> Void)?
}

extension LibraryStore {
  public var downloads: [String: Double] { audioJobs.progress }
  public var downloadFailures: [String: String] { audioJobs.failures }

  public func startDownload(_ id: String) {
    guard let row = records[id], row.entry.audio != nil, row.visible else { return }
    // 空間滿時資料庫也寫不進去，失敗只記在記憶體，仍要能重試。
    if let request = row.audioTransfer, request.failure == nil, audioJobs.failures[id] == nil { return }
    if let saved = row.audio, audioFile(id, saved.path) != nil, row.audioTransfer == nil {
      checkAudioVersion(id)
      return
    }
    update(id) { $0.audioTransfer = AudioTransfer() }
    prepareDownload(id)
  }

  public func cancelDownload(_ id: String) {
    dropTransfer(id)
    // 取消的是換新版：舊檔跟現在的內文對不上，播放器不會用，留著會說成已存好。
    guard let old = records[id]?.audio, let path = listedAudio(id), path != old.path else { return }
    update(id) { $0.audio = nil }
    if records[id]?.audio == nil { discardAudio(old) }
  }

  private func dropTransfer(_ id: String) {
    let token = records[id]?.audioTransfer?.token
    update(id) { $0.audioTransfer = nil }
    if let token { audioJobs.tasks.removeValue(forKey: token)?.cancel() }
    audioJobs.progress[id] = nil
    audioJobs.failures[id] = nil
  }

  public func removeAudio(_ id: String) {
    dropTransfer(id)
    let old = records[id]?.audio
    update(id) { $0.audio = nil }
    if records[id]?.audio == nil { discardAudio(old) }
  }

  private func discardAudio(_ file: Record.SavedAudio?) {
    guard let name = file?.name, let root = env?.root, name.hasPrefix("audio/"),
      !name.contains("..") else { return }
    try? FileManager.default.removeItem(at: root.appendingPathComponent(name))
  }

  func restoreDownloads() {
    for row in records.values {
      let id = row.entry.id
      if let saved = row.audio, audioFile(id, saved.path) == nil {
        update(id) {
          $0.audio = nil
          $0.audioTransfer = $0.audioTransfer ?? AudioTransfer()
        }
        if records[id]?.audio == nil { discardAudio(saved) }
      }
      if let failure = row.audioTransfer?.failure { audioJobs.failures[id] = failure }
    }
    // 檔案搬好、還沒登記就被收掉的，沒人認得，清掉。
    if let folder = env?.root.appendingPathComponent("audio") {
      let known = Set(records.values.compactMap { $0.audio?.name })
      for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
      where !known.contains("audio/" + name) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
      }
    }
    resumeDownloads()
  }

  // 書目更新成功，代表連得上也有登入。
  func retryDownloads() {
    for row in records.values where row.audioTransfer?.waits == true { startDownload(row.entry.id) }
  }

  func resumeDownloads() {
    let waiting = records.values.filter { $0.audioTransfer?.state == .queued && $0.visible }
    guard !waiting.isEmpty || audioJobs.session != nil else { return }
    for row in waiting where audioJobs.progress[row.entry.id] == nil { audioJobs.progress[row.entry.id] = 0 }
    Task {
      let tasks = await transferSession().allTasks
      for task in tasks {
        guard let token = task.taskDescription, let id = transferID(token) else {
          task.cancel()
          continue
        }
        audioJobs.tasks[token] = task
        audioJobs.progress[id] = max(0, task.progress.fractionCompleted)
        if task.state == .suspended { task.resume() }
      }
      for row in waiting { prepareDownload(row.entry.id) }
    }
  }

  func transferID(_ token: String) -> String? {
    records.values.first { $0.audioTransfer?.token == token && $0.audioTransfer?.failure == nil }?.entry.id
  }

  private func prepareDownload(_ id: String) {
    guard let job = records[id]?.audioTransfer, job.failure == nil,
      audioJobs.tasks[job.token] == nil, audioJobs.preparing.insert(job.token).inserted else { return }
    audioJobs.progress[id] = 0
    audioJobs.failures[id] = nil
    Task {
      defer { audioJobs.preparing.remove(job.token) }
      do {
        // 釘選同時會抓整本，這裡只取音檔網址，避免播放器先抓一章搶先登記成部分下載。
        guard let root = env?.root else { throw ReaderError.missing }
        let endpoint = "/api/item/" + id
        let bytes: Data
        if let file = records[id]?.bundle?.url(endpoint, root: root),
          let local = try? Data(contentsOf: file) {
          bytes = local
        } else {
          bytes = try await fetch(endpoint)
        }
        let detail = try JSONDecoder().decode(Detail.self, from: bytes)
        guard detail.id == id, let path = detail.audio?.url else { throw ReaderError.missing }
        guard transferID(job.token) == id else { return }
        guard let url = streamURL(path) else { throw ReaderError.missing }
        if let saved = records[id]?.audio, audioFile(id, path) != nil, saved.path == path {
          dropTransfer(id)
          return
        }
        update(id) { $0.audioTransfer?.path = path }
        guard records[id]?.audioTransfer?.path == path else { throw ReaderError.unreadable }
        let task = transferSession().downloadTask(with: url)
        task.taskDescription = job.token
        audioJobs.tasks[job.token] = task
        task.resume()
      } catch {
        downloadFailed(job.token, error)
      }
    }
  }

  // 手機裡的書目細節寫的音檔網址，帶版本。播放器照這個找本機檔。
  private func listedAudio(_ id: String) -> String? {
    guard let root = env?.root, let file = records[id]?.bundle?.url("/api/item/" + id, root: root),
      let data = try? Data(contentsOf: file) else { return nil }
    return (try? JSONDecoder().decode(Detail.self, from: data))?.audio?.url
  }

  // 重新抓過書目細節時，只有原本按過下載的項目才追新版。
  func checkAudioVersion(_ id: String) {
    guard let row = records[id], let old = row.audioTransfer?.path ?? row.audio?.path,
      let path = listedAudio(id), path != old else { return }
    dropTransfer(id)
    update(id) { $0.audioTransfer = AudioTransfer() }
    prepareDownload(id)
  }

  // task 是系統回報的那一次。重開後已經另外開始時，舊的那次說什麼都不算。
  func downloadFailed(_ token: String, _ error: Error, task: URLSessionTask? = nil) {
    if let task, let now = audioJobs.tasks[token], now.taskIdentifier != task.taskIdentifier { return }
    audioJobs.tasks[token] = nil
    guard let id = transferID(token) else { return }
    let trouble = Trouble(error)
    // 使用者取消時編號已經作廢，走不到這裡。這是系統取消的，例如 App 被滑掉，要接著下載。
    if task != nil, trouble == .cancelled { return prepareDownload(id) }
    let text: String
    if Self.outOfSpace(error) {
      text = "\(Device.name)空間不夠，請騰出空間再試。"
    } else if trouble == .identity {
      text = "目前沒有權限下載音檔。"
      judgeSingle(.identity)
    } else {
      text = "音檔沒存好，請再試一次。"
    }
    update(id) {
      $0.audioTransfer?.failure = text
      $0.audioTransfer?.waits = !Self.outOfSpace(error) && [.identity, .offline, .timeout].contains(trouble)
    }
    audioJobs.progress[id] = nil
    audioJobs.failures[id] = text
    // 內容對不上，多半是伺服器換了檔，手機裡的網址過期。重抓細節，網址真的變了才會再下載。
    if trouble == .content, records[id]?.bundle != nil {
      Task {
        if records[id]?.bundle?.rest != nil { await finish(id) }
        await cache(id)
      }
    }
  }
  // 真正的原因常包在裡面，一層一層找。
  private static func outOfSpace(_ error: Error) -> Bool {
    var next = error as NSError?
    while let e = next {
      if e.domain == NSCocoaErrorDomain, e.code == CocoaError.fileWriteOutOfSpace.rawValue { return true }
      if e.domain == NSPOSIXErrorDomain, e.code == Int(ENOSPC) { return true }
      next = e.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    return false
  }

  func finishDownload(_ token: String, _ temp: URL, response: URLResponse?, task: URLSessionTask? = nil) {
    guard let id = transferID(token), let root = env?.root,
      let path = records[id]?.audioTransfer?.path else { return }
    do {
      // 背景下載會自己跟著轉址。到了別的主機就是被帶去登入頁。
      if let host = response?.url?.host, host != env?.baseURL.host { throw HTTPFailure(code: 302) }
      // 斷線後接著抓的，最後一次回應是 206，只說後半段的長度；總長在 Content-Range 的斜線後面。
      guard let http = response as? HTTPURLResponse, [200, 206].contains(http.statusCode) else {
        throw HTTPFailure(code: (response as? HTTPURLResponse)?.statusCode ?? 0)
      }
      let total = http.statusCode == 200 ? http.expectedContentLength
        : http.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap { Int64($0) } ?? -1
      let bytes = Int64(try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
      guard response?.url == streamURL(path),
        http.mimeType?.hasPrefix("audio/") == true || http.mimeType == "application/octet-stream",
        AudioTransfer.valid(path, received: bytes, expected: total)
      else { throw ReaderError.unreadable }
      let fm = FileManager.default
      var folder = root.appendingPathComponent("audio", isDirectory: true)
      try fm.createDirectory(at: folder, withIntermediateDirectories: true)
      var flags = URLResourceValues()
      flags.isExcludedFromBackup = true
      try folder.setResourceValues(flags)
      let name = "audio/" + UUID().uuidString + "." + (http.url?.pathExtension ?? "m4a")
      let saved = Record.SavedAudio(path: path, name: name, bytes: bytes)
      let old = records[id]?.audio
      try fm.moveItem(at: temp, to: root.appendingPathComponent(name))
      update(id) {
        $0.audio = saved
        $0.audioTransfer = nil
      }
      guard records[id]?.audio == saved else {
        discardAudio(saved)
        throw ReaderError.unreadable
      }
      discardAudio(old)
      // 重開後又另外開始了一次，舊的先到，就不用再抓。
      if let other = audioJobs.tasks.removeValue(forKey: token), other.taskIdentifier != task?.taskIdentifier {
        other.cancel()
      }
      audioJobs.progress[id] = nil
      audioJobs.failures[id] = nil
      playback.audioSaved(id)
    } catch { downloadFailed(token, error, task: task) }
  }
}
