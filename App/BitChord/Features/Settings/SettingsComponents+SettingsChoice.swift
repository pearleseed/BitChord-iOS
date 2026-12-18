import SwiftUI
import UIKit

// MARK: - Picker sheets

/// One option of a ``SettingsChoiceSheet``.
struct SettingsChoice<Value: Hashable>: Identifiable {
    let value: Value
    let label: String
    var detail: String?
    var selectable = true
    var id: Value { value }
}

/// The bottom sheet Android opens for a setting with more than two choices: a glyph and title
/// with a line saying what the choice is about, a hairline, then one row per option with a tick
/// on the current one. Picking commits and closes.
struct SettingsChoiceSheet<Value: Hashable>: View {
    var symbol: String?
    let title: String
    var subtitle: String?
    let options: [SettingsChoice<Value>]
    let selected: Value
    let onSelect: (Value) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                if symbol != nil || subtitle != nil {
                    HStack(spacing: 12) {
                        if let symbol {
                            Image(systemName: symbol)
                                .font(.title3)
                                .foregroundStyle(Color.accentColor)
                                .accessibilityHidden(true)
                        }
                        if let subtitle {
                            Text(subtitle)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 10)
                    .accessibilityElement(children: .combine)
                    Divider()
                }
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(options) { option in
                            Button {
                                Haptics.shared.play(.tick)
                                onSelect(option.value)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(option.label).foregroundStyle(.primary)
                                        if let detail = option.detail {
                                            Text(detail)
                                                .font(.subheadline)
                                                .foregroundStyle(.secondary)
                                                .multilineTextAlignment(.leading)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    if option.value == selected {
                                        Image(systemName: "checkmark")
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(Color.accentColor)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .padding(.horizontal, 22)
                                .padding(.vertical, 14)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(SettingsSheetRowStyle())
                            .disabled(!option.selectable)
                            .accessibilityAddTraits(option.value == selected ? .isSelected : [])
                        }
                    }
                }
                .adaptiveScrollEdgeEffect(.top)
                .scrollBounceBehavior(.basedOnSize)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if #available(iOS 26.0, *) {
                        Button(role: .close) { dismiss() }
                    } else {
                        Button(tr(.close)) { dismiss() }
                    }
                }
            }
        }
        .adaptiveSheetBackground()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

private struct SettingsSheetRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color(uiColor: .systemFill).opacity(configuration.isPressed ? 1 : 0))
    }
}

// MARK: - Groups

/// One of Android's `SettingsGroup`s: an inset card of rows with an UPPERCASE header above it in
/// `labelSmall` (caption2 semibold, secondary), 26 pt above the header and 8 pt below it, inset 4 pt
/// from the card's edge; a group without a header still gets its 26 pt. The optional footer is the
/// plain-language line under the card. Lists using it set `.settingsGroupList()`.
struct SettingsGroup<Content: View>: View {
    var header: String?
    var footer: String?
    /// Room above a card with no header (Android `topSpacing`).
    var topSpacing: CGFloat = 26
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(iOS 26.0, *) {
            Section {
                content()
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
            } header: {
                if let header {
                    Text(header.uppercased(with: LanguageBundle.locale))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(nil)
                        .accessibilityAddTraits(.isHeader)
                }
            } footer: {
                if let footer {
                    Text(footer)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .textCase(nil)
                }
            }
        } else {
            Section {
                // Android's row padding: 16 either side, 12 above and below a 28 pt line (52 pt rows).
                content()
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
            } header: {
                Group {
                    if let header {
                        Text(header.uppercased(with: LanguageBundle.locale))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .textCase(nil)
                            .accessibilityAddTraits(.isHeader)
                    } else {
                        Color.clear.frame(height: 0)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .listRowInsets(
                    EdgeInsets(
                        top: header == nil ? topSpacing : 26, leading: 4, bottom: header == nil ? 0 : 8, trailing: 4)
                )
            } footer: {
                if let footer {
                    Text(footer)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .textCase(nil)
                        .listRowInsets(EdgeInsets(top: 8, leading: 4, bottom: 0, trailing: 4))
                }
            }
        }
    }
}

extension View {
    /// The list style every Settings page uses: inset cards, Android's spacing between groups
    /// (carried by the group headers) and its 52 pt minimum row height.
    @ViewBuilder
    func settingsGroupList() -> some View {
        if #available(iOS 26.0, *) {
            listStyle(.insetGrouped)
                .adaptiveScrollEdgeEffect(.top)
        } else {
            listStyle(.insetGrouped)
                .listSectionSpacing(0)
                .environment(\.defaultMinListRowHeight, 0)
        }
    }
}
