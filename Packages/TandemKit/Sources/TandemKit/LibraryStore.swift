import Foundation
import Observation

// D 席接手實作；目前是骨架，只有 preview 有資料。公開簽名是交接介面，不可自行更動。
@MainActor @Observable
public final class LibraryStore {
    public private(set) var items: [LibraryItem] = []
    public private(set) var isLoaded = false
    public private(set) var status = SyncStatus()

    public init(environment: TandemEnvironment) {}
    private init(items: [LibraryItem], status: SyncStatus) {
        self.items = items
        self.status = status
        isLoaded = true
    }

    public func start() {}
    public func refresh() async {}
    public func setPinned(_ id: String, _ on: Bool) { edit(id) { $0.pinned = on } }
    public func markFinished(_ id: String) { edit(id) { $0.progress = 1; $0.progressAt = .now } }
    public func restart(_ id: String) { edit(id) { $0.progress = 0; $0.progressAt = .now } }
    public func openReader(_ id: String) async throws(ReaderError) -> ReaderSession { throw .notOnDevice }

    public static func preview(_ items: [LibraryItem], status: SyncStatus = SyncStatus()) -> LibraryStore {
        LibraryStore(items: items, status: status)
    }

    private func edit(_ id: String, _ change: (inout LibraryItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
    }
}
