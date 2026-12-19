import Foundation
import Testing
@testable import TandemKit

@Test func firstSeenDefaultsToAdded() {
    let d = Date(timeIntervalSince1970: 100)
    #expect(LibraryItem(id: "a", kind: .md, title: "t", source: "s", added: d).firstSeen == d)
}
