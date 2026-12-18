import BitChordCore
import CarPlay
import PlaybackPolicy
import PlaybackQueue
import UIKit

/// Draws ``CarLibrary`` as CarPlay templates and wires the car's Now Playing screen to the player.
///
/// Android Auto shows the root's folders as tabs; the CarPlay counterpart is a tab bar of list
/// templates, one per folder, in the same order. Playlists are a grid on Android Auto; CarPlay's
/// grid template holds at most eight buttons and no artwork captions, so they are an artwork list
/// here (the closest native layout).
@MainActor
final class CarPlayCoordinator: NSObject {
    let library: CarLibrary
    private let player: PlayerController
    private weak var interfaceController: CPInterfaceController?
    /// Open list templates by the folder they show, so a background refresh can redraw them.
    private var openLists: [String: CPListTemplate] = [:]
    /// Song rows on screen, so the playing marker follows the player rather than the moment the
    /// row was drawn.
    private var songRows: [(videoId: String, item: WeakRow<CPListItem>)] = []
    private var trackers: [ChangeTracker] = []
    private var sessionGeneration: UInt64 = 0
    private var listTasks: [String: Task<Void, Never>] = [:]
    private var listTaskTokens: [String: UUID] = [:]
    private var artworkTasks: [UUID: Task<Void, Never>] = [:]
    private let isPinnedToOriginal: (String) -> Bool

    init(
        library: CarLibrary, player: PlayerController,
        isPinnedToOriginal: @escaping (String) -> Bool = { OriginalVersion.shared.isPinned($0) }
    ) {
        self.library = library
        self.player = player
        self.isPinnedToOriginal = isPinnedToOriginal
        super.init()
        library.onFolderRefreshed = { [weak self] id in
            Task { @MainActor [weak self] in self?.reload(id) }
        }
    }

    // MARK: - Connection

    func connect(_ interfaceController: CPInterfaceController) {
        self.interfaceController = interfaceController
        interfaceController.delegate = self
        interfaceController.setRootTemplate(makeRootTemplate(), animated: false, completion: nil)
        startObserving()
    }

    @MainActor
    func startObserving() {
        for tracker in trackers { tracker.cancel() }
        trackers = []
        startNowPlaying()
        trackers.append(
            ChangeTracker.track(
                { [weak self] in self?.player.currentSong?.videoId },
                apply: { [weak self] videoId in
                    self?.markPlaying(videoId)
                }))
        trackers.append(
            ChangeTracker.track(
                { [weak self] in self?.library.source.accountKey },
                initial: false,
                apply: { [weak self] _ in
                    self?.handleAccountChange()
                }))
    }

    @MainActor
    func handleAccountChange() {
        cancelActiveTasks()
        pruneInactiveOpenLists()

        if !library.dropAccountFoldersIfAccountChanged() {
            library.forgetAccountFolders()
        }

        let nestedIds = openLists.keys.filter {
            $0.hasPrefix(CarNodeID.playlistPrefix) || $0.hasPrefix(CarNodeID.browsePrefix)
        }
        for id in nestedIds {
            openLists[id]?.updateSections([])
            openLists.removeValue(forKey: id)
        }
        if !nestedIds.isEmpty {
            interfaceController?.popToRootTemplate(animated: false, completion: nil)
        }

        let accountFolderIds = [
            CarNodeID.quickPicks,
            CarNodeID.recents,
            CarNodeID.playlists,
            CarNodeID.liked
        ]
        for id in accountFolderIds where openLists[id] != nil {
            openLists[id]?.updateSections([])
            reload(id)
        }
    }

    func disconnect() {
        cancelActiveTasks()
        library.cancelInFlight()
        for tracker in trackers { tracker.cancel() }
        trackers = []
        CPNowPlayingTemplate.shared.remove(self)
        openLists = [:]
        songRows = []
        moreLeading = []
        interfaceController?.delegate = nil
        interfaceController = nil
    }

    private func cancelActiveTasks() {
        sessionGeneration &+= 1
        for task in listTasks.values { task.cancel() }
        listTasks.removeAll()
        listTaskTokens.removeAll()
        for task in artworkTasks.values { task.cancel() }
        artworkTasks.removeAll()
        loading.removeAll()
    }

    private func removeOpenList(_ id: String) {
        listTasks[id]?.cancel()
        listTasks.removeValue(forKey: id)
        listTaskTokens.removeValue(forKey: id)
        loading.remove(id)
        openLists.removeValue(forKey: id)
    }

    private func pruneInactiveOpenLists() {
        guard let interfaceController else { return }
        let stack = interfaceController.templates
        guard !stack.isEmpty else { return }
        var active = Set(stack.map(ObjectIdentifier.init))
        for template in stack {
            if let tabBar = template as? CPTabBarTemplate {
                for tab in tabBar.templates {
                    active.insert(ObjectIdentifier(tab))
                }
            }
        }
        pruneOpenLists(activeTemplates: active)
    }

    func pruneOpenLists(activeTemplates: Set<ObjectIdentifier>) {
        let staleIds = openLists.compactMap { id, template in
            activeTemplates.contains(ObjectIdentifier(template)) ? nil : id
        }
        for id in staleIds {
            removeOpenList(id)
        }
    }

    private func handleTemplateDidDisappear(_ aTemplate: CPTemplate) {
        if interfaceController != nil {
            pruneInactiveOpenLists()
        } else if let list = aTemplate as? CPListTemplate {
            let matchingIds = openLists.compactMap { $0.value === list ? $0.key : nil }
            for id in matchingIds {
                removeOpenList(id)
            }
        }
    }

    // MARK: - Browse templates

    /// The tab bar: Quick picks, Recent, Playlists, Liked songs, More. A car that allows fewer tabs
    /// gets the first ones and More, which then lists the rest ahead of Downloads and Local Music.
    func makeRootTemplate(maximumTabCount: Int? = nil) -> CPTabBarTemplate {
        moreLeading = []
        var folders = library.rootFolders
        let maximum = max(2, maximumTabCount ?? CPTabBarTemplate.maximumTabCount)
        var overflow: [CarNode] = []
        if folders.count > maximum {
            overflow = Array(folders[(maximum - 1)..<(folders.count - 1)])
            folders = Array(folders.prefix(maximum - 1)) + [folders[folders.count - 1]]
        }
        let tabs = folders.map { folder -> CPListTemplate in
            if folder.id == CarNodeID.more { moreLeading = overflow }
            let template = makeList(
                for: folder.id, title: folder.title, leading: folder.id == CarNodeID.more ? overflow : [])
            template.tabTitle = folder.title
            template.tabImage = UIImage(systemName: Self.tabSymbol(folder.id))
            return template
        }
        let tabBar = CPTabBarTemplate(templates: tabs)
        tabBar.delegate = self
        return tabBar
    }

    static func tabSymbol(_ id: String) -> String {
        switch id {
        case CarNodeID.quickPicks: return "sparkles"
        case CarNodeID.recents: return "clock"
        case CarNodeID.playlists: return "music.note.list"
        case CarNodeID.liked: return "heart"
        default: return "ellipsis"
        }
    }

    /// A list for one folder, filled in when its rows arrive.
    func makeList(for id: String, title: String, leading: [CarNode] = []) -> CPListTemplate {
        let template = CPListTemplate(title: title, sections: [])
        template.emptyViewTitleVariants = [title]
        template.emptyViewSubtitleVariants = [tr(.autoEmptyOfflineSubtitle)]
        openLists[id] = template
        startListTask(for: id, template: template, leading: leading, title: title)
        return template
    }

    private func reload(_ id: String) {
        guard let template = openLists[id] else { return }
        songRows.removeAll { $0.item.value == nil }
        let leading = id == CarNodeID.more ? moreLeading : []
        startListTask(for: id, template: template, leading: leading, title: template.title ?? "")
    }

    private func startListTask(for id: String, template: CPListTemplate, leading: [CarNode], title: String) {
        listTasks[id]?.cancel()
        loading.insert(id)
        let generation = sessionGeneration
        let expectedAccountKey = library.source.accountKey
        let token = UUID()
        listTaskTokens[id] = token
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.listTaskTokens[id] == token {
                    self.loading.remove(id)
                    self.listTasks.removeValue(forKey: id)
                    self.listTaskTokens.removeValue(forKey: id)
                }
            }
            let nodes = leading + (await self.library.children(of: id))
            guard !Task.isCancelled,
                self.sessionGeneration == generation,
                self.openLists[id] === template,
                self.library.source.accountKey == expectedAccountKey
            else { return }
            template.updateSections([self.section(for: nodes, folderTitle: title, folderId: id)])
        }
        listTasks[id] = task
    }

    /// Android Auto asks for a folder's children every time it is opened; CarPlay keeps a tab's list
    /// alive for the whole drive. So a folder is re-read whenever it comes back on screen (a tab
    /// chosen, a pushed list popped back to): Recents picks up what was just played, a folder that
    /// was empty for want of a network fills in, and signing in on the phone replaces the prompt.
    /// ``CarLibrary``'s caches keep this from costing a fetch each time.
    func refresh(_ template: CPTemplate) {
        guard let list = template as? CPListTemplate,
            let id = openLists.first(where: { $0.value === list })?.key,
            !loading.contains(id)
        else { return }
        reload(id)
    }

    /// Folders whose first load is still under way (their first appearance needn't ask again).
    private var loading: Set<String> = []

    /// The root folders that didn't fit the car's tab bar, listed at the top of More.
    private var moreLeading: [CarNode] = []

    func markPlaying(_ videoId: String?) {
        songRows.removeAll { $0.item.value == nil }
        for row in songRows { row.item.value?.isPlaying = row.videoId == videoId }
    }

    func section(for nodes: [CarNode], folderTitle: String, folderId: String) -> CPListSection {
        let limit = CPListTemplate.maximumItemCount
        return CPListSection(
            items: nodes.prefix(limit).map { listItem(for: $0, folderTitle: folderTitle, folderId: folderId) })
    }

    func listItem(for node: CarNode, folderTitle: String, folderId: String) -> CPListItem {
        switch node {
        case .folder(let id, let title, let subtitle, let artworkURL):
            let item = CPListItem(text: title, detailText: subtitle)
            item.accessoryType = .disclosureIndicator
            loadArtwork(artworkURL.flatMap(URL.init(string:)), into: item)
            item.handler = { [weak self] _, completion in
                guard let self, let interfaceController = self.interfaceController else {
                    completion()
                    return
                }
                interfaceController.pushTemplate(self.makeList(for: id, title: title), animated: true) { _, _ in
                    completion()
                }
            }
            return item
        case .song(let song):
            let item = CPListItem(text: song.title, detailText: song.artist)
            item.isPlaying = player.currentSong?.videoId == song.videoId
            songRows.append((song.videoId, WeakRow(item)))
            loadArtwork(song.artworkURL(at: ArtworkSize.row), into: item)
            item.handler = { [weak self] _, completion in
                self?.play(song, from: folderTitle, folderId: folderId)
                completion()
            }
            return item
        case .info(_, let title, let subtitle):
            let item = CPListItem(text: title, detailText: subtitle)
            item.isEnabled = false
            return item
        }
    }

    /// A choice plays that song, and the queue carries on from it the way AutoPlay does (Android
    /// Auto hands the session one item), then the car shows Now Playing.
    func play(_ song: Song, from folderTitle: String, folderId: String) {
        player.playSong(song, source: QueueSource(title: folderTitle, type: Self.sourceType(folderId), id: folderId))
        guard let interfaceController, interfaceController.topTemplate !== CPNowPlayingTemplate.shared else { return }
        interfaceController.pushTemplate(CPNowPlayingTemplate.shared, animated: true, completion: nil)
    }

    static func sourceType(_ folderId: String) -> PlaybackSourceType {
        switch folderId {
        case CarNodeID.quickPicks: return .home
        case CarNodeID.recents: return .history
        default: return .browse
        }
    }

    private func loadArtwork(_ url: URL?, into item: CPListItem) {
        guard let url else { return }
        let generation = sessionGeneration
        let taskId = UUID()
        let task = Task { @MainActor [weak self, weak item] in
            defer { self?.artworkTasks.removeValue(forKey: taskId) }
            guard let image = await ArtworkImageCache.shared.image(for: url) else { return }
            guard let self, !Task.isCancelled, self.sessionGeneration == generation, let item else { return }
            item.setImage(image)
        }
        artworkTasks[taskId] = task
    }

    // MARK: - Now Playing

    private func startNowPlaying() {
        let template = CPNowPlayingTemplate.shared
        template.remove(self)
        template.isUpNextButtonEnabled = true
        template.isAlbumArtistButtonEnabled = false
        template.add(self)
        trackers.append(
            ChangeTracker.track(
                { [weak self] in self?.nowPlayingButtons() ?? [] },
                apply: { [weak self] buttons in
                    self?.apply(buttons)
                }))
    }

    func nowPlayingButtons() -> [CarNowPlayingButton] {
        let song = player.currentSong
        return CarNowPlayingButton.buttons(
            for: song,
            liked: song.map { player.likeStatus(of: $0) == .like } ?? false,
            shuffle: player.shuffleEnabled,
            isPinnedToOriginal: isPinnedToOriginal
        )
    }

    private func apply(_ buttons: [CarNowPlayingButton]) {
        CPNowPlayingTemplate.shared.updateNowPlayingButtons(buttons.map(makeButton))
    }

    func makeButton(_ button: CarNowPlayingButton) -> CPNowPlayingButton {
        switch button {
        case .shuffle(let enabled):
            // The widget follows through WidgetSnapshotObserver, which watches shuffle.
            let shuffle = CPNowPlayingShuffleButton { [weak self] _ in
                self?.player.toggleShuffle()
            }
            shuffle.isSelected = enabled
            return shuffle
        case .favorite(let liked):
            let control = CPNowPlayingImageButton(image: UIImage(systemName: button.symbol) ?? UIImage()) {
                [weak self] _ in
                _ = self?.player.toggleLike()
            }
            control.isSelected = liked
            control.accessibilityLabel = liked ? tr(.removeFromLiked) : tr(.like)
            return control
        case .radio:
            let control = CPNowPlayingImageButton(image: UIImage(systemName: button.symbol) ?? UIImage()) {
                [weak self] _ in
                guard let self, let song = self.player.currentSong else { return }
                Task { @MainActor in _ = await self.player.startRadio(from: song) }
            }
            control.accessibilityLabel = tr(.startRadio)
            return control
        case .revert:
            let control = CPNowPlayingImageButton(image: UIImage(systemName: button.symbol) ?? UIImage()) {
                [weak self] _ in
                self?.player.revertToOriginal()
            }
            control.accessibilityLabel = tr(.revertToOriginal)
            return control
        }
    }

    /// The queue, as the car's Up Next list; choosing a row jumps there.
    func makeUpNextTemplate() -> CPListTemplate {
        let songs = player.songs
        let current = player.currentIndex
        let window = Self.upNextWindow(count: songs.count, current: current, limit: CPListTemplate.maximumItemCount)
        let items = window.map { index -> CPListItem in
            let song = songs[index]
            let item = CPListItem(text: song.title, detailText: song.artist)
            item.isPlaying = index == current
            loadArtwork(song.artworkURL(at: ArtworkSize.row), into: item)
            item.handler = { [weak self] _, completion in
                _ = self?.player.jump(to: index)
                completion()
            }
            return item
        }
        let template = CPListTemplate(title: tr(.upNext), sections: [CPListSection(items: items)])
        template.emptyViewTitleVariants = [tr(.upNext)]
        template.emptyViewSubtitleVariants = [tr(.autoEmptyRecentsSubtitle)]
        return template
    }

    /// The rows the car can show: a car caps a list (as low as a dozen rows), so a long queue is
    /// windowed to start at the playing song, keeping it and what follows on screen, filled back
    /// with earlier songs near the end of the queue.
    static func upNextWindow(count: Int, current: Int?, limit: Int) -> Range<Int> {
        guard count > 0, limit > 0 else { return 0..<0 }
        guard count > limit else { return 0..<count }
        let start = min(max(current ?? 0, 0), count - limit)
        return start..<(start + limit)
    }
}

extension CarPlayCoordinator: CPTabBarTemplateDelegate, CPInterfaceControllerDelegate {
    nonisolated func tabBarTemplate(_ tabBarTemplate: CPTabBarTemplate, didSelect selectedTemplate: CPTemplate) {
        MainActor.assumeIsolated { refresh(selectedTemplate) }
    }

    nonisolated func templateWillAppear(_ aTemplate: CPTemplate, animated: Bool) {
        MainActor.assumeIsolated { refresh(aTemplate) }
    }

    nonisolated func templateDidDisappear(_ aTemplate: CPTemplate, animated: Bool) {
        MainActor.assumeIsolated { handleTemplateDidDisappear(aTemplate) }
    }
}

/// A reference that doesn't keep a CarPlay row alive after its list is gone.
private struct WeakRow<Object: AnyObject> {
    weak var value: Object?
    init(_ value: Object) { self.value = value }
}

extension CarPlayCoordinator: CPNowPlayingTemplateObserver {
    nonisolated func nowPlayingTemplateUpNextButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        MainActor.assumeIsolated {
            interfaceController?.pushTemplate(makeUpNextTemplate(), animated: true, completion: nil)
        }
    }

    nonisolated func nowPlayingTemplateAlbumArtistButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {}
}
