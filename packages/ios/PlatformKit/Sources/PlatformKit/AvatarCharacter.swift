import Foundation

/// The character an Agent's avatar is drawn as. The names, their order and
/// the hash are the api-server's (`modules/agents/avatar/svg.ts`), so an
/// Agent has the same face here as in the browser.
public enum AvatarCharacter: String, CaseIterable, Sendable {
    case stack, shield, roller, tower, wave, compass, spark, lens

    /// The character picked for the Agent, else one hashed from its owner
    /// and name, as the web UI does for an Agent with none picked.
    public init(chosen: String?, owner: String, name: String) {
        self = chosen.flatMap(AvatarCharacter.init(rawValue:)) ?? Self.hashed("\(owner)\n\(name)")
    }

    /// The characters offered for an Agent: those unlocked, and the one it
    /// shows already. With the unlocked ones unknown, every character.
    public static func offered(unlocked: [AvatarCharacter]?, current: AvatarCharacter) -> [AvatarCharacter] {
        guard let unlocked else { return allCases }
        return allCases.filter { $0 == current || unlocked.contains($0) }
    }

    static func hashed(_ seed: String) -> AvatarCharacter {
        var h: UInt32 = 0x811c_9dc5
        for unit in seed.utf16 {
            h ^= UInt32(unit)
            h = h &* 0x0100_0193
        }
        h ^= h >> 16
        h = h &* 0x045d_9f3b
        h ^= h >> 16
        return allCases[Int(h % UInt32(allCases.count))]
    }

    /// The subject of a signed-in user's access token, which is the owner
    /// the hash is seeded with. Nil for a token that is not a JWT.
    public static func owner(fromAccessToken token: String) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return object["sub"] as? String
    }
}
