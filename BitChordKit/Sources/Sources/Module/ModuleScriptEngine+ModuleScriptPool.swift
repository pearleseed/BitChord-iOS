import BitChordCore
import Foundation
import JavaScriptCore

/// Up to ``maxModules`` modules' engines, up to ``enginesPerModule`` each.
///
/// Why a module gets several interpreters: one engine is strictly one call at a time, and a
/// module's own HTTP fetches hold it for their whole duration (7.7 s measured on Android), so
/// concurrent downloads would queue behind each other on the one slow module. The pool grows lazily:
/// an uncontended module costs exactly one engine. LRU-capped so a whole index stays resident — a
/// cap below the index size evicts engines the same search is still using.
actor ModuleScriptPool {
    static let maxModules = 12
    static let enginesPerModule = 3

    private struct Pool {
        let jsCode: String
        let fetchBase: String
        var free: [ModuleScriptEngine] = []
        var started = 0
        var waiters: [CheckedContinuation<ModuleScriptEngine?, Never>] = []
    }

    let session: URLSession
    private var pools: [String: Pool] = [:]
    private var order: [String] = []

    init(session: URLSession) {
        self.session = session
    }

    func isLoaded(_ moduleId: String) -> Bool { pools[moduleId] != nil }

    /// Evaluates `jsCode` into a first engine for `moduleId`, evicting the least recently used
    /// module past the cap. A module already loaded is a hit.
    func load(_ moduleId: String, jsCode: String, fetchBase: String) async throws {
        if pools[moduleId] != nil {
            touch(moduleId)
            SourcesLog.d("ModuleScriptPool.load(\(moduleId)) — ENGINE CACHE HIT")
            return
        }
        let session = session
        let engine = try await Task.detached {
            try ModuleScriptEngine(jsCode: jsCode, fetchBase: fetchBase, session: session)
        }.value
        if pools[moduleId] != nil { return }
        while pools.count >= Self.maxModules, let oldest = order.first {
            SourcesLog.d("  Evicting LRU module engine: \(oldest)")
            unload(oldest)
        }
        pools[moduleId] = Pool(jsCode: jsCode, fetchBase: fetchBase, free: [engine], started: 1)
        touch(moduleId)
    }

    /// Calls an export on one of the module's engines, exclusively, and gives the engine back on
    /// every path — an engine never returned is a slot the pool can never hand out again.
    func call(_ moduleId: String, function: String, argumentsJSON: String, timeout: TimeInterval = 45) async -> Result<
        String, Error
    > {
        guard pools[moduleId] != nil else { return .failure(ModuleScriptError.notLoaded(moduleId)) }
        touch(moduleId)
        let engine: ModuleScriptEngine
        do {
            guard let acquired = try await acquire(moduleId) else {
                return .failure(ModuleScriptError.notLoaded(moduleId))
            }
            engine = acquired
        } catch {
            return .failure(error)
        }
        let result = await engine.call(function, argumentsJSON: argumentsJSON, timeout: timeout)
        giveBack(engine, to: moduleId)
        return result
    }

    func unload(_ moduleId: String) {
        guard let pool = pools.removeValue(forKey: moduleId) else { return }
        order.removeAll { $0 == moduleId }
        for waiter in pool.waiters { waiter.resume(returning: nil) }
        SourcesLog.d("ModuleScriptPool.unload(\(moduleId))")
    }

    func unloadAll() {
        for id in Array(pools.keys) { unload(id) }
    }

    /// A free engine, a new one while the pool has room (the claim taken before building, released
    /// if building throws), or a wait for whoever holds one.
    private func acquire(_ moduleId: String) async throws -> ModuleScriptEngine? {
        guard var pool = pools[moduleId] else { return nil }
        if let engine = pool.free.popLast() {
            pools[moduleId] = pool
            return engine
        }
        if pool.started < Self.enginesPerModule {
            pool.started += 1
            pools[moduleId] = pool
            let (code, base, session) = (pool.jsCode, pool.fetchBase, session)
            do {
                return try await Task.detached {
                    try ModuleScriptEngine(jsCode: code, fetchBase: base, session: session)
                }.value
            } catch {
                pools[moduleId]?.started -= 1
                throw error
            }
        }
        return await withCheckedContinuation { continuation in
            pools[moduleId]?.waiters.append(continuation)
        }
    }

    private func giveBack(_ engine: ModuleScriptEngine, to moduleId: String) {
        guard var pool = pools[moduleId] else { return }
        if !pool.waiters.isEmpty {
            let waiter = pool.waiters.removeFirst()
            pools[moduleId] = pool
            waiter.resume(returning: engine)
        } else {
            pool.free.append(engine)
            pools[moduleId] = pool
        }
    }

    private func touch(_ moduleId: String) {
        order.removeAll { $0 == moduleId }
        order.append(moduleId)
    }
}
