import Foundation
import Testing

@testable import TandemKit

// 只問准不准，不會真的送出任何東西。
struct WriteGateTests {
  private func allowed(_ address: String, on: Bool = true, debug: Bool) -> Bool {
    let url = URL(string: address)!
    let env = TandemEnvironment(baseURL: url, root: FileManager.default.temporaryDirectory, allowsWrites: on)
    return Transport.mayWrite(env, to: url, debug: debug)
  }

  @Test(arguments: [true, false]) func switchedOffNeverWrites(debug: Bool) {
    for address in ["http://127.0.0.1:1/api/marks", "https://reader.example/api/marks"] {
      #expect(!allowed(address, on: false, debug: debug))
    }
  }
  @Test(arguments: [true, false]) func thisMachineMayWrite(debug: Bool) {
    for host in ["localhost", "127.0.0.1", "[::1]"] { #expect(allowed("http://\(host):1/api/marks", debug: debug)) }
  }
  @Test func debugNeverWritesOutside() {
    for address in ["https://reader.example/api/marks", "http://reader.example/api/marks", "https://localhost.example/api/marks"] {
      #expect(!allowed(address, debug: true))
    }
  }
  @Test func releaseWritesOutsideOnlyOverHTTPS() {
    #expect(allowed("https://reader.example/api/marks", debug: false))
    #expect(!allowed("http://reader.example/api/marks", debug: false))
    #expect(!allowed("http://192.168.0.2/api/marks", debug: false))
  }
  // 沒有特別指定時，要跟著這次的編法走
  @Test func defaultFollowsTheBuild() {
    let url = URL(string: "https://reader.example/api/marks")!
    let env = TandemEnvironment(baseURL: url, root: FileManager.default.temporaryDirectory, allowsWrites: true)
    #if DEBUG
      #expect(!Transport.mayWrite(env, to: url))
    #else
      #expect(Transport.mayWrite(env, to: url))
    #endif
  }
}
