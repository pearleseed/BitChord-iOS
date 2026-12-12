import BitChordCore
import Foundation
import JavaScriptCore

extension ModuleScriptEngine {

    /// Calls `functionName` on the module's exports with `arguments` (JSON-encodable values) and
    /// returns its answer as a JSON string — a string answer verbatim, anything else stringified, a
    /// thrown error as `{"error": "…"}`, as Android did.
    func call(_ functionName: String, argumentsJSON: String, timeout: TimeInterval) async -> Result<String, Error> {
        let kind = context.evaluateScript("typeof __spine_mod[\(Self.jsString(functionName))]")?.toString()
        guard kind == "function" else {
            return .failure(ModuleScriptError.missingExport(functionName))
        }

        let gate = ResumeOnce<Result<String, Error>>()
        let timer = Task {
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            gate.resume(with: .failure(ModuleScriptError.timedOut(functionName)))
        }
        defer { timer.cancel() }
        return await withCheckedContinuation { continuation in
            gate.install(continuation)
            let resolved: @convention(block) (JSValue?) -> Void = { value in
                gate.resume(with: .success(value?.toString() ?? "null"))
            }
            let rejected: @convention(block) (JSValue?) -> Void = { value in
                gate.resume(with: .failure(ModuleScriptError.engine(value?.toString() ?? "rejected")))
            }
            let invoke = context.objectForKeyedSubscript("__spine_invoke")
            let promise = invoke?.call(withArguments: [functionName, argumentsJSON])
            if let failure = lastError.take() {
                gate.resume(with: .failure(ModuleScriptError.engine(failure)))
                return
            }
            _ = promise?.invokeMethod(
                "then",
                withArguments: [
                    JSValue(object: resolved, in: context) as Any,
                    JSValue(object: rejected, in: context) as Any
                ])
        }
    }

    // MARK: Bindings

    static func bindConsole(_ context: JSContext) {
        let console = JSValue(newObjectIn: context)
        func line(_ prefix: String, _ log: @escaping (String) -> Void) -> @convention(block) () -> Void {
            return {
                let parts = (JSContext.currentArguments() as? [JSValue] ?? []).map { $0.toString() ?? "null" }
                log("\(prefix)\(parts.joined(separator: " "))")
            }
        }
        console?.setObject(line("[JS] ", { SourcesLog.d($0) }), forKeyedSubscript: "log" as NSString)
        console?.setObject(line("[JS-INFO] ", { SourcesLog.d($0) }), forKeyedSubscript: "info" as NSString)
        console?.setObject(line("[JS-WARN] ", { SourcesLog.w($0) }), forKeyedSubscript: "warn" as NSString)
        console?.setObject(line("[JS-ERR] ", { SourcesLog.e($0) }), forKeyedSubscript: "error" as NSString)
        context.setObject(console, forKeyedSubscript: "console" as NSString)
    }

    /// `__spine.fetch(url, method, headersJson, body)` → Promise of `{"status","ok","body"}` JSON,
    /// and `__spine.setTimeout(_, ms)` → Promise resolved after `ms`. The web-shaped `fetch()` and
    /// `setTimeout()` in ``webShims`` sit on top, as on Android.
    static func bindNative(_ context: JSContext, fetchBase: String, session: URLSession) {
        let native = JSValue(newObjectIn: context)
        let fetch: @convention(block) (JSValue?, JSValue?, JSValue?, JSValue?) -> JSValue? = {
            url, method, headers, body in
            guard let context = JSContext.current() else { return nil }
            let rawURL = url.flatMap { $0.isUndefined || $0.isNull ? nil : $0.toString() } ?? ""
            let methodName = method.flatMap { $0.isUndefined || $0.isNull ? nil : $0.toString() } ?? "GET"
            let headersJSON = headers.flatMap { $0.isUndefined || $0.isNull ? nil : $0.toString() } ?? "{}"
            let bodyText = body.flatMap { $0.isUndefined || $0.isNull ? nil : $0.toString() }
            return JSValue(newPromiseIn: context) { resolve, reject in
                guard !rawURL.isEmpty else {
                    reject?.call(withArguments: [
                        JSValue(newErrorFromMessage: "fetch requires a URL", in: context) as Any
                    ])
                    return
                }
                let target = resolveURL(rawURL, base: fetchBase)
                Task {
                    do {
                        let (status, text) = try await perform(
                            target, method: methodName, headersJSON: headersJSON, body: bodyText, session: session)
                        let payload: [String: Any] = [
                            "status": status, "ok": (200...299).contains(status), "body": text
                        ]
                        let json = String(repairingUTF8: try JSONSerialization.data(withJSONObject: payload))
                        resolve?.call(withArguments: [json])
                    } catch {
                        reject?.call(withArguments: [
                            JSValue(newErrorFromMessage: error.localizedDescription, in: context) as Any
                        ])
                    }
                }
            }
        }
        let sleep: @convention(block) (JSValue?, JSValue?) -> JSValue? = { _, milliseconds in
            guard let context = JSContext.current() else { return nil }
            let delay = max(0, milliseconds?.toDouble() ?? 0)
            return JSValue(newPromiseIn: context) { resolve, _ in
                // A delay past a day fires at once, as a browser's does past its own cap. The delay
                // is the module's own number: sleeping it out would hold the context for a day, and
                // one past about 1.8e13 ms overflowed UInt64 nanoseconds, which traps.
                let nanoseconds = delay.isFinite && delay <= 86_400_000 ? UInt64(delay * 1_000_000) : 0
                Task {
                    try? await Task.sleep(nanoseconds: nanoseconds)
                    resolve?.call(withArguments: ["0"])
                }
            }
        }
        native?.setObject(fetch, forKeyedSubscript: "fetch" as NSString)
        native?.setObject(sleep, forKeyedSubscript: "setTimeout" as NSString)
        context.setObject(native, forKeyedSubscript: "__spine" as NSString)
    }

    private static func perform(
        _ url: String,
        method: String,
        headersJSON: String,
        body: String?,
        session: URLSession
    ) async throws -> (Int, String) {
        guard let target = URL(string: url), let scheme = target.scheme?.lowercased(),
            scheme == "http" || scheme == "https"
        else {
            throw URLError(.unsupportedURL)
        }
        SourcesLog.d("  → fetch \(method) \(ModuleManager.redact(url))")
        var request = URLRequest(url: target)
        request.httpMethod = method.uppercased()
        request.timeoutInterval = 20
        var hasUserAgent = false
        var hasContentType = false
        if let headers = (try? JSONSerialization.jsonObject(with: Data(headersJSON.utf8))) as? [String: Any] {
            for (name, value) in headers {
                request.setValue("\(value)", forHTTPHeaderField: name)
                if name.lowercased() == "user-agent" { hasUserAgent = true }
                if name.lowercased() == "content-type" { hasContentType = true }
            }
        }
        if !hasUserAgent { request.setValue(BitChordHTTP.UserAgent.chromeDesktop, forHTTPHeaderField: "User-Agent") }
        if ["POST", "PUT"].contains(request.httpMethod ?? "") {
            request.httpBody = Data((body ?? "").utf8)
            if !hasContentType {
                request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            }
        }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        let text = String(repairingUTF8: data)
        SourcesLog.d("    HTTP \(status) (\(data.count) bytes)")
        return (status, text)
    }

    /// A module fetch URL made absolute against the directory its script was downloaded from.
    static func resolveURL(_ url: String, base: String) -> String {
        if url.hasPrefix("http://") || url.hasPrefix("https://") || base.isEmpty { return url }
        if url.hasPrefix("/") {
            let scheme = base.before("://")
            let host = base.components(separatedBy: "://").dropFirst().first?.before("/") ?? ""
            return "\(scheme)://\(host)\(url)"
        }
        return "\(base)/\(url)"
    }

    // MARK: Source preprocessing

    /// Strips ES-module `export` keywords so the code runs inside the CommonJS-style wrapper, and
    /// unwraps the template-literal format some indexes publish (`export const x = \`…JS…\``).
    static func preprocess(_ jsCode: String) -> String {
        let code = jsCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if let match = Pattern(#"^export\s+const\s+\w+\s*=\s*`"#).firstMatch(in: code),
            let range = Range(match.range, in: code)
        {
            var index = range.upperBound
            while index < code.endIndex {
                if code[index] == "\\" {
                    index = code.index(after: index)
                    if index < code.endIndex { index = code.index(after: index) }
                    continue
                }
                if code[index] == "`" {
                    return String(code[range.upperBound..<index]).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                index = code.index(after: index)
            }
            SourcesLog.w("  Template literal not closed, falling through to regex preprocess")
        }
        var result = code
        result = Pattern(#"\bexport\s+default\s+(?=function|class|const|let|var|async)"#).replacing(
            in: result, with: "")
        result = Pattern(#"\bexport\s+(const|let|var|function|class|async)\b"#).replacing(in: result, with: "$1")
        result = Pattern(#"\bexport\s*\{[^}]*\}\s*;?"#).replacing(in: result, with: "")
        return result
    }

    private static func jsString(_ text: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [text])) ?? Data("[\"\"]".utf8)
        return String(String(repairingUTF8: data).dropFirst().dropLast())
    }
}

enum ModuleScriptError: LocalizedError {
    case engine(String)
    case missingExport(String)
    case notLoaded(String)
    case timedOut(String)

    var errorDescription: String? {
        switch self {
        case .engine(let detail): return detail
        case .missingExport(let name): return "\(name) is not a function on this module"
        case .notLoaded(let id): return "Module \(id) is not loaded"
        case .timedOut(let name): return "\(name) did not answer in time"
        }
    }
}

/// A value behind a lock.
final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

extension LockedBox {
    /// The current value, replaced with nil.
    func take<Wrapped>() -> Wrapped? where Value == Wrapped? {
        lock.withLock {
            let current = stored
            stored = nil
            return current
        }
    }
}
