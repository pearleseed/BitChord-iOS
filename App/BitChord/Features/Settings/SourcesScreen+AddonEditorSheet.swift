import BitChordCore
import NetworkLibrary
import Sources
import SwiftUI

// MARK: - Editors

/// Android's frosted editor card (one field, status replacing the description in place, stacked
/// Test / Save / Remove / Cancel). An iOS alert can't stay open across a Test or show its result,
/// so the closest native control is a small form sheet with the same fields and actions.
struct AddonEditorSheet: View {
    @State var model: AddonEditorModel
    var onDone: () -> Void = {}
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(text: $model.url, prompt: Text(verbatim: "https://my-addon.example.com")) {
                        EmptyView()
                    }
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(model.busy)
                    .submitLabel(.done)
                    .onSubmit { save() }
                    .accessibilityIdentifier("addonEditor.url")
                } footer: {
                    EditorStatus(
                        status: model.status, isGood: model.statusIsGood, description: tr(.addonUrlDescription))
                }
                if model.hasQualityChoices {
                    Section {
                        Picker(tr(.addonQuality), selection: $model.selectedQuality) {
                            Text(tr(.addonQualityAutomatic)).tag(String?.none)
                            ForEach(model.qualityOptions) { option in
                                Text(option.displayLabel).tag(Optional(option.value))
                            }
                        }
                        .disabled(model.busy)
                        .accessibilityIdentifier("addonEditor.quality")
                    } footer: {
                        Text(tr(.addonQualityFooter))
                    }
                }
                Section {
                    Button(model.busy ? tr(.testing) : tr(.test)) {
                        Task { await model.run(save: false) }
                    }
                    .disabled(!model.canSubmit)
                    if !model.isNew {
                        Button(tr(.removeSource), role: .destructive) {
                            model.remove()
                            dismiss()
                            onDone()
                        }
                        .disabled(model.busy)
                    }
                }
            }
            .adaptiveScrollEdgeEffect(.top)
            .navigationTitle(model.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr(.cancel)) { dismiss() }.disabled(model.busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr(.save)) { save() }.disabled(!model.canSubmit)
                }
            }
            .interactiveDismissDisabled(model.busy)
            .task { await model.refresh() }
        }
        .adaptiveSheetBackground()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    func save() {
        guard model.canSubmit else { return }
        Task {
            if await model.run(save: true) {
                dismiss()
                onDone()
            }
        }
    }
}

/// The WebDAV / SMB server editor (MainActivity.kt's `ServerEditorHost`): fields opening on the
/// saved values, Test against what is typed, Save stores it.
struct ServerEditorSheet: View {
    let kind: RemoteLibraryKind
    @State var fields: [ServerField]
    let test: RemoteLibraryTester?
    let onSave: ([String]) -> Void
    @State var testing = false
    @State var status: String?
    @State private var statusIsGood = false
    @Environment(\.dismiss) private var dismiss

    init(
        kind: RemoteLibraryKind, fields: [ServerField],
        test: @escaping @MainActor ([String]) async throws -> Void, onSave: @escaping ([String]) -> Void
    ) {
        self.kind = kind
        _fields = State(initialValue: fields)
        self.test = { _, values in try await test(values) }
        self.onSave = onSave
    }

    var values: [String] { fields.map(\.value) }
    private var canSubmit: Bool { kind.canSubmit(values) && !testing }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(fields.indices, id: \.self) { index in
                        field(index)
                    }
                } footer: {
                    EditorStatus(status: status, isGood: statusIsGood, description: kind.description)
                }
                Section {
                    Button(testing ? tr(.testing) : tr(.test)) {
                        guard let test else { return }
                        testing = true
                        status = nil
                        Task {
                            let result = await remoteLibraryTestResult(kind, values: values, tester: test)
                            status = result.message
                            statusIsGood = result.ok
                            testing = false
                        }
                    }
                    .disabled(!canSubmit)
                }
            }
            .adaptiveScrollEdgeEffect(.top)
            .navigationTitle(kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr(.cancel)) { dismiss() }.disabled(testing)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr(.save)) {
                        onSave(values)
                        dismiss()
                    }
                    .disabled(!canSubmit)
                }
            }
            .interactiveDismissDisabled(testing)
        }
        .adaptiveSheetBackground()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder
    private func field(_ index: Int) -> some View {
        let binding = Binding(
            get: { fields[index].value },
            set: {
                fields[index].value = $0
                status = nil
            })
        switch fields[index].kind {
        case .password:
            SecureField(fields[index].placeholder, text: binding)
                .textContentType(.password)
                .disabled(testing)
        case .url:
            TextField(fields[index].placeholder, text: binding)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(testing)
        case .text:
            TextField(fields[index].placeholder, text: binding)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(testing)
        }
    }
}

/// The description under an editor's fields, replaced by the last result, coloured by outcome.
private struct EditorStatus: View {
    let status: String?
    let isGood: Bool
    let description: String

    var body: some View {
        Text(status ?? description)
            .foregroundStyle(status == nil ? Color.secondary : (isGood ? Color.accentColor : Color.red))
            .animation(.default, value: status)
    }
}

// MARK: - Live connection tests

extension AppModel {
    /// Tests a WebDAV server or SMB share with the given editor values (in `RemoteLibraryKind.fields`
    /// order), through the same clients the libraries use.
    func testRemoteLibrary(_ kind: RemoteLibraryKind, _ values: [String]) async throws {
        let trimmedValues = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        switch kind {
        case .webDAV:
            let credentials = WebDavCredentials(url: trimmedValues[0], username: trimmedValues[1], password: values[2])
            try await WebDavRepository(credentials: credentials, client: WebDavClient()).testConnection()
        case .smb:
            let credentials = SmbCredentials(
                host: trimmedValues[0], share: trimmedValues[1], basePath: trimmedValues[2], username: trimmedValues[3],
                password: values[4])
            try await SmbClient(credentials: credentials, pool: smbPool(for: credentials)).testConnection()
        }
    }
}
