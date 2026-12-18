import BitChordCore
import BitChordTestSupport
import Foundation
import Testing

@testable import Sources

@Suite("Module Transport Security")
struct ModuleSecurityTests {
    @Test("ModuleManager refuses cleartext HTTP index and script downloads")
    func moduleManagerRejectsCleartextHTTP() async {
        let stub = URLProtocolStub()
        let manager = ModuleManager(session: stub.makeSession())
        let indexResult = await manager.fetchIndex("http://modules.example.com/index.json")
        if case .success = indexResult {
            Issue.record("Expected fetchIndex to reject http:// URL")
        }
        let module = SpineModule(
            id: "echo", name: "Echo", download: "http://modules.example.com/echo.js", tags: [])
        let loadResult = await manager.loadModule(module, indexBase: "https://modules.example.com")
        if case .success = loadResult {
            Issue.record("Expected loadModule to reject http:// script URL")
        }
        #expect(stub.requests.isEmpty)
    }

    @Test("ModuleScriptEngine fetch blocks HTTP and SSRF destinations and enforces 10 MB cap")
    func scriptFetchBlocksSSRFAndOversizedResponses() async throws {
        let stub = URLProtocolStub()
        stub.register(host: "api.example.com") { _ in
            URLProtocolStub.Response(
                statusCode: 200,
                headers: ["Content-Type": "application/json", "Content-Length": "\(11 * 1024 * 1024)"],
                body: Data())
        }
        let script = """
            async function searchTracks(url) {
                try {
                    const r = await fetch(url);
                    return { ok: true, status: r.status };
                } catch (e) {
                    return { ok: false, error: String(e) };
                }
            }
            module.exports = { searchTracks: searchTracks };
            """
        let engine = try ModuleScriptEngine(
            jsCode: script, fetchBase: "https://api.example.com", session: stub.makeSession())

        let blockedURLs = [
            "http://api.example.com/v1/search",
            "https://127.0.0.1/admin",
            "https://localhost/admin",
            "https://169.254.169.254/latest/meta-data/",
            "https://10.0.0.1/internal",
            "https://[::1]/admin"
        ]
        for target in blockedURLs {
            let result = await engine.call("searchTracks", argumentsJSON: "[\"\(target)\"]", timeout: 5)
            guard case .success(let json) = result,
                let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
            else {
                Issue.record("Unexpected engine failure for \(target): \(result)")
                continue
            }
            #expect(object["ok"] as? Bool == false, "Expected blocked fetch for \(target)")
        }
        #expect(stub.requests.isEmpty)

        let hugeResult = await engine.call(
            "searchTracks", argumentsJSON: "[\"https://api.example.com/huge\"]", timeout: 5)
        guard case .success(let hugeJSON) = hugeResult,
            let hugeObject = try JSONSerialization.jsonObject(with: Data(hugeJSON.utf8)) as? [String: Any]
        else {
            Issue.record("Expected JS catch payload for oversized response")
            return
        }
        #expect(hugeObject["ok"] as? Bool == false)
    }

    @Test("ModuleScriptPool retires timed-out engines without reusing them or wedging waiters")
    func scriptPoolRetiresTimedOutEngines() async throws {
        let script = """
            var counter = 0;
            async function searchTracks(mode) {
                counter += 1;
                if (mode === "hang") {
                    return await new Promise(() => {});
                }
                return { counter: counter };
            }
            module.exports = { searchTracks: searchTracks };
            """
        let pool = ModuleScriptPool(session: URLProtocolStub().makeSession())
        try await pool.load("mod-timeout", jsCode: script, fetchBase: "https://api.example.com")

        // Exhaust all 3 engine slots with hung calls so a 4th caller enters `waiters`.
        await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<ModuleScriptPool.enginesPerModule {
                group.addTask {
                    let res = await pool.call(
                        "mod-timeout", function: "searchTracks", argumentsJSON: "[\"hang\"]", timeout: 0.08)
                    if case .failure(let error) = res,
                        case ModuleScriptError.timedOut = error
                    {
                        return true
                    }
                    return false
                }
            }
            for _ in 0..<8 { await Task.yield() }
            group.addTask {
                let res = await pool.call(
                    "mod-timeout", function: "searchTracks", argumentsJSON: "[\"ok\"]", timeout: 2.0)
                guard case .success(let json) = res,
                    let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
                else { return false }
                // Fresh replacement engine starts at counter == 1.
                return obj["counter"] as? Int == 1
            }
            var allSucceeded = true
            for await passed in group {
                allSucceeded = allSucceeded && passed
            }
            #expect(allSucceeded)
        }
    }
}
