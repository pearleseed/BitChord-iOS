import AppIntents
import SwiftUI
import WidgetKit

/// Control Center button for play / pause.
@available(iOS 18.0, *)
struct PlayPauseControlWidget: ControlWidget {
    static let kind = "com.music.bitchord.control.playpause"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: TogglePlaybackIntent()) {
                Label(SharedStrings.widgetPlay, systemImage: "playpause.fill")
            }
        }
        .displayName(LocalizedStringResource("widget_play", defaultValue: "Play"))
        .description(
            LocalizedStringResource(
                "widget_control_play_pause_description",
                defaultValue: "Play or pause the current track."
            )
        )
    }
}

/// Control Center button for skipping to the next track.
@available(iOS 18.0, *)
struct NextTrackControlWidget: ControlWidget {
    static let kind = "com.music.bitchord.control.next"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: NextTrackIntent()) {
                Label(SharedStrings.widgetNext, systemImage: "forward.fill")
            }
        }
        .displayName(LocalizedStringResource("widget_next", defaultValue: "Next"))
        .description(
            LocalizedStringResource(
                "widget_control_next_description",
                defaultValue: "Skip to the next track."
            )
        )
    }
}

/// Control Center button for toggling Like on the active track.
@available(iOS 18.0, *)
struct LikeTrackControlWidget: ControlWidget {
    static let kind = "com.music.bitchord.control.like"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: ToggleLikeIntent()) {
                Label(SharedStrings.like, systemImage: "heart")
            }
        }
        .displayName(LocalizedStringResource("like", defaultValue: "Like"))
        .description(
            LocalizedStringResource(
                "widget_control_like_description",
                defaultValue: "Like or unlike the current track."
            )
        )
    }
}
