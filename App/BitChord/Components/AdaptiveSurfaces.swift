import BitChordCore
import SwiftUI

extension View {
    func adaptiveSheetBackground(_ material: Material = .regularMaterial) -> some View {
        adaptiveSheetBackground { Rectangle().fill(material) }
    }

    func playerSheetStyle() -> some View {
        adaptiveSheetBackground(.ultraThinMaterial)
            .preferredColorScheme(.dark)
    }

    func lyricsSheetStyle() -> some View {
        adaptiveSheetBackground {
            Rectangle()
                .fill(.regularMaterial)
                .overlay(Color(white: 0x12 / 255.0).opacity(0.9))
                .ignoresSafeArea()
        }
        .preferredColorScheme(.dark)
        .presentationDragIndicator(.visible)
    }

    /// Build the fallback only on older systems. Modern sheets adapt as they expand.
    func adaptiveSheetBackground<Background: View>(
        @ViewBuilder legacy: @escaping () -> Background
    ) -> some View {
        modifier(AdaptiveSheetBackground(legacy: legacy))
    }
}

private struct AdaptiveSheetBackground<Background: View>: ViewModifier {
    @Environment(AppSettings.self) private var settings: AppSettings?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let legacy: () -> Background

    func body(content: Content) -> some View {
        if reduceTransparency || settings?.reduceDynamicBlur == true {
            content.presentationBackground(Color(.systemBackground))
        } else if #available(iOS 26, *) {
            content
        } else {
            content.presentationBackground { legacy() }
        }
    }
}

/// Preserve the exact hit areas of custom controls and keep adjacent shapes distinct at rest.
struct GlassControlGroup: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: 0) { content }
        } else {
            content
        }
    }
}

struct ControlSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    let legacy: Material
    var interactive = true
    var border: Color = .clear
    @Environment(AppSettings.self) private var settings: AppSettings?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    func body(content: Content) -> some View {
        let stroke = AppTheme.borderStroke(border, contrast: colorSchemeContrast)
        if reduceTransparency || settings?.reduceDynamicBlur == true {
            content
                .background(Color(.secondarySystemBackground), in: shape)
                .overlay {
                    if colorSchemeContrast == .increased {
                        shape.strokeBorder(stroke.color, lineWidth: stroke.width)
                    }
                }
        } else if #available(iOS 26, *) {
            content
                .glassEffect(.regular.interactive(interactive), in: shape)
                .overlay {
                    if colorSchemeContrast == .increased {
                        shape.strokeBorder(stroke.color, lineWidth: stroke.width)
                    }
                }
        } else {
            content
                .background(legacy, in: shape)
                .overlay(shape.strokeBorder(stroke.color, lineWidth: stroke.width))
        }
    }
}

/// A single backdrop for custom dialogs with their own fields and actions.
struct DialogSurface: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        content
            .clipShape(shape)
            .modifier(ControlSurface(shape: shape, legacy: .regularMaterial, interactive: false))
    }
}
