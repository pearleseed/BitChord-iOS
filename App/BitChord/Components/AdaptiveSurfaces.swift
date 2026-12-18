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

/// Preserve the exact hit areas of custom controls and keep adjacent shapes distinct at rest,
/// while allowing configurable spacing so nearby glass controls morph smoothly during transitions.
struct GlassControlGroup: ViewModifier {
    var spacing: CGFloat = 10

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

enum SurfaceGlassStyle {
    case regular
    case clear
}

struct ControlSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    let legacy: Material
    var interactive = true
    var border: Color = .clear
    var glassStyle: SurfaceGlassStyle = .regular
    var tint: Color?
    var clearBackdropOpacity: Double = 0.24
    @Environment(AppSettings.self) private var settings: AppSettings?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    @ViewBuilder
    func body(content: Content) -> some View {
        let stroke = AppTheme.borderStroke(border, contrast: colorSchemeContrast)
        if reduceTransparency || settings?.reduceDynamicBlur == true {
            let fallbackColor = border == .clear ? Color.primary.opacity(0.14) : border
            let fallbackStroke: (color: Color, width: CGFloat) =
                colorSchemeContrast == .increased ? stroke : (color: fallbackColor, width: 0.5)
            content
                .background(Color(.secondarySystemBackground), in: shape)
                .overlay(shape.strokeBorder(fallbackStroke.color, lineWidth: fallbackStroke.width))
        } else if #available(iOS 26.0, *) {
            let base: Glass = glassStyle == .clear ? .clear : .regular
            let glass = base.tint(tint).interactive(interactive)
            content
                .background {
                    if glassStyle == .clear, clearBackdropOpacity > 0 {
                        shape.fill(Color.black.opacity(clearBackdropOpacity))
                    }
                }
                .glassEffect(glass, in: shape)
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

enum AdaptiveGlassTransitionStyle {
    case matchedGeometry
    case materialize
    case identity
}

private struct AdaptiveGlassButtonModifier: ViewModifier {
    let prominent: Bool
    let clear: Bool
    let tint: Color?
    @Environment(AppSettings.self) private var settings: AppSettings?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        let opaque = reduceTransparency || settings?.reduceDynamicBlur == true
        if #available(iOS 26.0, *), !opaque {
            if prominent {
                if let tint {
                    content.buttonStyle(.glassProminent).tint(tint)
                } else {
                    content.buttonStyle(.glassProminent)
                }
            } else {
                let glass: Glass = (clear ? Glass.clear : Glass.regular).tint(tint)
                content.buttonStyle(.glass(glass))
            }
        } else if prominent {
            if let tint {
                content.buttonStyle(.borderedProminent).tint(tint)
            } else {
                content.buttonStyle(.borderedProminent)
            }
        } else {
            if let tint {
                content.buttonStyle(.bordered).tint(tint)
            } else {
                content.buttonStyle(.bordered)
            }
        }
    }
}

private struct AdaptiveGlassTransitionModifier: ViewModifier {
    let style: AdaptiveGlassTransitionStyle
    @Environment(\.prefersReducedMotion) private var reduceMotion

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            let transition: GlassEffectTransition =
                if reduceMotion {
                    .identity
                } else {
                    switch style {
                    case .matchedGeometry: .matchedGeometry
                    case .materialize: .materialize
                    case .identity: .identity
                    }
                }
            content.glassEffectTransition(transition)
        } else {
            content
        }
    }
}

private struct NavigationZoomNamespaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

extension EnvironmentValues {
    var navigationZoomNamespace: Namespace.ID? {
        get { self[NavigationZoomNamespaceKey.self] }
        set { self[NavigationZoomNamespaceKey.self] = newValue }
    }
}

extension View {
    func adaptiveGlassButton(prominent: Bool = false, clear: Bool = false, tint: Color? = nil) -> some View {
        modifier(AdaptiveGlassButtonModifier(prominent: prominent, clear: clear, tint: tint))
    }

    @ViewBuilder
    func adaptiveScrollEdgeEffect(_ edges: Edge.Set = .top) -> some View {
        if #available(iOS 26.0, *) {
            self.scrollEdgeEffectStyle(.soft, for: edges)
        } else {
            self
        }
    }

    @ViewBuilder
    func adaptiveBackgroundExtension() -> some View {
        if #available(iOS 26.0, *) {
            self.backgroundExtensionEffect()
        } else {
            self
        }
    }

    @ViewBuilder
    func adaptiveGlassID<ID: Hashable & Sendable>(_ id: ID?, in namespace: Namespace.ID) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffectID(id, in: namespace)
        } else {
            self
        }
    }

    func adaptiveGlassTransition(_ style: AdaptiveGlassTransitionStyle) -> some View {
        modifier(AdaptiveGlassTransitionModifier(style: style))
    }

    @ViewBuilder
    func adaptiveMatchedTransitionSource<ID: Hashable>(id: ID, in namespace: Namespace.ID?) -> some View {
        if #available(iOS 18.0, *), let namespace {
            self.matchedTransitionSource(id: id, in: namespace)
        } else {
            self
        }
    }

    @ViewBuilder
    func adaptiveNavigationZoom<ID: Hashable>(sourceID: ID, in namespace: Namespace.ID?) -> some View {
        if #available(iOS 18.0, *), let namespace {
            self.navigationTransition(.zoom(sourceID: sourceID, in: namespace))
        } else {
            self
        }
    }
}
