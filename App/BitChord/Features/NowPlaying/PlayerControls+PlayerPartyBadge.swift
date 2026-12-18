import BitChordCore
import MediaPlayer
import PlaybackPolicy
import SwiftUI

// MARK: - Party badge

/// The three facts about a Listen Together party the player draws.
struct PlayerPartyBadge: Hashable {
    var inParty = false
    var members = 0
    var hostFirstName: String?

    /// The host's first name, as the output line shortens the account's ("Kushagra's Jam").
    static func firstName(of displayName: String?) -> String? {
        guard
            let first = displayName?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .split(whereSeparator: \.isWhitespace)
                .first, !first.isEmpty
        else { return nil }
        return String(first)
    }

    var jamName: String {
        hostFirstName.map({ tr(.listenTogetherJam($0)) }) ?? tr(.listenTogetherJamUnnamed)
    }
}

// MARK: - Output caption

/// The line under the controls: normally the output, and the party's name whenever there is one.
/// It shimmers when the device is receiving hi-res music at the quality it was sent in.
struct PlayerOutputCaption: View {
    let outputName: String
    var party: PlayerPartyBadge
    var shines: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if !party.inParty && shines {
                    PlayerShimmerText(text: outputName, font: .caption2.weight(.semibold))
                } else {
                    Text(party.inParty ? party.jamName : outputName)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: 260)
            .frame(minHeight: 20)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("nowPlaying.outputCaption")
    }
}

// MARK: - Marquee

/// One line of text that scrolls in place, only when it is too long to show whole: drawn twice
/// with a gap and crawled one copy-plus-gap leftwards, so the trailing copy lands exactly where the
/// first started and the reset can't be seen. A pass waits `startDelay`, crawls, then rests five
/// seconds. With `enabled` off (or Reduce Motion on) it is a plain truncated line.
struct PlayerMarqueeText: View {
    let text: String
    var font: Font
    var color: Color = .white
    var enabled = true
    var startDelay: TimeInterval = 0
    var onOverflowChange: (Bool) -> Void = { _ in }

    static let pointsPerSecond: CGFloat = 26
    static let gap: CGFloat = 48
    static let rest: TimeInterval = 5
    static let artistStagger: TimeInterval = 3

    @Environment(\.prefersReducedMotion) var reduceMotion
    @State private var textWidth: CGFloat = 0
    @State private var boxWidth: CGFloat = 0
    @State var offset: CGFloat = 0

    private var overflowing: Bool { textWidth > boxWidth + 0.5 && boxWidth > 0 }
    private var scrolls: Bool { enabled && !reduceMotion && overflowing }

    var body: some View {
        Text(text)
            .font(font)
            .lineLimit(1)
            .hidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                HStack(spacing: Self.gap) {
                    line
                    if scrolls { line }
                }
                .fixedSize()
                .offset(x: scrolls ? offset : 0)
                .frame(maxWidth: .infinity, alignment: .leading)
                .clipped()
                .opacity(scrolls ? 1 : 0)
            }
            .overlay(alignment: .leading) {
                if !scrolls {
                    Text(text).font(font).foregroundStyle(color).lineLimit(1).truncationMode(.tail)
                }
            }
            .background {
                GeometryReader { proxy in
                    Color.clear.onAppear { boxWidth = proxy.size.width }
                        .onChange(of: proxy.size.width) { _, width in boxWidth = width }
                }
            }
            .background {
                Text(text).font(font).lineLimit(1).fixedSize().hidden()
                    .background(
                        GeometryReader { proxy in
                            Color.clear.onAppear { textWidth = proxy.size.width }
                                .onChange(of: proxy.size.width) { _, width in textWidth = width }
                        })
            }
            .clipped()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .onChange(of: overflowing, initial: true) { _, value in onOverflowChange(value) }
            .task(id: "\(text)|\(scrolls)|\(textWidth)|\(startDelay)") {
                offset = 0
                guard scrolls else { return }
                let travel = textWidth + Self.gap
                let duration = max(Double(travel / Self.pointsPerSecond), 0.4)
                try? await Task.sleep(for: .seconds(startDelay))
                while !Task.isCancelled {
                    withAnimation(.linear(duration: duration)) { offset = -travel }
                    try? await Task.sleep(for: .seconds(duration))
                    guard !Task.isCancelled else { return }
                    var instant = Transaction()
                    instant.disablesAnimations = true
                    withTransaction(instant) { offset = 0 }
                    try? await Task.sleep(for: .seconds(Self.rest))
                }
            }
    }

    var line: some View {
        Text(text).font(font).foregroundStyle(color).lineLimit(1).fixedSize()
    }
}
