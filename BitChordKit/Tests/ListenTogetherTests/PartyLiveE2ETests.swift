// These live end-to-end tests launch local servers with Process, which only exists on the
// Mac host; on the iOS Simulator they compile out (they could never start a server there).
#if os(macOS)
    import BitChordCore
    import Foundation
    import XCTest
    @testable import ListenTogether

    /// Live end-to-end party against the real Go server: host + guest create and join by code,
    /// and play / pause / seek / skip / queue changes propagate, clocks sync, and kick and
    /// host-only control work.
    ///
    /// Needs the prebuilt server binary, named by `BITCHORD_PARTY_SERVER`, and explicit opt-in:
    /// `BITCHORD_LIVE_TESTS=1 BITCHORD_PARTY_SERVER=<path> scripts/kit-test.sh --filter ListenTogetherTests`.
    final class PartyLiveE2ETests: XCTestCase {
        private var server: Process?
        private var baseUrl = ""

        override func setUp() async throws {
            try await super.setUp()
            guard ProcessInfo.processInfo.environment["BITCHORD_LIVE_TESTS"] == "1" else {
                throw XCTSkip("Live party test: set BITCHORD_LIVE_TESTS=1 to run.")
            }
            guard let binary = ProcessInfo.processInfo.environment["BITCHORD_PARTY_SERVER"] else {
                throw XCTSkip("Live party test: set BITCHORD_PARTY_SERVER to the server binary's path to run.")
            }
            guard FileManager.default.isExecutableFile(atPath: binary) else {
                throw XCTSkip("Live party test: no server binary at \(binary).")
            }
            let port = try Self.freePort()
            baseUrl = "http://127.0.0.1:\(port)"
            let process = Process()
            process.executableURL = URL(fileURLWithPath: binary)
            process.environment = ["PORT": "\(port)"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            server = process
            // Wait for the health check, through cold start.
            let healthy = await Self.poll(timeoutSeconds: 20) {
                await Self.isHealthy(self.baseUrl)
            }
            XCTAssertTrue(healthy, "Party server did not come up on \(self.baseUrl)")
        }

        override func tearDown() async throws {
            server?.terminate()
            server = nil
            try await super.tearDown()
        }

        func testHostAndGuestStayInSync() async throws {
            let host = try await Self.makeClient()
            let guest = try await Self.makeClient()
            let hostIdentity = PartyIdentity(
                userId: "test-host", deviceId: UUID().uuidString, displayName: "Host")
            let guestIdentity = PartyIdentity(
                userId: "test-guest", deviceId: UUID().uuidString, displayName: "Guest")

            // Create + join by code.
            let code = try await host.createParty(
                on: baseUrl, as: hostIdentity, nickname: "Host", maxMembers: 5)
            XCTAssertTrue(PartyCode.isValid(PartyCode.normalize(code)))
            let liveResult1 = await host.waitUntil(timeoutSeconds: 10) { $0.connection == .live }
            XCTAssertTrue(liveResult1)
            let liveResult2 = await host.waitUntil(timeoutSeconds: 10) { $0.clockSynced }
            XCTAssertTrue(liveResult2)

            let preview = await guest.previewParty(code: code, server: baseUrl)
            if case .success(let point) = preview {
                XCTAssertEqual(1, point.memberCount)
                XCTAssertFalse(point.isFull)
            } else {
                XCTFail("preview failed")
            }
            _ = try await guest.joinParty(on: baseUrl, code: code, as: guestIdentity, nickname: "Guest")
            let liveResult3 = await guest.waitUntil(timeoutSeconds: 10) { $0.connection == .live }
            XCTAssertTrue(liveResult3)
            let liveResult4 = await guest.waitUntil(timeoutSeconds: 10) { $0.clockSynced }
            XCTAssertTrue(liveResult4)
            let liveResult5 = await guest.waitUntil(timeoutSeconds: 10) {
                $0.members.count == 2
            }
            XCTAssertTrue(liveResult5)

            // Queue + track propagate.
            let tracks = [
                PartyTrack(videoId: "live-a", title: "A", artist: "Art", durationMs: 200_000),
                PartyTrack(videoId: "live-b", title: "B", artist: "Art", durationMs: 200_000),
                PartyTrack(videoId: "live-c", title: "C", artist: "Art", durationMs: 200_000)
            ]
            await host.setQueue(tracks, index: 0)
            await host.setTrack(tracks[0], positionMs: 0, isPlaying: true)
            let liveResult6 = await guest.waitUntil(timeoutSeconds: 10) {
                $0.queue.items.map(\.videoId) == ["live-a", "live-b", "live-c"]
            }
            XCTAssertTrue(liveResult6)
            let liveResult7 = await guest.waitUntil(timeoutSeconds: 10) {
                $0.playback.track?.videoId == "live-a" && $0.playback.isPlaying
            }
            XCTAssertTrue(liveResult7)

            // Pause / play / seek propagate.
            await host.pause(at: 5_000)
            let liveResult8 = await guest.waitUntil(timeoutSeconds: 10) {
                !$0.playback.isPlaying && $0.playback.positionMs == 5_000
            }
            XCTAssertTrue(liveResult8)
            await host.play(at: 5_000)
            let liveResult9 = await guest.waitUntil(timeoutSeconds: 10) { $0.playback.isPlaying }
            XCTAssertTrue(liveResult9)
            await host.seek(to: 60_000)
            let liveResult10 = await guest.waitUntil(timeoutSeconds: 10) {
                $0.playback.positionMs == 60_000
            }
            XCTAssertTrue(liveResult10)

            // Skip propagates.
            await host.next()
            let liveResult11 = await guest.waitUntil(timeoutSeconds: 10) {
                $0.playback.track?.videoId == "live-b"
            }
            XCTAssertTrue(liveResult11)

            // Both clocks measured: positions agree within the drift limit.
            let liveResult12 = await host.waitUntil(timeoutSeconds: 10) { $0.clockSynced }
            XCTAssertTrue(liveResult12)
            let hostPos = await host.partyPositionMs()
            let guestPos = await guest.partyPositionMs()
            XCTAssertNotNil(hostPos)
            XCTAssertNotNil(guestPos)
            XCTAssertLessThan(abs((hostPos ?? 0) - (guestPos ?? 0)), PartyLimits.driftLimitMs)

            // Host-only lock: the guest sees it, and the server refuses their control.
            await host.setHostOnlyControl(true)
            let liveResult13 = await guest.waitUntil(timeoutSeconds: 10) { $0.controlsLocked }
            XCTAssertTrue(liveResult13)
            await guest.seek(to: 10_000)
            let liveResult14 = await guest.waitUntil(timeoutSeconds: 10) {
                ($0.error ?? "").contains("host")
            }
            XCTAssertTrue(liveResult14)
            await host.setHostOnlyControl(false)
            let liveResult15 = await guest.waitUntil(timeoutSeconds: 10) { !$0.controlsLocked }
            XCTAssertTrue(liveResult15)

            // Kick: the guest is told why and leaves; rejoining is refused client-side.
            let guestId = await guest.state.you?.memberId ?? ""
            XCTAssertFalse(guestId.isEmpty)
            await host.kick(memberId: guestId)
            let liveResult16 = await guest.waitUntil(timeoutSeconds: 10) { !$0.inParty }
            XCTAssertTrue(liveResult16)
            let rejoin = await guest.previewParty(code: code, server: baseUrl)
            if case .failure(let error) = rejoin {
                XCTAssertEqual("recently_kicked", error.code)
            } else {
                XCTFail("expected a kicked guest to be refused")
            }

            await host.leaveParty()
            let hostLeft = await host.state.inParty
            XCTAssertFalse(hostLeft)
        }

        // MARK: - Harness

        private static func makeClient() async throws -> PartyClient {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("PartyLive\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let store = PartyServerStore(
                files: JSONFileStore(directory: dir),
                defaultServer: "https://default.example.com", credentials: InMemoryCredentialStore())
            return PartyClient(store: store)
        }

        private static func isHealthy(_ base: String) async -> Bool {
            guard let url = URL(string: "\(base)/healthz") else { return false }
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    return false
                }
                return (String(data: data, encoding: .utf8) ?? "").contains("\"ok\":true")
            } catch {
                return false
            }
        }

        private static func poll(
            timeoutSeconds: Double, intervalMs: UInt64 = 200, _ check: () async -> Bool
        ) async -> Bool {
            let deadline = Date().addingTimeInterval(timeoutSeconds)
            while Date() < deadline {
                if await check() { return true }
                try? await Task.sleep(nanoseconds: intervalMs * 1_000_000)
            }
            return await check()
        }

        private static func freePort() throws -> Int {
            // Bind port 0 and read back what the kernel assigned, then release it. A tiny
            // TOCTOU race with another process grabbing it first is acceptable in tests.
            let descriptor = socket(AF_INET, SOCK_STREAM, 0)
            guard descriptor >= 0 else { throw NSError(domain: "party-live", code: 1) }
            defer { close(descriptor) }
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = 0
            addr.sin_addr.s_addr = INADDR_ANY
            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bound == 0 else { throw NSError(domain: "party-live", code: 2) }
            var out = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let named = withUnsafeMutablePointer(to: &out) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    getsockname(descriptor, $0, &len)
                }
            }
            guard named == 0 else { throw NSError(domain: "party-live", code: 3) }
            return Int(CFSwapInt16BigToHost(out.sin_port))
        }
    }
#endif
