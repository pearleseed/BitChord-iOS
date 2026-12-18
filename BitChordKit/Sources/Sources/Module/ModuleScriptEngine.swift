import BitChordCore
import Foundation
import JavaScriptCore

// Ports data/sources/module/QuickJsExecutor.kt with JavaScriptCore in place of QuickJS (PORTING §4).
//
// Differences from Android, all deliberate:
// - Arguments reach the module as real JS values. Android spliced them into source text
//   (`"\"$query\""`), so a query containing a quote broke the call.
// - QuickJS's `evaluate` drained the job queue synchronously; JSC resolves promises
//   asynchronously, so a call attaches `then` handlers and resumes a Swift continuation.
// - A module written as ES exports (`export async function searchTracks`) has its top-level
//   functions picked up when it never assigns `module.exports`. Android's wrapper returned `{}` for
//   those; this is a strict superset.
// - Each source's manager owns its own engine pool, rather than one process-wide pool that any
//   source's edit could empty.

/// One JavaScript interpreter with a module's script evaluated into it. Used by one caller at a
/// time (see ``ModuleScriptPool``): a call parks state in the VM between its start and its answer,
/// and modules keep session state in top-level variables that must survive from search to stream.
///
/// SAFETY: `JSContext` access is serialized onto `jsQueue`; `lastError` uses `LockedBox`.
final class ModuleScriptEngine: @unchecked Sendable {
    let context: JSContext
    let jsQueue: DispatchQueue
    let lastError = LockedBox<String?>(nil)

    /// Evaluates the polyfills and `jsCode`; throws when the module's own initialisation throws.
    init(jsCode: String, fetchBase: String, session: URLSession) throws {
        let queue = DispatchQueue(label: "com.music.bitchord.sources.js")
        self.jsQueue = queue
        var created: JSContext?
        var initFailure: Error?
        let errorBox = LockedBox<String?>(nil)
        queue.sync {
            guard let context = JSContext(virtualMachine: JSVirtualMachine()) else {
                initFailure = ModuleScriptError.engine("could not create a JavaScript context")
                return
            }
            context.exceptionHandler = { _, exception in
                errorBox.value = exception?.toString()
            }
            Self.bindConsole(context)
            Self.bindNative(context, jsQueue: queue, fetchBase: fetchBase, session: session)
            context.evaluateScript(Self.webShims)
            context.evaluateScript(Self.polyfills)
            if let failure = errorBox.take() {
                initFailure = ModuleScriptError.engine("polyfills failed: \(failure)")
                return
            }
            let code = Self.preprocess(jsCode)
            context.evaluateScript(Self.moduleBootstrapScript(code: code))
            if let failure = errorBox.take() {
                initFailure = ModuleScriptError.engine("Module init error: \(failure)")
                return
            }
            if let initError = context.objectForKeyedSubscript("__spine_iife_error"), !initError.isNull,
                !initError.isUndefined
            {
                initFailure = ModuleScriptError.engine("Module init error: \(initError.toString() ?? "unknown")")
                return
            }
            let keys = context.evaluateScript("Object.keys(__spine_mod).join(', ')")?.toString() ?? ""
            SourcesLog.d("  Module exports: [\(keys)]")
            created = context
        }
        if let initFailure { throw initFailure }
        guard let created else { throw ModuleScriptError.engine("could not create a JavaScript context") }
        self.context = created
        let sharedError = lastError
        jsQueue.sync {
            created.exceptionHandler = { _, exception in
                sharedError.value = exception?.toString()
            }
        }
    }

    private static func moduleBootstrapScript(code: String) -> String {
        """
        var __spine_iife_error = null;
        var __spine_mod = (function() {
            try {
                var module = { exports: {} };
                var exports = module.exports;
                var self = {};
                \(code)
                ;
                if (module.exports && (module.exports.searchTracks || module.exports.getTrackStreamUrl)) {
                    return module.exports;
                }
                var found = {};
                if (typeof searchTracks === 'function') found.searchTracks = searchTracks;
                if (typeof getTrackStreamUrl === 'function') found.getTrackStreamUrl = getTrackStreamUrl;
                return found;
            } catch (e) {
                __spine_iife_error = e && e.message ? e.message : String(e);
                return {};
            }
        })();
        """
    }

    // MARK: Scripts

    /// The web-shaped surface over the native bindings, and the call trampoline.
    static let webShims = """
        var fetch = async function(url, options) {
            var method = 'GET';
            var headers = '{}';
            var body = null;
            if (options) {
                method = options.method || 'GET';
                if (options.headers) {
                    if (typeof options.headers === 'string') {
                        headers = options.headers;
                    } else {
                        try { headers = JSON.stringify(options.headers); } catch (e) { headers = '{}'; }
                    }
                }
                if (options.body !== undefined && options.body !== null) {
                    body = typeof options.body === 'string' ? options.body : JSON.stringify(options.body);
                }
                if (options.signal && options.signal.aborted) {
                    throw new Error('Aborted');
                }
            }
            var raw = JSON.parse(await __spine.fetch(String(url), method, headers, body));
            var respBody = raw.body;
            return {
                ok: raw.ok,
                status: raw.status,
                statusText: raw.ok ? 'OK' : 'Error',
                json: function() { try { return JSON.parse(respBody); } catch (e) { throw new Error('Invalid\
         JSON: ' + respBody.substring(0, 200)); } },
                text: function() { return respBody; },
                arrayBuffer: function() { throw new Error('Not implemented'); },
                clone: function() { return this; },
                headers: { get: function(k) { return null; } }
            };
        };
        var setTimeout = async function(fn, ms) {
            await __spine.setTimeout(null, ms || 0);
            if (typeof fn === 'function') fn();
            return 0;
        };
        var clearTimeout = function(id) {};
        var __spine_invoke = async function(name, argsJson) {
            var fn = __spine_mod[name];
            if (!fn) { return JSON.stringify({ error: name + ' not found' }); }
            try {
                var r = await fn.apply(__spine_mod, JSON.parse(argsJson));
                return typeof r === 'string' ? r : JSON.stringify(r);
            } catch (e) {
                return JSON.stringify({ error: e && e.message ? e.message : String(e) });
            }
        };
        """

    /// The same polyfills Android evaluated into QuickJS; JavaScriptCore already has most of them,
    /// and each is guarded.
    private static let polyfills = #"""
        if (typeof AbortController === 'undefined') {
            var AbortController = function() { this.signal = { aborted: false }; };
            AbortController.prototype.abort = function() { this.signal.aborted = true; };
        }
        if (typeof Promise.any !== 'function') {
            Promise.any = function(promises) {
                return new Promise(function(resolve, reject) {
                    var errors = [];
                    var remaining = promises.length;
                    if (remaining === 0) { reject(new Error('All promises were rejected')); return; }
                    promises.forEach(function(p, i) {
                        Promise.resolve(p).then(resolve, function(e) {
                            errors[i] = e;
                            remaining--;
                            if (remaining === 0) reject(new Error('All promises were rejected'));
                        });
                    });
                });
            };
        }
        if (typeof Promise.allSettled !== 'function') {
            Promise.allSettled = function(promises) {
                return Promise.all(promises.map(function(p) {
                    return Promise.resolve(p).then(
                        function(value) { return { status: 'fulfilled', value: value }; },
                        function(reason) { return { status: 'rejected', reason: reason }; }
                    );
                }));
            };
        }
        if (typeof atob === 'undefined') {
            var atob = function(input) {
                var chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=';
                var str = String(input).replace(/=+$/, '');
                var output = '';
                for (var bc = 0, bs, buffer, idx = 0; buffer = str.charAt(idx++); ~buffer && (bs = bc % 4 ? bs *\#
         64 + buffer : buffer, bc++ % 4) ? output += String.fromCharCode(255 & bs >> (-2 * bc & 6)) : 0) {
                    buffer = chars.indexOf(buffer);
                }
                return output;
            };
        }
        if (typeof btoa === 'undefined') {
            var btoa = function(input) {
                var chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=';
                var str = String(input), output = '';
                for (var block, charCode, idx = 0, map = chars; str.charAt(idx | 0) || (map = '=', idx % 1);\#
         output += map.charAt(63 & block >> 8 - idx % 1 * 8)) {
                    charCode = str.charCodeAt(idx += 3/4);
                    block = block << 8 | charCode;
                }
                return output;
            };
        }
        if (typeof URL === 'undefined') {
            var URL = function(url, base) {
                this.href = url;
                try {
                    var a = url.replace(/^[^:]+:/, 'http:');
                    var match = a.match(/^\/\/([^/]+)(\/.*)?$/);
                    if (match) {
                        this.hostname = match[1];
                        this.pathname = match[2] || '/';
                    } else {
                        var m2 = a.match(/^https?:\/\/([^/]+)(\/.*)?$/);
                        if (m2) { this.hostname = m2[1]; this.pathname = m2[2] || '/'; }
                    }
                } catch (e) {}
            };
        }
        """#

}
