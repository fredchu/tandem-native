import Foundation

// 系統在 didFinishDownloadingTo 返回時就會清掉暫存檔。委派指定主佇列，
// 在同一個回呼內核對、移檔、登記，全部做完才回覆背景喚醒。
@MainActor final class AudioDelegate: NSObject, @preconcurrency URLSessionDownloadDelegate {
  weak var store: LibraryStore?

  func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
    didFinishDownloadingTo location: URL) {
    guard let token = downloadTask.taskDescription else { return }
    store?.finishDownload(token, location, response: downloadTask.response, task: downloadTask)
  }

  func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
    guard totalBytesExpectedToWrite > 0, let token = downloadTask.taskDescription,
      let store, let id = store.transferID(token) else { return }
    let fraction = min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    if fraction - (store.downloads[id] ?? 0) >= 0.005 {
      store.audioJobs.progress[id] = fraction
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    if let token = task.taskDescription, let error { store?.downloadFailed(token, error, task: task) }
  }

  func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
    let done = store?.audioJobs.completion
    store?.audioJobs.completion = nil
    done?()
  }
}

extension LibraryStore {
  private var audioIdentifier: String {
    "tandem.audio." + (env?.root.lastPathComponent ?? "preview")
  }

  func transferSession() -> URLSession {
    if let session = audioJobs.session { return session }
    #if os(iOS) || os(visionOS)
    let config = URLSessionConfiguration.background(withIdentifier: audioIdentifier)
    config.sessionSendsLaunchEvents = true
    config.isDiscretionary = false
    #else
    let config = URLSessionConfiguration.ephemeral
    #endif
    config.httpMaximumConnectionsPerHost = 2
    let delegate = AudioDelegate()
    delegate.store = self
    let session = URLSession(configuration: config, delegate: delegate, delegateQueue: .main)
    audioJobs.session = session
    return session
  }

  public func handleAudioEvents(_ identifier: String, completion: @escaping () -> Void) {
    guard identifier == audioIdentifier else { completion(); return }
    audioJobs.completion = completion
    Task {
      do {
        try await open()
        _ = transferSession()
      } catch {
        audioJobs.completion = nil
        completion()
      }
    }
  }
}
