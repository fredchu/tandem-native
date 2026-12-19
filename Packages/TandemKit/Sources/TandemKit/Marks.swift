import Foundation

/// 與網頁引擎相同，章從零開始，範圍不含 end。
public struct ReaderSelection: Codable, Hashable, Sendable {
  public let ch: Int
  public let start: Int
  public let end: Int
  public let quote: String

  public init(ch: Int, start: Int, end: Int, quote: String) {
    self.ch = ch
    self.start = start
    self.end = end
    self.quote = quote
  }
}

public struct ReaderMark: Identifiable, Codable, Hashable, Sendable {
  public let id: String
  public var item: String
  public let ch: Int
  public let start: Int
  public let end: Int
  public let quote: String
  public var note: String?
  public let color: String
  public var updated: Int64
  public var unresolved: Bool { ch < 0 || start < 0 || end <= start }
}

public enum SelectionAction: Sendable { case highlight, note }

extension LibraryStore {
  public func marks(for id: String) -> [ReaderMark] { [] }

  @discardableResult
  public func addMark(_ id: String, selection: ReaderSelection, note: String? = nil) throws -> ReaderMark {
    throw ReaderError.missing
  }

  public func editMark(_ mark: ReaderMark, note: String?) throws { throw ReaderError.missing }
  public func deleteMark(_ mark: ReaderMark) throws { throw ReaderError.missing }
}

extension ReaderSession {
  public func go(mark: ReaderMark) {}
}
