import Testing

@testable import ListenTogether

/// Party codes: the server's `codes` package contract, mirrored on the client so junk is
/// refused before a round trip.
@Suite("Party Code")
struct PartyCodeTests {
    @Test("Random codes always satisfy server alphabet and length")
    func randomCodesAreValid() {
        for _ in 0..<50 {
            #expect(PartyCode.isValid(PartyCode.makeRandom()))
        }
    }

    @Test(
        "Alphabet validation accepts valid codes and rejects ambiguous or malformed ones",
        arguments: [
            ("A1B2C3", true),
            ("012345", true),
            ("ABCIL0", false),
            ("ABCO12", false),
            ("ABC12", false),
            ("ABC1234", false),
            ("abc123", false)
        ]
    )
    func validatesAlphabetOnly(code: String, valid: Bool) {
        #expect(PartyCode.isValid(code) == valid)
    }

    @Test(
        "Normalization uppercases, strips punctuation, and maps ambiguous letters",
        arguments: [
            ("a1b2c3", "A1B2C3"),
            ("A IL C3O", "A11C30"),
            ("abc-123", "ABC123"),
            ("  abc123  ", "ABC123")
        ]
    )
    func normalize(input: String, expected: String) {
        #expect(PartyCode.normalize(input) == expected)
    }

    @Test(
        "cleanInviteCode uppercases without ambiguous remapping and rejects invalid lengths",
        arguments: [
            ("abc123", "ABC123" as String?),
            ("abc12", nil),
            ("abc1234", nil),
            ("ab!@#12", nil)
        ]
    )
    func cleanInviteCode(input: String, expected: String?) {
        #expect(PartyCode.cleanInviteCode(input) == expected)
    }
}
