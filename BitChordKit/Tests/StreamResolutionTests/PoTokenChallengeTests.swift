import XCTest

@testable import StreamResolution

/// BotGuard wire formats (Android's `JavaScriptUtil.kt`), against a recorded `Create` answer.
final class PoTokenChallengeTests: XCTestCase {
    /// The recorded answer is the scrambled shape: `[null, "<base64, each byte - 97>"]`.
    func testRecordedCreateResponseDescramblesIntoAChallenge() throws {
        let challenge = try PoTokenChallenge.parseChallengeData(StreamFixture.data("botguard_create.json"))
        XCTAssertFalse((challenge["messageId"] as? String ?? "").isEmpty)
        XCTAssertFalse((challenge["program"] as? String ?? "").isEmpty)
        XCTAssertFalse((challenge["globalName"] as? String ?? "").isEmpty)
        XCTAssertFalse((challenge["interpreterHash"] as? String ?? "").isEmpty)
        XCTAssertNotNil(challenge["clientExperimentsStateBlob"] as? String)
        let interpreter = try XCTUnwrap(challenge["interpreterJavascript"] as? [String: Any])
        let script = try XCTUnwrap(interpreter["privateDoNotAccessOrElseSafeScriptWrappedValue"] as? String)
        XCTAssertGreaterThan(script.count, 1000, "the VM's interpreter JavaScript is inline")
        // JSON-serialisable, because that is how it reaches the page.
        XCTAssertTrue(JSONSerialization.isValidJSONObject(challenge))
    }

    func testPlainChallengeShapeIsAcceptedToo() throws {
        let plain = #"[["msg",["safe-script"],null,"hash","program","globalVm",null,"blob"]]"#
        let challenge = try PoTokenChallenge.parseChallengeData(Data(plain.utf8))
        XCTAssertEqual(challenge["messageId"] as? String, "msg")
        XCTAssertEqual(challenge["globalName"] as? String, "globalVm")
        let interpreter = try XCTUnwrap(challenge["interpreterJavascript"] as? [String: Any])
        XCTAssertEqual(interpreter["privateDoNotAccessOrElseSafeScriptWrappedValue"] as? String, "safe-script")
        XCTAssertTrue(interpreter["privateDoNotAccessOrElseTrustedResourceUrlWrappedValue"] is NSNull)
    }

    func testTruncatedChallengeIsAnError() {
        XCTAssertThrowsError(try PoTokenChallenge.parseChallengeData(Data(#"[["only","three","fields"]]"#.utf8)))
        XCTAssertThrowsError(try PoTokenChallenge.parseChallengeData(Data(#"{"not":"an array"}"#.utf8)))
    }

    func testIntegrityTokenAndLifetimeParse() throws {
        let raw = #"["AQID_-8.", 43200, 1, "x"]"#
        let (token, lifetime) = try PoTokenChallenge.parseIntegrityTokenData(Data(raw.utf8))
        XCTAssertEqual(token, [1, 2, 3, 255, 239])
        XCTAssertEqual(lifetime, 43200)
        XCTAssertThrowsError(try PoTokenChallenge.parseIntegrityTokenData(Data("[]".utf8)))
    }

    /// YouTube's variant: `-`/`_` alphabet, `.` padding; padding may also be missing.
    func testYouTubeBase64Decodes() throws {
        XCTAssertEqual(try PoTokenChallenge.base64Bytes("_-8."), [255, 239])
        XCTAssertEqual(try PoTokenChallenge.base64Bytes("_-8"), [255, 239])
        XCTAssertEqual(try PoTokenChallenge.base64Bytes("YWJj"), Array("abc".utf8))
        XCTAssertThrowsError(try PoTokenChallenge.base64Bytes("!!!"))
    }

    /// `Uint8Array` bytes back into the web-safe form with padding kept, as Android's `u8ToBase64`.
    func testMintedBytesBecomeWebSafeBase64() {
        XCTAssertEqual(PoTokenChallenge.tokenString(Array("abc".utf8)), "YWJj")
        XCTAssertEqual(PoTokenChallenge.tokenString([251, 255, 191]), "-_-_")
        XCTAssertEqual(PoTokenChallenge.tokenString([255]), "_w==")
        XCTAssertEqual(PoTokenChallenge.identifierBytes("dQw4w9WgXcQ"), Array("dQw4w9WgXcQ".utf8))
    }

    /// Only a syntax error in our own page means the engine is unusable for the session.
    func testJavaScriptErrorsClassifyLikeAndroid() {
        XCTAssertEqual(
            StreamPoTokenError.fromJavaScriptError("SyntaxError: Unexpected token"),
            .badWebView("SyntaxError: Unexpected token"))
        XCTAssertEqual(
            StreamPoTokenError.fromJavaScriptError("TypeError: x is undefined"), .failed("TypeError: x is undefined"))
    }

    /// The page is the Android asset, unchanged.
    func testEmbeddedPageDefinesTheThreeEntryPoints() {
        for name in ["function runBotGuard(", "async function createPoTokenMinter(", "async function obtainPoToken("] {
            XCTAssertTrue(PoTokenPage.html.contains(name), name)
        }
        XCTAssertTrue(PoTokenPage.html.hasPrefix("<!DOCTYPE html>"))
    }

    /// The timeout has to answer at its deadline even when the work ignores cancellation, as a web
    /// view's JavaScript call does. It used to wait for the work, so an 8 s budget lasted as long
    /// as the web view took, and forever when the call never came back.
    func testTimeoutHelperGivesUp() async {
        let hungCall = Latch()
        // Ends the hung call much later, so a regression fails this test instead of hanging it.
        let backstop = Task {
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            hungCall.open()
        }
        do {
            _ = try await withStreamTimeout(0.1) {
                await hungCall.wait()
                return 1
            }
            XCTFail("expected a timeout")
        } catch {
            XCTAssertTrue(error is StreamTimeoutError)
        }
        XCTAssertFalse(hungCall.isOpen, "the timeout must answer while the call it gave up on is still hung")
        hungCall.open()
        backstop.cancel()
        let quick = try? await withStreamTimeout(5) { 42 }
        XCTAssertEqual(quick, 42)
    }

    /// Cancelling the waiting task answers at once with `CancellationError`, whether the cancel
    /// lands while the work hangs or before the wait has stored its continuation, and does not
    /// wait for work that ignores cancellation.
    func testCancellingTheWaiterThrowsCancellationAtOnce() async {
        for cancelBeforeItStarts in [false, true] {
            let hungCall = Latch()
            let backstop = Task {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                hungCall.open()
            }
            let started = ContinuousClock.now
            let waiter = Task {
                try await withStreamTimeout(30) {
                    await hungCall.wait()
                    return 1
                }
            }
            if !cancelBeforeItStarts { try? await Task.sleep(nanoseconds: 100_000_000) }
            waiter.cancel()
            do {
                _ = try await waiter.value
                XCTFail("expected a cancellation")
            } catch {
                XCTAssertTrue(error is CancellationError, "\(error)")
            }
            XCTAssertLessThan(started.duration(to: .now), .seconds(5), "the cancel waited for the hung call")
            XCTAssertFalse(hungCall.isOpen)
            hungCall.open()
            backstop.cancel()
        }
    }
}

/// Work that ignores cancellation and finishes only when opened.
private final class Latch: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    var isOpen: Bool { lock.withLock { opened } }

    func wait() async {
        await withCheckedContinuation { continuation in
            let openAlready = lock.withLock { () -> Bool in
                if !opened { waiters.append(continuation) }
                return opened
            }
            if openAlready { continuation.resume() }
        }
    }

    func open() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            opened = true
            defer { waiters = [] }
            return waiters
        }
        for waiter in waiting { waiter.resume() }
    }
}

/// The signed-in session's headers (Android's `sapisidFrom` / `sapisidHash`).
final class StreamAuthSessionTests: XCTestCase {
    func testSAPISIDIsFoundUnderAnyOfItsThreeNamesInOrder() {
        XCTAssertEqual(StreamAuthSession(cookie: "A=1; SAPISID=plain; __Secure-3PAPISID=third").sapisid, "plain")
        XCTAssertEqual(StreamAuthSession(cookie: "__Secure-1PAPISID=first; __Secure-3PAPISID=third").sapisid, "third")
        XCTAssertEqual(StreamAuthSession(cookie: "__Secure-1PAPISID=first").sapisid, "first")
        XCTAssertNil(StreamAuthSession(cookie: "SID=x; HSID=y").sapisid)
        XCTAssertNil(StreamAuthSession(cookie: "SAPISID=").sapisid, "an empty value signs nothing")
    }

    /// `SAPISIDHASH <ts>_<sha1("<ts> <sapisid> <origin>")>`.
    func testAuthorizationIsTheOriginScopedSHA1() {
        let session = StreamAuthSession(cookie: "SAPISID=abc123")
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(
            session.authorization(origin: "https://music.youtube.com", now: now),
            "SAPISIDHASH 1700000000_\(Self.sha1Hex("1700000000 abc123 https://music.youtube.com"))"
        )
        XCTAssertNil(StreamAuthSession(cookie: "SID=x").authorization(origin: "https://music.youtube.com"))
    }

    func testHeadersNameTheAccountAndTheBrandChannel() {
        let session = StreamAuthSession(cookie: "SAPISID=abc", authUser: "2", pageId: "1234")
        let headers = session.headers(origin: "https://music.youtube.com", now: Date(timeIntervalSince1970: 1))
        XCTAssertEqual(headers["Cookie"], "SAPISID=abc")
        XCTAssertEqual(headers["X-Goog-AuthUser"], "2")
        XCTAssertEqual(headers["X-Goog-PageId"], "1234")
        XCTAssertTrue(headers["Authorization"]?.hasPrefix("SAPISIDHASH 1_") == true)
        XCTAssertNil(StreamAuthSession(cookie: "SAPISID=abc").headers(origin: "o")["X-Goog-PageId"])
    }

    func testReferenceSHA1MatchesTheStandardVector() {
        XCTAssertEqual(Self.sha1Hex("abc"), "a9993e364706816aba3e25717850c26c9cd0d89d")
    }

    private static func sha1Hex(_ text: String) -> String { SHA1Reference.hex(Array(text.utf8)) }
}

/// A tiny reference SHA-1 so the SAPISIDHASH test does not check CryptoKit against itself.
enum SHA1Reference {
    static func hex(_ message: [UInt8]) -> String {
        var h0Value: UInt32 = 0x6745_2301
        var h1Value: UInt32 = 0xEFCD_AB89
        var h2Value: UInt32 = 0x98BA_DCFE
        var h3Value: UInt32 = 0x1032_5476
        var h4Value: UInt32 = 0xC3D2_E1F0
        var data = message
        let bitLength = UInt64(message.count) * 8
        data.append(0x80)
        while data.count % 64 != 56 { data.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) {
            data.append(UInt8(truncatingIfNeeded: bitLength >> UInt64(shift)))
        }
        for chunk in stride(from: 0, to: data.count, by: 64) {
            var width = [UInt32](repeating: 0, count: 80)
            for index in 0..<16 {
                width[index] = data[chunk + index * 4..<chunk + index * 4 + 4].reduce(0) { $0 << 8 | UInt32($1) }
            }
            for index in 16..<80 {
                let horizontal = width[index - 3] ^ width[index - 8] ^ width[index - 14] ^ width[index - 16]
                width[index] = horizontal << 1 | horizontal >> 31
            }
            var first = h0Value
            var second = h1Value
            var component = h2Value
            var decimal = h3Value
            var element = h4Value
            for index in 0..<80 {
                let (fraction, key): (UInt32, UInt32)
                switch index {
                case 0..<20: (fraction, key) = ((second & component) | (~second & decimal), 0x5A82_7999)
                case 20..<40: (fraction, key) = (second ^ component ^ decimal, 0x6ED9_EBA1)
                case 40..<60:
                    (fraction, key) = ((second & component) | (second & decimal) | (component & decimal), 0x8F1B_BCDC)
                default: (fraction, key) = (second ^ component ^ decimal, 0xCA62_C1D6)
                }
                let temp = (first << 5 | first >> 27) &+ fraction &+ element &+ key &+ width[index]
                element = decimal
                decimal = component
                component = second << 30 | second >> 2
                second = first
                first = temp
            }
            h0Value = h0Value &+ first
            h1Value = h1Value &+ second
            h2Value = h2Value &+ component
            h3Value = h3Value &+ decimal
            h4Value = h4Value &+ element
        }
        return [h0Value, h1Value, h2Value, h3Value, h4Value].map { String(format: "%08x", $0) }.joined()
    }
}
