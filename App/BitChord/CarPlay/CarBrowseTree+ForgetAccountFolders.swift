import BitChordCore
import Foundation
import InnerTube

extension CarLibrary {

    func cancelInFlight() {
        cacheGeneration &+= 1
        for task in backgroundRefreshTasks.values { task.cancel() }
        backgroundRefreshTasks.removeAll()
        refreshing.removeAll()
    }

    /// Signing out (or in as someone else) drops what was cached for the account.
    func forgetAccountFolders() {
        cancelInFlight()
        recentsCache = nil
        quickPicksCache = nil
        likedCache = nil
        playlistsCache = nil
        searchCache = []
        songCache = [:]
    }

    @discardableResult
    func dropAccountFoldersIfAccountChanged() -> Bool {
        let key = source.accountKey
        guard key != cachedAccountKey else { return false }
        cachedAccountKey = key
        forgetAccountFolders()
        return true
    }

    func refreshInBackground(_ id: String, _ fetch: @escaping @MainActor (CarLibrary) async -> Bool) {
        guard refreshing.insert(id).inserted else { return }
        backgroundRefreshTasks[id]?.cancel()
        let generation = cacheGeneration
        let expectedAccountKey = source.accountKey
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.cacheGeneration == generation {
                    self.refreshing.remove(id)
                    self.backgroundRefreshTasks.removeValue(forKey: id)
                }
            }
            guard !Task.isCancelled, self.cacheGeneration == generation, self.source.accountKey == expectedAccountKey
            else { return }
            let fresh = await fetch(self)
            guard !Task.isCancelled, self.cacheGeneration == generation, self.source.accountKey == expectedAccountKey,
                fresh
            else { return }
            self.onFolderRefreshed?(id)
        }
        backgroundRefreshTasks[id] = task
    }
}
