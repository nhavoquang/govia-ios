import ObjectiveC
import UIKit
import UniformTypeIdentifiers

/// Share extension: Google Maps / Apple Maps > Share > GoVia.
/// Collects the shared text and link, then opens the GoVia app with govia://open?text=...
final class ShareViewController: UIViewController {
    private let label = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        label.text = L("Đang mở GoVia...", "Opening GoVia...")
        label.textAlignment = .center
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        Task { @MainActor in
            let text = await collectSharedText()
            guard !text.isEmpty else {
                finish(message: L("Không có link bản đồ để mở.", "No map link to open."))
                return
            }
            var components = URLComponents()
            components.scheme = "govia"
            components.host = "open"
            components.queryItems = [URLQueryItem(name: "text", value: text)]
            if let url = components.url, openContainingApp(url) {
                extensionContext?.completeRequest(returningItems: nil)
            } else {
                UIPasteboard.general.string = text
                finish(message: L("Đã chép link. Mở GoVia và dán vào ô tìm kiếm.", "Link copied. Open GoVia and paste it into search."))
            }
        }
    }

    private func finish(message: String) {
        label.text = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
    }

    /// Joins the shared text and URLs (Google Maps sends name, address and a maps.app.goo.gl link).
    private func collectSharedText() async -> String {
        var parts: [String] = []
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        for item in items {
            if let text = item.attributedContentText?.string, !text.isEmpty {
                parts.append(text)
            }
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                   let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL {
                    parts.append(url.absoluteString)
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                          let text = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
                    parts.append(text)
                }
            }
        }
        // Drop duplicates (the link often arrives both as text and as a URL).
        var seen = Set<String>()
        let unique = parts.filter { seen.insert($0.trimmingCharacters(in: .whitespacesAndNewlines)).inserted }
        return unique.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Extensions cannot call UIApplication.open directly; find the app in the responder chain
    /// and call -openURL:options:completionHandler: through the Objective-C runtime.
    private func openContainingApp(_ url: URL) -> Bool {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let current = responder {
            if current is UIApplication,
               let method = class_getInstanceMethod(type(of: current), selector) {
                typealias OpenURL = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, AnyObject?) -> Void
                let open = unsafeBitCast(method_getImplementation(method), to: OpenURL.self)
                open(current, selector, url as NSURL, NSDictionary(), nil)
                return true
            }
            responder = current.next
        }
        return false
    }
}
