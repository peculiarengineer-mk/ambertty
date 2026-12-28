#if !targetEnvironment(macCatalyst)
import SafariServices
#endif
import SwiftUI
import TermUI
import UIKit

/// SwiftUI wrapper around `SFSafariViewController` for previewing forwarded local dev servers in-app.
/// On Mac Catalyst, opens supported URLs in the system default browser instead.
struct InAppSafariView: UIViewControllerRepresentable {
    let url: URL
    var theme: TerminalTheme = .appleProDark

    static func isSupportedURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            return false
        }
        return true
    }

    static func makeViewController(for url: URL, theme: TerminalTheme = .appleProDark) -> UIViewController {
        guard isSupportedURL(url) else {
            return UIHostingController(rootView: UnsupportedPreviewURLView(scheme: url.scheme))
        }
#if !targetEnvironment(macCatalyst)
        let controller = SFSafariViewController(url: url)
        applyTheme(theme, to: controller)
        controller.dismissButtonStyle = .close
        return controller
#else
        return UIHostingController(rootView: ExternalBrowserFallbackView(url: url))
#endif
    }

    func makeUIViewController(context: Context) -> UIViewController {
        Self.makeViewController(for: url, theme: theme)
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
#if !targetEnvironment(macCatalyst)
        if let safari = uiViewController as? SFSafariViewController {
            Self.applyTheme(theme, to: safari)
        }
#endif
    }

#if !targetEnvironment(macCatalyst)
    private static func applyTheme(_ theme: TerminalTheme, to controller: SFSafariViewController) {
        controller.preferredBarTintColor = UIColor(theme.backgroundColor)
        controller.preferredControlTintColor = UIColor(theme.accentColor)
    }
#endif
}

#if targetEnvironment(macCatalyst)
private struct ExternalBrowserFallbackView: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var didLaunch = false

    var body: some View {
        NavigationStack {
            ContentUnavailableView {
                Label("Opening in Default Browser", systemImage: "safari")
            } description: {
                Text(url.absoluteString)
            } actions: {
                Button("Open in Browser") {
                    UIApplication.shared.open(url)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .onAppear {
            guard !didLaunch else { return }
            didLaunch = true
            UIApplication.shared.open(url)
            dismiss()
        }
    }
}
#endif

private struct UnsupportedPreviewURLView: View {
    let scheme: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ContentUnavailableView(
                "Unsupported Preview URL",
                systemImage: "exclamationmark.triangle",
                description: Text(
                    scheme.map { "The \"\($0)\" URL scheme cannot be previewed. Only http and https URLs are supported." }
                        ?? "Only http and https URLs are supported."
                )
            )
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }
}
