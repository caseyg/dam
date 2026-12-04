import XCTest

@testable import PlatformKit

final class AvatarCharacterTests: XCTestCase {
    /// The values the api-server's `avatarCharacter` gives for the same input.
    func testHashMatchesTheServer() {
        XCTAssertEqual(AvatarCharacter(chosen: nil, owner: "user-1", name: "Ops"), .spark)
        XCTAssertEqual(AvatarCharacter(chosen: nil, owner: "", name: "Coding Agent"), .roller)
        XCTAssertEqual(AvatarCharacter(chosen: nil, owner: "abc", name: "R\u{e9}sum\u{e9} \u{1F916}"), .shield)
        XCTAssertEqual(AvatarCharacter(chosen: "lens", owner: "user-1", name: "Ops"), .lens)
        XCTAssertEqual(AvatarCharacter(chosen: "unknown", owner: "user-1", name: "Ops"), .spark)
    }

    func testOwnerIsTheTokenSubject() {
        let payload = Data(#"{"sub":"user-1","aud":"x"}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
        XCTAssertEqual(AvatarCharacter.owner(fromAccessToken: "h.\(payload).s"), "user-1")
        XCTAssertNil(AvatarCharacter.owner(fromAccessToken: "opaque"))
    }
}
