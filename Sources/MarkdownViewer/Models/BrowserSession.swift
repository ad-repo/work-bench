import AppKit
import Combine
import WebKit

/// The running web page for one browser tab: its `WKWebView` plus the state
/// the pane header needs. Sessions outlive the SwiftUI view, so switching
/// tabs and coming back preserves the page, its history and its scroll
/// position.
///
/// Unlike the Markdown web view, the browser runs with JavaScript enabled:
/// the pages it shows need it, while rendered Markdown does not — the two
/// stay separate views so neither configuration leaks into the other.
///
/// Inherits `NSObject` because the `WKNavigationDelegate` conformance
/// below requires it (WebKit's delegate protocols are NSObject protocols).
@MainActor
final class BrowserSession: NSObject, ObservableObject {

    /// The web view this session hosts, exposed read-only for
    /// `BrowserHostingView` — the SwiftUI bridge that mounts it in the
    /// pane; everything else reaches the page through the session.
    private(set) var view: WKWebView

    /// The page's title, or the URL's host until it loads.
    @Published private(set) var title: String
    /// The page currently showing, updated as the user navigates.
    @Published private(set) var url: URL
    /// Whether the page can go back / forward in its history.
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    /// Why the page could not be shown, when its load failed (offline,
    /// unreachable host, TLS error); cleared when a navigation commits
    /// again. Without it the pane would show a blank view under the URL
    /// as if a page were displayed.
    @Published private(set) var loadError: String?

    /// Receives title updates as the page loads, wired by whoever creates
    /// the session — the session never reaches into a store itself.
    private let onTitleChange: (@MainActor (String) -> Void)?
    /// Where links the page offers in schemes the pane cannot show go.
    /// Internal, mirroring the store's link seam: the store's default
    /// session factory forwards its own injected opener here, so tests
    /// (and callers) intercept pane hand-offs the same way they intercept
    /// document links.
    let openExternalURL: @MainActor (URL) -> Void
    private var observations: [NSKeyValueObservation] = []

    init(url: URL,
         initialTitle: String,
         onTitleChange: (@MainActor (String) -> Void)? = nil,
         openExternalURL: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        self.title = initialTitle
        self.url = url
        self.onTitleChange = onTitleChange
        self.openExternalURL = openExternalURL
        // JavaScript stays enabled: the browser pane shows real web pages,
        // unlike the Markdown web view, which renders trusted local HTML
        // with it off.
        self.view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        view.allowsBackForwardNavigationGestures = true
        // `self` cannot escape init (delegate, KVO) until NSObject is fully
        // initialized, so the uses below wait for `super.init()`.
        super.init()
        view.navigationDelegate = self
        view.load(URLRequest(url: url))
        observePageState()
    }

    // MARK: - Navigation

    func goBack() { view.goBack() }
    func goForward() { view.goForward() }
    func reload() { view.reload() }

    /// Navigates the pane to a URL typed in the address field. Clearing the
    /// old failure immediately keeps a dead page's overlay from covering the
    /// new navigation while it loads.
    func load(_ url: URL) {
        loadError = nil
        view.load(URLRequest(url: url))
    }

    /// Turns address-bar input into a page URL. Bare domains get `https://`;
    /// only web schemes with a host are accepted, so the field cannot navigate
    /// to `file:` URLs or hand an arbitrary scheme to a system handler.
    static func normalizedURL(from input: String) -> URL? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let url = URL(string: candidate),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil else { return nil }
        return url
    }

    /// Stops loading and blanks the page so a closed tab releases its
    /// resources.
    func stop() {
        for observation in observations { observation.invalidate() }
        observations = []
        view.stopLoading()
        view.loadHTMLString("", baseURL: nil)
    }

    // MARK: - Page state

    /// Streams the web view's title, address and history state into the
    /// published properties, and the page title into the tab list.
    /// `WKWebView` delivers key-value observation on the main thread, so
    /// the handlers re-enter the main actor explicitly.
    private func observePageState() {
        observations = [
            view.observe(\.title, options: [.initial, .new]) { [weak self] _, change in
                MainActor.assumeIsolated {
                    guard let title = change.newValue ?? nil, !title.isEmpty else { return }
                    self?.setTitle(title)
                }
            },
            view.observe(\.url, options: [.new]) { [weak self] _, change in
                MainActor.assumeIsolated {
                    if let url = change.newValue ?? nil { self?.url = url }
                }
            },
            view.observe(\.canGoBack, options: [.initial, .new]) { [weak self] _, change in
                MainActor.assumeIsolated { self?.canGoBack = change.newValue ?? false }
            },
            view.observe(\.canGoForward, options: [.initial, .new]) { [weak self] _, change in
                MainActor.assumeIsolated { self?.canGoForward = change.newValue ?? false }
            },
        ]
    }

    private func setTitle(_ title: String) {
        guard title != self.title else { return }
        self.title = title
        onTitleChange?(title)
    }
}

// MARK: - Navigation failures

extension BrowserSession: WKNavigationDelegate {

    /// Where a navigation goes.
    enum NavigationRouting: Equatable {
        /// Shown in the pane's web view.
        case load
        /// Relayed to the system handler, e.g. a mailto link's mail client.
        case handOff(URL)
        /// Not shown and not relayed — the navigation is cancelled.
        case cancel
    }

    /// The routing for a navigation request: the pane shows web pages
    /// only, and every other scheme is cancelled, so a loaded page cannot
    /// smuggle a launch of an arbitrary registered handler past the link
    /// router in `DocumentStore`. A user click on a mailto link still
    /// reaches the system handler, matching what document links do.
    /// WebKit reports programmatic anchor activation (JavaScript calling
    /// `.click()`) with the same `.linkActivated` type as a genuine click,
    /// so the mailto hand-off cannot tell them apart — a nuisance vector
    /// limited to the mail client, not arbitrary handler launch.
    static func routing(for url: URL?, navigationType: WKNavigationType) -> NavigationRouting {
        switch url?.scheme?.lowercased() {
        case "http", "https", "about":
            return .load
        case "mailto":
            guard navigationType == .linkActivated, let url else { return .cancel }
            return .handOff(url)
        default:
            return .cancel
        }
    }

    /// Applies the routing above; extracted so the policy is testable
    /// without a live web view.
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        switch Self.routing(for: navigationAction.request.url,
                            navigationType: navigationAction.navigationType) {
        case .load:
            decisionHandler(.allow)
        case .handOff(let url):
            openExternalURL(url)
            decisionHandler(.cancel)
        case .cancel:
            decisionHandler(.cancel)
        }
    }

    /// A committed navigation clears any prior failure: a page (or at
    /// least an interim one) is loading again.
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation?) {
        loadError = nil
    }

    /// A failure after the navigation committed (connection dropped
    /// mid-load).
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation?, withError error: Error) {
        reportLoadFailure(error)
    }

    /// A failure before anything loaded (unreachable host, offline, TLS
    /// error) — the case that otherwise leaves a blank view with no
    /// explanation.
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation?, withError error: Error) {
        reportLoadFailure(error)
    }

    /// Publishes a load failure's plain-language reason. A cancelled load
    /// (the user navigating away mid-load, or the tab closing) is not a
    /// failure the pane needs to describe.
    private func reportLoadFailure(_ error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return }
        loadError = error.localizedDescription
    }
}
