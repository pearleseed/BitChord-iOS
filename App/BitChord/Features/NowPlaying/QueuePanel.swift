import BitChordCore
import PlaybackQueue
import SwiftUI

/// The live queue, in the player itself (ports ui/player/PlayerQueue.kt's InlineQueue).
///
/// What's playing, then each section in running order — what the listener queued ("Next in
/// queue", with Clear), the album or playlist ("Next from …"), and AutoPlay's suggestions under
/// their own heading. Tap a row to jump to it, drag it by its handle to reorder it within its own
/// section — a drag never leaves its section, and the playing row doesn't move — tap its ✕ to
/// remove it. (Android drew the lifted row itself over a LazyColumn; a List's own reordering is
/// the native equivalent, and it is started from the same handle.) While a Listen Together host holds the controls
/// the queue
/// is there to be looked at, not worked.
///
/// Drawn in white over the player's backdrop, and scrolls back to the top on a track change.
struct QueuePanel: View {
    @Environment(\.prefersReducedMotion) private var reduceMotion
    @Environment(PlayerController.self) private var player
    @Environment(AppModel.self) private var appModel: AppModel?
    @State private var hasScrolledOnce = false
    @State private var selection = QueueSelectionState()

    var body: some View {
        let sections = player.sections
        let showHistory = player.settings.showQueueHistory
        let locked = player.controlsLocked
        let allRows = QueueSelection.orderedRows(in: sections)
        let selectedRows = selection.orderedRows(in: sections)
        let allOccurrenceIDs = allRows.map(QueueSelection.occurrenceID(for:))
        let hasBottomOverlay = selection.isSelecting || (player.queueUndo != nil && !locked)
        let queueSaveRevision = appModel?.collectionsStore.queueSaveRevision ?? 0

        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if selection.isSelecting {
                    Text(verbatim: "\(selectedRows.count) \(tr(.selected))")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("queue.selectedCount")
                    Spacer()
                    if !allRows.isEmpty, selectedRows.count < allRows.count {
                        QueueHeaderButton(title: tr(.selectAll), identifier: "queue.selectAll") {
                            Haptics.shared.play(.select)
                            selection.selectAll(in: sections)
                        }
                    }
                    QueueHeaderButton(title: tr(.done), identifier: "queue.done") {
                        Haptics.shared.play(.tap)
                        selection.done()
                    }
                } else {
                    Text(tr(.queue))
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if !allRows.isEmpty {
                        QueueHeaderButton(title: tr(.select), identifier: "queue.select") {
                            Haptics.shared.play(.select)
                            selection.enter()
                        }
                    }
                    if sections.canClearUserQueue {
                        ClearQueueButton(locked: locked, font: .headline) { clear() }
                    }
                }
            }
            ScrollViewReader { proxy in
                List {
                    // Each heading is the first row of its section, never a Section header: a
                    // plain List pins its headers to the top while their rows scroll on under
                    // them, and Android's headings are ordinary LazyColumn items that scroll
                    // away with the list.
                    if !sections.history.isEmpty {
                        Section {
                            QueueHeading(title: tr(.previouslyPlayed)) {
                                if !selection.isSelecting {
                                    ClearQueueButton(
                                        locked: locked, font: .subheadline.weight(.semibold),
                                        identifier: "queue.clearHistory"
                                    ) {
                                        Haptics.shared.play(.toggleOff)
                                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                                            _ = player.clearPlayedHistory()
                                        }
                                    }
                                    .accessibilityLabel(Text(verbatim: "\(tr(.clear)) \(tr(.previouslyPlayed))"))
                                }
                            }
                            .padding(.top, 12)
                            .padding(.bottom, 6)
                            .queueHeadingRow()
                            ForEach(sections.history) { row in
                                QueueRowView(
                                    row: row, isCurrent: false, locked: locked, draggable: false,
                                    selecting: selection.isSelecting, selected: selection.isSelected(row),
                                    onJump: { jump(row) }, onRemove: { remove(row) },
                                    onToggleSelect: { toggleSelection(row) }
                                )
                                .moveDisabled(true)
                            }
                        }
                    }
                    if let now = sections.nowPlaying {
                        Section {
                            QueueHeading(title: tr(.nowPlaying))
                                .padding(.top, 12)
                                .padding(.bottom, 6)
                                .queueHeadingRow()
                                .id(QueueListAnchor.top)
                            QueueRowView(
                                row: now, isCurrent: true, locked: locked,
                                selecting: selection.isSelecting, selected: selection.isSelected(now),
                                onJump: { jump(now) }, onRemove: { remove(now) },
                                onToggleSelect: { toggleSelection(now) }
                            )
                            .moveDisabled(true)
                        }
                    }
                    if !sections.user.isEmpty {
                        Section {
                            QueueHeading(title: tr(.nextInQueue)) {
                                if !selection.isSelecting {
                                    ClearQueueButton(locked: locked, font: .subheadline.weight(.semibold)) { clear() }
                                }
                            }
                            .padding(.top, 16)
                            .padding(.bottom, 6)
                            .queueHeadingRow()
                            rows(sections.user, section: .user, locked: locked)
                        }
                    }
                    if !sections.context.isEmpty {
                        Section {
                            QueueHeading(title: sections.contextTitle.map({ tr(.nextFrom($0)) }) ?? tr(.queue))
                                .padding(.top, 16)
                                .padding(.bottom, 6)
                                .queueHeadingRow()
                            rows(sections.context, section: .context, locked: locked)
                        }
                    }
                    if sections.showsAutoplaySection(autoplayEnabled: player.isAutoplayEnabled) {
                        Section {
                            AutoplayHeading(hasTracks: !sections.autoplay.isEmpty)
                                .queueHeadingRow()
                            rows(sections.autoplay, section: .autoplay, locked: locked)
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                // Rows size themselves (a track row is 56pt tall, a heading shorter), as
                // LazyColumn items do.
                .environment(\.defaultMinListRowHeight, 0)
                .listSectionSpacing(0)
                .contentMargins(.bottom, hasBottomOverlay ? 76 : 0, for: .scrollContent)
                .modifier(QueueListEdgeModifier())
                .onAppear {
                    if !hasScrolledOnce {
                        proxy.scrollTo(QueueListAnchor.top, anchor: .top)
                        hasScrolledOnce = true
                    }
                }
                .onChange(of: player.currentIndex) { scrollToTop(proxy) }
                .onChange(of: showHistory) { scrollToTop(proxy) }
            }
            .overlay(alignment: .bottom) {
                if selection.isSelecting {
                    QueueSelectionBar(
                        saveEnabled: !selectedRows.isEmpty,
                        onCancel: {
                            Haptics.shared.play(.tap)
                            selection.cancel()
                        },
                        onSave: {
                            Haptics.shared.play(.select)
                            saveSelectedToPlaylist(selectedRows)
                        }
                    )
                    .padding(.bottom, 8)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                } else if let undo = player.queueUndo, !locked {
                    QueueUndoBar(token: undo, onUndo: { undoEdit() }, onDismiss: { dismissUndo() })
                        .padding(.bottom, 8)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                        .task(id: undo.id) {
                            try? await Task.sleep(for: .seconds(6))
                            guard !Task.isCancelled, player.queueUndo?.id == undo.id else { return }
                            dismissUndo()
                        }
                }
            }
            .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.28), value: player.queueUndo?.id)
            .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.28), value: selection.isSelecting)
        }
        .onChange(of: allOccurrenceIDs) { _, _ in
            selection.reconcile(with: player.sections)
        }
        .onChange(of: queueSaveRevision) { _, _ in
            if selection.isSelecting { selection.done() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nowPlaying.queuePanel")
    }

    private func scrollToTop(_ proxy: ScrollViewProxy) {
        let animate = hasScrolledOnce && !reduceMotion
        withAnimation(animate ? .easeOut(duration: 0.25) : nil) {
            proxy.scrollTo(QueueListAnchor.top, anchor: .top)
        }
        hasScrolledOnce = true
    }

    @ViewBuilder
    private func rows(_ rows: [QueueRow], section: QueueSection, locked: Bool) -> some View {
        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
            QueueRowView(
                row: row, isCurrent: false, locked: locked,
                selecting: selection.isSelecting, selected: selection.isSelected(row),
                onJump: { jump(row) }, onRemove: { remove(row) }, onToggleSelect: { toggleSelection(row) }
            )
            .moveDisabled(locked || selection.isSelecting)
            .prefetchingCovers(after: index, in: rows) { [$0.song.thumbnailUrl] }
        }
        .onMove { offsets, destination in
            guard !selection.isSelecting else { return }
            move(in: rows, offsets: offsets, destination: destination)
        }
    }

    // MARK: Actions

    private func toggleSelection(_ row: QueueRow) {
        Haptics.shared.play(.select)
        selection.toggle(row)
    }

    private func saveSelectedToPlaylist(_ selectedRows: [QueueRow]) {
        guard !selectedRows.isEmpty else { return }
        appModel?.router.present(.queuePlaylistPicker(selectedRows.map(\.song)))
    }

    private func jump(_ row: QueueRow) {
        Haptics.shared.play(.tap)
        player.jump(to: row.timelineIndex)
    }

    private func remove(_ row: QueueRow) {
        Haptics.shared.play(.tap)
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { _ = player.remove(at: row.timelineIndex) }
    }

    private func clear() {
        Haptics.shared.play(.toggleOff)
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { _ = player.clearQueue() }
    }

    private func undoEdit() {
        Haptics.shared.play(.tap)
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { _ = player.undoQueueEdit() }
    }

    private func dismissUndo() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { player.dismissQueueUndo() }
    }

    private func move(in rows: [QueueRow], offsets: IndexSet, destination: Int) {
        guard
            let (from, targetValue) = QueuePanelMove.timelineMove(
                rows: rows.map(\.timelineIndex), offsets: offsets, destination: destination)
        else { return }
        Haptics.shared.play(.select)
        player.move(from: from, to: targetValue)
    }
}

private enum QueueListAnchor: Hashable {
    case top
}

/// SwiftUI's `onMove` in a section's terms, as the one queue move PlaybackQueue takes.
enum QueuePanelMove {
    /// The timeline move for dragging the row at `offsets` (one row) of a section whose rows sit at
    /// `rows` in the timeline to `destination` ("insert before this position" in the section, as
    /// `onMove` reports it). Nil for a no-op.
    static func timelineMove(rows: [Int], offsets: IndexSet, destination: Int) -> (from: Int, to: Int)? {
        guard offsets.count == 1, let source = offsets.first, rows.indices.contains(source) else { return nil }
        // "Insert before `destination`" counts the moving row itself when it lies above.
        let target = destination > source ? destination - 1 : destination
        let clamped = min(max(target, 0), rows.count - 1)
        guard clamped != source else { return nil }
        return (rows[source], rows[clamped])
    }
}

// MARK: - Rows

private struct QueueRowView: View {
    let row: QueueRow
    let isCurrent: Bool
    let locked: Bool
    var draggable: Bool = true
    var selecting: Bool = false
    var selected: Bool = false
    let onJump: () -> Void
    let onRemove: () -> Void
    var onToggleSelect: () -> Void = {}
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        HStack(spacing: 12) {
            if selecting {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3.weight(.regular))
                    .foregroundStyle(
                        selected
                            ? Color.accentColor
                            : .white.opacity(AppTheme.foregroundOpacity(0.45, contrast: colorSchemeContrast))
                    )
                    .frame(width: 24)
                    .accessibilityHidden(true)
            } else if !isCurrent && !locked && draggable {
                // The handle says the row can be moved; the List's reorder drag starts on a
                // long press anywhere on the row, the handle included.
                Image(systemName: "line.3.horizontal")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(AppTheme.foregroundOpacity(0.4, contrast: colorSchemeContrast)))
                    .frame(width: 20)
                    .padding(.leading, -4)
                    .accessibilityHidden(true)
            }
            // Clipped to its 44pt square as Android's AsyncImage is: ArtworkImage lays out at the
            // filled image's own aspect ratio, so wide (video) art otherwise spills over the title.
            ArtworkImage(song: row.song, pixels: ArtworkSize.row, cornerRadius: 6)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                ExplicitSongTitle(
                    song: row.song, font: .body.weight(.semibold), color: .white.opacity(isCurrent ? 1 : 0.92))
                Text(row.song.artist)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(AppTheme.foregroundOpacity(0.55, contrast: colorSchemeContrast)))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if isCurrent {
                Image(systemName: "waveform")
                    .font(.subheadline)
                    .foregroundStyle(.white)
                    .accessibilityLabel(tr(.nowPlaying))
            }
            if !locked && !selecting {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.55))
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(tr(.removeFromQueue))
            }
        }
        .contentShape(Rectangle())
        // Disabled rather than ignored while the host holds the queue.
        .onTapGesture {
            if selecting {
                onToggleSelect()
            } else if !locked {
                onJump()
            }
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selecting && selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction {
            if selecting {
                onToggleSelect()
            } else if !locked {
                onJump()
            }
        }
        .accessibilityAction(named: Text(tr(.removeFromQueue))) {
            if !locked && !selecting { onRemove() }
        }
        .accessibilityHint(selecting || isCurrent || locked ? "" : tr(.dragToReorder))
        .accessibilityIdentifier(isCurrent ? "queue.nowPlaying" : "queue.row")
    }
}

private struct QueueHeading<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack {
            Text(title)
                .font(.headline)
                .foregroundStyle(.white.opacity(0.75))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            trailing
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension QueueHeading where Trailing == EmptyView {
    init(title: String) {
        self.init(title: title) { EmptyView() }
    }
}

struct AutoplayHeading: View {
    let hasTracks: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            // Scaled into its box, as Android's 18dp vector is (the path is 17.8 of its 24-unit
            // viewport): a symbol set by font alone drew wider than the box, and the row, which has
            // no leading inset, cut it off.
            Image(systemName: AppSymbol.infinity)
                .resizable()
                .fontWeight(.semibold)
                .scaledToFit()
                .frame(width: 13.5)
                .foregroundStyle(.white.opacity(0.75))
                .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(tr(.autoplay))
                    .font(.headline)
                    .foregroundStyle(.white)
                Text(hasTracks ? tr(.autoplayQueueDescription) : tr(.autoplayEmptyDescription))
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 14)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct ClearQueueButton: View {
    let locked: Bool
    var font: Font = .headline
    var identifier = "queue.clear"
    let action: () -> Void

    var body: some View {
        Button(tr(.clear), action: action)
            .font(font)
            .foregroundStyle(.white.opacity(locked ? 0.25 : 0.75))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .contentShape(Capsule())
            .buttonStyle(.plain)
            .disabled(locked)
            .accessibilityIdentifier(identifier)
    }
}

private struct QueueHeaderButton: View {
    let title: String
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(title, action: action)
            .font(.headline)
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .contentShape(Capsule())
            .buttonStyle(.plain)
            .accessibilityIdentifier(identifier)
    }
}

private struct QueueSelectionBar: View {
    let saveEnabled: Bool
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onCancel) {
                HStack(spacing: 6) {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.semibold))
                    Text(tr(.cancel))
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                }
                .foregroundStyle(.white.opacity(0.9))
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.white.opacity(0.12), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("queue.cancelSelection")

            Button(action: onSave) {
                HStack(spacing: 8) {
                    Image(systemName: AppSymbol.playlistAdd)
                        .font(.subheadline.weight(.semibold))
                    Text(tr(.saveToPlaylist))
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                }
                .foregroundStyle(
                    Color(red: 0x12 / 255, green: 0x12 / 255, blue: 0x12 / 255).opacity(saveEnabled ? 1 : 0.45)
                )
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color.white.opacity(saveEnabled ? 1 : 0.35), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!saveEnabled)
            .accessibilityIdentifier("queue.saveToPlaylist")
        }
        .padding(8)
        .modifier(QueueOverlayBarSurface())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("queue.selectionBar")
    }
}

private struct QueueListEdgeModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.adaptiveScrollEdgeEffect(.vertical)
        } else {
            content.mask(FadingEdges())
        }
    }
}

private struct QueueOverlayBarSurface: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        let base =
            content
            .modifier(
                ControlSurface(
                    shape: Capsule(), legacy: .ultraThinMaterial, interactive: true, glassStyle: .clear,
                    clearBackdropOpacity: 0.22
                )
            )
            .environment(\.colorScheme, .dark)
        if #available(iOS 26.0, *) {
            base
        } else {
            base
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
        }
    }
}

extension View {
    /// A section heading as an ordinary list row: full width, no background, no separator,
    /// and not a place a dragged row can be dropped on.
    fileprivate func queueHeadingRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .moveDisabled(true)
    }
}

/// Softens the list where it meets the header and the controls (Android's fadingEdges, 28dp).
private struct FadingEdges: View {
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 28)
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 28)
        }
    }
}

private struct QueueUndoBar: View {
    let token: QueueUndoToken
    let onUndo: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(message)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Button(action: onUndo) {
                Text(tr(.undo))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.black)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.white, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tr(.undo))
            .accessibilityIdentifier("queue.undo")
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.65))
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tr(.close))
            .accessibilityIdentifier("queue.undoDismiss")
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .modifier(QueueOverlayBarSurface())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("queue.undoBar")
    }

    private var message: String {
        switch token.action {
        case .clearUserQueue:
            return tr(.queueUndoClearedQueue)
        case .clearHistory:
            return tr(.queueUndoClearedHistory)
        case .remove:
            if token.entries.count == 1, let song = token.entries.first?.song {
                return tr(.queueUndoRemovedSong(song.title))
            }
            return tr(.queueUndoRemovedCount(token.entries.count))
        }
    }
}
