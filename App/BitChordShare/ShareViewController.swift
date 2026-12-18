import Observation
import SwiftUI
import UIKit

/// The share-sheet entry: "BitChord" under a YouTube / YouTube Music link or text shared from
/// another app. Reads the shared link or text, attempts to open the app via public `extensionContext?.open`,
/// and falls back to ``SharedLinkHandoff`` with a brief confirmation banner before dismissing.
final class ShareViewController: UIViewController {
    @MainActor @Observable
    final class StatusModel {
        var openedInApp: Bool?
    }

    private var handled = false
    private let statusModel = StatusModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        let host = UIHostingController(rootView: ShareStatusCard(model: statusModel))
        addChild(host)
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            host.view.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            host.view.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            host.view.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24)
        ])
        host.didMove(toParent: self)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !handled else { return }
        handled = true
        Task { @MainActor in
            let (link, text) = await SharedLinkHandoff.readShared(
                extensionContext?.inputItems as? [NSExtensionItem] ?? [])
            guard let url = SharedLinkHandoff.appURL(link: link, text: text) else {
                extensionContext?.completeRequest(returningItems: nil)
                return
            }
            let opened = await SharedLinkHandoff.deliver(url, open: openApp)
            statusModel.openedInApp = opened
            if !opened {
                try? await Task.sleep(for: .milliseconds(900))
            }
            extensionContext?.completeRequest(returningItems: nil)
        }
    }

    private func openApp(_ url: URL) async -> Bool {
        guard let context = extensionContext else { return false }
        return await withCheckedContinuation { continuation in
            context.open(url) { success in
                continuation.resume(returning: success)
            }
        }
    }
}

private struct ShareStatusCard: View {
    let model: ShareViewController.StatusModel
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var titleKey: LocalizedStringResource {
        switch model.openedInApp {
        case nil: return "Opening in BitChord..."
        case true?: return "Opening in BitChord..."
        case false?: return "Saved to BitChord"
        }
    }

    private var symbol: String {
        model.openedInApp == false ? "checkmark.circle.fill" : "music.note"
    }

    var body: some View {
        HStack(spacing: 12) {
            if model.openedInApp == nil {
                ProgressView()
            } else {
                Image(systemName: symbol)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
            }
            Text(titleKey)
                .font(.headline)
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .background {
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            if reduceTransparency {
                shape.fill(Color(.secondarySystemBackground))
            } else {
                shape.fill(.regularMaterial)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }
}
