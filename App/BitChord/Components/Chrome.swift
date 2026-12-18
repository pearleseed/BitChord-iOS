import SwiftUI

struct SearchField: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Binding var text: String
    var prompt: String = tr(.searchHint)
    var focus: FocusState<Bool>.Binding
    var onSubmit: () -> Void = {}

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        HStack(spacing: 8) {
            Image(systemName: AppSymbol.search).foregroundStyle(.secondary)
            TextField(typeSize.isAccessibilitySize ? tr(.search) : prompt, text: $text)
                .accessibilityLabel(prompt)
                .focused(focus)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit(onSubmit)
                .accessibilityIdentifier("search.field")
            if !text.isEmpty {
                Button {
                    text = ""
                    focus.wrappedValue = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr(.clearSearch))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(.tertiarySystemFill), in: shape)
        .overlay {
            if colorSchemeContrast == .increased {
                let stroke = AppTheme.borderStroke(.clear, contrast: colorSchemeContrast)
                shape.strokeBorder(stroke.color, lineWidth: stroke.width)
            }
        }
    }
}

/// A transient message above the mini player.
struct QueueNoticeView: View {
    let notice: QueueNotice

    var body: some View {
        HStack(spacing: 8) {
            if let symbol = notice.symbol {
                Image(systemName: symbol)
            }
            Text(notice.message)
                .lineLimit(2)
        }
        .font(AppTheme.Typeface.bodySmall.weight(.semibold))
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .modifier(
            ControlSurface(
                shape: Capsule(), legacy: .thinMaterial, interactive: false, border: Color.primary.opacity(0.08))
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(notice.message))
        .accessibilityIdentifier("queueNotice")
    }
}
