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
  // 僅本機保存，原始字位屬於哪一版。未核對前不允許跳到舊字位。
  var alignmentSource: String?
  public var unresolved: Bool { alignmentSource != nil || ch < 0 || start < 0 || end <= start }
}
extension ReaderMark {
  // 沒有位置的當作找不到位置；位置看不懂的整條算解不開。
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    item = try c.decode(String.self, forKey: .item)
    ch = try c.given(.ch) ?? -1
    start = try c.given(.start) ?? -1
    end = try c.given(.end) ?? -1
    quote = c.maybe(String.self, .quote) ?? ""
    note = c.maybe(String.self, .note)
    color = c.maybe(String.self, .color) ?? "line"
    alignmentSource = c.maybe(String.self, .alignmentSource)
    updated = c.whole(.updated) ?? 0
  }
}

public enum SelectionAction: Sendable { case highlight, note }
