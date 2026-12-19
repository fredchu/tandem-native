import Foundation
import Observation

// 保留下載意圖和這次請求的編號。取消後即使舊回呼晚到，也不能蓋掉新的檔案。
struct AudioTransfer: Codable, Equatable, Sendable {
  var token = UUID().uuidString
  var path: String?
  var failure: String?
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
    if let request = row.audioTransfer, request.failure == nil { return }
    if let saved = row.audio, audioFile(id, saved.path) != nil, row.audioTransfer == nil {
      checkAudioVersion(id)
      return
    }
    update(id) { $0.audioTransfer = AudioTransfer() }
    prepareDownload(id)
  }

  public func cancelDownload(_ id: String) {
    let token = records[id]?.audioTransfer?.token
    update(id) { $0.audioTransfer = nil }
    if let token { audioJobs.tasks.removeValue(forKey: token)?.cancel() }
    audioJobs.progress[id] = nil
    audioJobs.failures[id] = nil
  }

  public func removeAudio(_ id: String) {
    cancelDownload(id)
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
    resumeDownloads()
  }

  func resumeDownloads() {
    let waiting = records.values.filter { $0.audioTransfer?.state == .queued && $0.visible }
    guard !waiting.isEmpty || audioJobs.session != nil else { return }
    for row in waiting { audioJobs.progress[row.entry.id] = 0 }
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
        guard records[id]?.audioTransfer?.token == job.token else { return }
        guard let url = streamURL(path) else { throw ReaderError.missing }
        if let saved = records[id]?.audio, audioFile(id, path) != nil, saved.path == path {
          cancelDownload(id)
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

  // 重新抓過書目細節時，只有原本按過下載的項目才追新版。
  func checkAudioVersion(_ id: String) {
    guard let row = records[id], let old = row.audioTransfer?.path ?? row.audio?.path,
      let root = env?.root, let file = row.bundle?.url("/api/item/" + id, root: root),
      let data = try? Data(contentsOf: file),
      let path = (try? JSONDecoder().decode(Detail.self, from: data))?.audio?.url,
      path != old else { return }
    cancelDownload(id)
    update(id) { $0.audioTransfer = AudioTransfer() }
    prepareDownload(id)
  }

  func downloadFailed(_ token: String, _ error: Error) {
    audioJobs.tasks[token] = nil
    guard let id = transferID(token) else { return }
    let text: String
    if (error as? CocoaError)?.code == .fileWriteOutOfSpace {
      text = "手機空間不夠，請騰出空間再試。"
    } else if Trouble(error) == .identity {
      text = "目前沒有權限下載音檔。"
      judgeSingle(.identity)
    } else {
      text = "音檔沒存好，請再試一次。"
    }
    update(id) { $0.audioTransfer?.failure = text }
    audioJobs.progress[id] = nil
    audioJobs.failures[id] = text
  }

  func finishDownload(_ token: String, _ temp: URL, response: URLResponse?) {
    audioJobs.tasks[token] = nil
    guard let id = transferID(token), let root = env?.root,
      let path = records[id]?.audioTransfer?.path else { return }
    do {
      guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
        throw HTTPFailure(code: (response as? HTTPURLResponse)?.statusCode ?? 0)
      }
      let bytes = Int64(try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
      guard response?.url == streamURL(path),
        http.mimeType?.hasPrefix("audio/") == true || http.mimeType == "application/octet-stream",
        AudioTransfer.valid(path, received: bytes, expected: http.expectedContentLength)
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
      audioJobs.progress[id] = nil
      audioJobs.failures[id] = nil
      playback.audioSaved(id)
    } catch { downloadFailed(token, error) }
  }
}
