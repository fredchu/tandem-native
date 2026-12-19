import Foundation
import TandemKit
import Testing

@MainActor struct BackgroundAudioTests {
    // 使用 App 容器，讓 iOS 由系統背景工作階段下載。只連本機示範站。
    @Test func storesAudioInAppContainer() async throws {
        guard let port = ProcessInfo.processInfo.environment["TANDEM_DEMO_TEST_PORT"].flatMap(Int.init) else { return }
        try await download(from: port)
    }
    // 先跑 Tools/demo/cut.mjs，音檔送到一半就斷線；一個附 ETag，一個沒有。
    @Test(arguments: (ProcessInfo.processInfo.environment["TANDEM_CUT_PORTS"] ?? "").split(separator: ",").compactMap { Int($0) })
    func survivesCutConnection(_ port: Int) async throws {
        try await download(from: port)
    }
    private func download(from port: Int) async throws {
        let root = URL.applicationSupportDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let store = LibraryStore(environment: .init(
            baseURL: URL(string: "http://127.0.0.1:\(port)")!, root: root, allowsWrites: false))
        await store.refresh()
        let id = try #require(store.items.first { $0.audioDuration != nil }?.id)
        store.setPinned(id, true)
        #expect(store.downloads[id] == 0)
        for _ in 0..<600 where store.downloads[id] != nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(store.downloadFailures[id] == nil)
        #expect(store.items.first { $0.id == id }?.audio == .complete)
        let bytes = await store.storageUsage().audio
        print("背景下載完成，手機存了 \(bytes) 位元組")
        #expect(bytes > 0)
        store.removeAudio(id)
        #expect(store.items.first { $0.id == id }?.pinned == true)
        #expect(await store.storageUsage().audio == 0)
    }
}
