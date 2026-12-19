import Foundation

// 伺服器照收照存，回來的欄位不一定照約定。這裡只管一件事：看不懂就當作沒有，絕不當掉。
extension KeyedDecodingContainer {
  func maybe<T: Decodable>(_ type: T.Type, _ key: Key) -> T? {
    (try? decodeIfPresent(type, forKey: key)) ?? nil
  }
  // 整數。帶小數的捨去；大到加一會爆的當作看不懂。
  func whole(_ key: Key) -> Int64? {
    if let n = maybe(Int64.self, key) { return n.magnitude < 1 << 62 ? n : nil }
    return maybe(Double.self, key).flatMap(Int64.init(whole:))
  }
  func count(_ key: Key) -> Int? { whole(key).flatMap { $0 >= 0 ? Int($0) : nil } }
  // 沒有或空值是 nil；有東西卻看不懂就丟錯。
  func given(_ key: Key) throws -> Int? {
    guard contains(key), try !decodeNil(forKey: key) else { return nil }
    guard let n = whole(key) else {
      throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "不是看得懂的整數")
    }
    return Int(n)
  }
  // 秒數、比例。超出範圍的數字之後換成整數會當掉。
  func seconds(_ key: Key) -> Double? { maybe(Double.self, key).flatMap { (0..<1e9).contains($0) ? $0 : nil } }
  func share(_ key: Key) -> Double? {
    maybe(Double.self, key).flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
  }
}
extension Int64 {
  init?(whole value: Double) {
    guard value.isFinite, value.magnitude < 0x1p62 else { return nil }
    self.init(value.rounded(.down))
  }
}

// 一串東西，一個一個解。解不開的只記代號，不影響別的。
struct Rows<T: Decodable>: Decodable {
  private struct One: Decodable {
    struct Key: Decodable { let id: String }
    let value: T?, id: String?
    init(from decoder: Decoder) throws {
      value = try? T(from: decoder)
      id = value == nil ? (try? Key(from: decoder))?.id : nil
    }
  }
  let good: [T]
  let bad: [String?]  // nil＝連代號都沒有
  init(from decoder: Decoder) throws {
    let all = try decoder.singleValueContainer().decode([One].self)
    good = all.compactMap(\.value)
    bad = all.filter { $0.value == nil }.map(\.id)
  }
}
