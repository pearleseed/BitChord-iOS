import BitChordCore
import Foundation
import InnerTube

extension CarLibrary {

    /// Signing out (or in as someone else) drops what was cached for the account.
    func forgetAccountFolders() {
        likedCache = nil
        playlistsCache = nil
    }

    func dropAccountFoldersIfAccountChanged() {
        let key = source.accountKey
        guard key != cachedAccountKey else { return }
        cachedAccountKey = key
        forgetAccountFolders()
    }

    func refreshInBackground(_ id: String, _ fetch: @escaping @MainActor (CarLibrary) async -> Bool) {
        guard refreshing.insert(id).inserted else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let fresh = await fetch(self)
            self.refreshing.remove(id)
            if fresh { self.onFolderRefreshed?(id) }
        }
    }
}
