import Foundation
import Testing
@testable import TandemKit

@MainActor struct AudioDownloadTests {
  let f = Fixture()

  @Test func pinCancelAndFailure() async throws {
    let server = Server()
    await server.set(voiced: ["a"])
    let s = f.store()
    s.fetch = { try await server.get($0) }
    await s.refresh()
    await s.settle()
    s.setPinned("a", true)
    #expect(s.downloads["a"] == 0)
    s.cancelDownload("a")
    #expect(s.downloads["a"] == nil && s.records["a"]?.pinned == true)
    s.startDownload("b")
    #expect(s.downloads["b"] == nil)
    s.startDownload("a")
    for _ in 0..<300 where s.downloadFailures["a"] == nil {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(s.downloadFailures["a"] != nil)
    #expect(s.records["a"]?.item.audio == .failed)
    s.startDownload("a")
    #expect(s.downloadFailures["a"] == nil && s.downloads["a"] == 0)
    s.cancelDownload("a")
    await Task.yield()
    #expect(s.records["a"]?.item.audio == LocalState.none)
  }

  @Test func rejectsWrongLengthAndStaleVersion() {
    let path = "/api/audio/a.m4a?v=82-12"
    #expect(AudioTransfer.valid(path, received: 82, expected: 82))
    #expect(!AudioTransfer.valid(path, received: 82, expected: 90))
    #expect(!AudioTransfer.valid(path, received: 83, expected: 83))
    #expect(!AudioTransfer.valid(path, received: 0, expected: 0))
  }

  @Test func downloadReplayAndRemoveOnlyAudio() async throws {
    guard let port = ProcessInfo.processInfo.environment["TANDEM_DEMO_TEST_PORT"].flatMap(Int.init)
      else { return }
    let env = TandemEnvironment(baseURL: URL(string: "http://127.0.0.1:\(port)")!, root: f.root, allowsWrites: false)
    let s = LibraryStore(environment: env)
    await s.refresh()
    await s.settle()
    let id = try #require(s.items.first { $0.kind == .epub && $0.audioDuration != nil }?.id)
    s.wifi = true
    s.setPinned(id, true)
    for _ in 0..<800 where s.downloads[id] != nil || s.records[id]?.text != .complete || s.records[id]?.images != .complete {
      try await Task.sleep(for: .milliseconds(25))
    }
    await s.settle()
    #expect(s.downloadFailures[id] == nil)
    #expect(s.records[id]?.images == .complete)
    let saved = try #require(s.records[id]?.audio)
    let file = try #require(s.audioFile(id, saved.path))
    let original = try await Transport.send(env, saved.path)
    #expect(try Data(contentsOf: file) == original)
    #expect(await s.storageUsage().audio == saved.bytes)
    let next = LibraryStore(environment: env)
    next.fetch = { _ in throw URLError(.notConnectedToInternet) }
    await next.refresh()
    #expect(next.audioFile(id, saved.path) == file)
    #expect(next.items.first(where: { $0.id == id })?.audio == .complete)
    next.removeAudio(id)
    #expect(next.records[id]?.pinned == true && next.records[id]?.text == .complete)
    #expect(next.records[id]?.images == .complete)
    #expect(next.records[id]?.audio == nil && !FileManager.default.fileExists(atPath: file.path))
    #expect(await next.storageUsage().audio == 0)
  }

}

extension AudioDownloadTests {
  @Test func cancelledTransferCannotReplaceNewRequest() async throws {
    let server = Server()
    await server.set(voiced: ["a"])
    let s = f.store()
    s.fetch = { try await server.get($0) }
    await s.refresh()
    await s.settle()
    let path = "/api/audio/a.m4a?v=4-1"
    let old = AudioTransfer(path: path)
    s.update("a") { $0.audioTransfer = old }
    s.cancelDownload("a")
    let next = AudioTransfer(path: path)
    s.update("a") { $0.audioTransfer = next }
    let url = try #require(s.streamURL(path))
    let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
      headerFields: ["Content-Type": "audio/mp4", "Content-Length": "4"])
    let file = f.root.appendingPathComponent("partial")
    try Data([1,2,3,4]).write(to: file)
    s.finishDownload(old.token, file, response: response)
    s.downloadFailed(old.token, URLError(.cancelled))
    #expect(s.records["a"]?.audio == nil)
    #expect(s.records["a"]?.audioTransfer == next)
    s.finishDownload(next.token, file, response: response)
    let saved = try #require(s.audioFile("a", path))
    try Data([1]).write(to: saved)
    let restored = f.store()
    restored.fetch = { _ in throw URLError(.notConnectedToInternet) }
    await restored.refresh()
    #expect(restored.records["a"]?.audio == nil)
    #expect(restored.records["a"]?.audioTransfer != nil)
    restored.cancelDownload("a")
  }
}

extension AudioDownloadTests {
  @Test func interruptedBeforeTaskCreationResumesOnOpen() async throws {
    guard let port = ProcessInfo.processInfo.environment["TANDEM_DEMO_TEST_PORT"].flatMap(Int.init)
    else { return }
    let env = TandemEnvironment(baseURL: URL(string: "http://127.0.0.1:\(port)")!, root: f.root, allowsWrites: false)
    let first = LibraryStore(environment: env)
    await first.refresh()
    await first.settle()
    let id = try #require(first.items.first { $0.audioDuration != nil }?.id)
    first.update(id) { $0.audioTransfer = AudioTransfer() }
    let next = LibraryStore(environment: env)
    try await next.open()
    #expect(next.downloads[id] == 0)
    for _ in 0..<300 where next.downloads[id] != nil {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(next.records[id]?.audio != nil)
    #expect(next.records[id]?.pinned == false)
    next.removeAudio(id)
  }
}
