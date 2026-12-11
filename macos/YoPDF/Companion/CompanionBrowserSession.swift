import AppKit
import Combine
import Foundation
import OSLog
import WebKit

/// Built-in quick destinations for the companion reading browser.
enum CompanionBrowserPreset: String, CaseIterable, Identifiable, Sendable {
    case gemini
    case chatgpt
    case claude
    case scholar
    case arxiv

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gemini: return "Gemini"
        case .chatgpt: return "ChatGPT"
        case .claude: return "Claude"
        case .scholar: return "Google Scholar"
        case .arxiv: return "arXiv"
        }
    }

    var systemImage: String {
        switch self {
        case .gemini: return "sparkles"
        case .chatgpt: return "bubble.left.and.bubble.right"
        case .claude: return "text.bubble"
        case .scholar: return "graduationcap"
        case .arxiv: return "doc.text.magnifyingglass"
        }
    }

    var url: URL {
        switch self {
        case .gemini: return URL(string: "https://gemini.google.com/app")!
        case .chatgpt: return URL(string: "https://chatgpt.com")!
        case .claude: return URL(string: "https://claude.ai")!
        case .scholar: return URL(string: "https://scholar.google.com")!
        case .arxiv: return URL(string: "https://arxiv.org")!
        }
    }

    static func matching(url: URL?) -> CompanionBrowserPreset? {
        guard let host = url?.host?.lowercased() else { return nil }
        if host.contains("gemini.google.com") { return .gemini }
        if host.contains("chatgpt.com") || host.contains("chat.openai.com") { return .chatgpt }
        if host.contains("claude.ai") { return .claude }
        if host.contains("scholar.google.") { return .scholar }
        if host.contains("arxiv.org") { return .arxiv }
        return nil
    }
}

/// Pure helpers for URL normalization, display formatting, and drawer width clamping.
enum CompanionBrowserLayoutPolicy: Sendable {
    static let defaultWidth: CGFloat = 420
    static let minimumWidth: CGFloat = 320
    static let maximumWidthRatio: CGFloat = 0.60
    static let widthDefaultsKey = "YoPDFCompanionBrowserWidth.v1"

    /// Clamps a proposed drawer width against the available window width so the
    /// PDF reader always retains usable space.
    static func clampedWidth(_ proposed: CGFloat, in containerWidth: CGFloat) -> CGFloat {
        guard containerWidth.isFinite, containerWidth > 0 else {
            return max(minimumWidth, proposed.isFinite ? proposed : defaultWidth)
        }
        let maxAllowed = max(180, floor(containerWidth * maximumWidthRatio))
        let minAllowed = min(minimumWidth, maxAllowed)
        let candidate = proposed.isFinite ? proposed : defaultWidth
        return min(max(candidate, minAllowed), maxAllowed)
    }

    /// Returns the horizontal width remaining for the main reader pane alongside
    /// the companion browser drawer so wide toolbars in the reader column cannot
    /// push the companion panel past the trailing edge of the window.
    static func readerWidth(
        in containerWidth: CGFloat,
        panelWidth: CGFloat,
        isPresented: Bool
    ) -> CGFloat {
        guard containerWidth.isFinite, containerWidth > 0 else { return 0 }
        guard isPresented else { return containerWidth }
        let companionWidth = clampedWidth(panelWidth, in: containerWidth)
        return max(0, containerWidth - companionWidth)
    }

    /// Normalizes user-entered URL or search text into a safe HTTP(S) URL.
    /// Rejects non-HTTP(S) schemes such as `file:`, `javascript:`, or `data:`.
    static func normalizedURL(from rawInput: String) -> URL? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let range = trimmed.range(of: "://") {
            let scheme = String(trimmed[..<range.lowerBound]).lowercased()
            guard scheme == "http" || scheme == "https" else { return nil }
            guard let url = URL(string: trimmed), let host = url.host, !host.isEmpty else {
                return nil
            }
            return url
        }

        // Reject explicit dangerous schemes without "://", e.g. "javascript:alert(1)".
        if let colonIndex = trimmed.firstIndex(of: ":") {
            let prefix = trimmed[..<colonIndex].lowercased()
            let isLikelyPort = trimmed[trimmed.index(after: colonIndex)...].first?.isNumber == true
            if !isLikelyPort, !prefix.contains("."), !prefix.contains("/") {
                return nil
            }
        }

        let containsWhitespace = trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) != nil
        let lower = trimmed.lowercased()
        let looksLikeHost = !containsWhitespace && (
            trimmed.contains(".") ||
            lower == "localhost" ||
            lower.hasPrefix("localhost:") ||
            lower.hasPrefix("localhost/")
        )

        if looksLikeHost {
            let scheme = (lower == "localhost" || lower.hasPrefix("localhost:") || lower.hasPrefix("localhost/"))
                ? "http://"
                : "https://"
            guard let url = URL(string: scheme + trimmed), let host = url.host, !host.isEmpty else {
                return nil
            }
            return url
        }

        var components = URLComponents(string: "https://www.google.com/search")
        components?.queryItems = [URLQueryItem(name: "q", value: trimmed)]
        return components?.url
    }

    static func displayHost(for url: URL?) -> String {
        guard let url else { return "" }
        if let host = url.host, !host.isEmpty {
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        return url.absoluteString
    }
}

/// Resolves a desktop Safari User-Agent suffix that matches the host macOS
/// WebKit / Safari version so Google authentication does not flag a stale or
/// mismatched spoofed browser version.
enum CompanionBrowserUserAgentPolicy: Sendable {
    static let fallbackSafariVersion = "18.0"

    static func installedSafariVersion(
        safariBundlePath: String = "/Applications/Safari.app"
    ) -> String {
        if let bundle = Bundle(path: safariBundlePath),
           let raw = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
           let sanitized = sanitizedVersion(raw)
        {
            return sanitized
        }
        return fallbackSafariVersion
    }

    static func sanitizedVersion(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let allowed = CharacterSet(charactersIn: "0123456789.")
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              trimmed.first?.isNumber == true,
              trimmed.last?.isNumber == true,
              !trimmed.contains("..")
        else {
            return nil
        }
        return trimmed
    }

    static func applicationName(safariVersion: String = installedSafariVersion()) -> String {
        "Version/\(safariVersion) Safari/605.1.15"
    }
}

/// Validated clipboard payload forwarded from the companion `WKWebView`.
struct CompanionClipboardPayload: Equatable, Sendable {
    let text: String?
    let html: String?
}

/// Bridges Web Clipboard API writes (`navigator.clipboard.writeText` / `write`)
/// inside the companion `WKWebView` to macOS `NSPasteboard` when WebKit rejects
/// an embedded web page's copy attempt (for example, while focus was still in
/// the PDF pane or after an async click handler).
///
/// Architecture & security boundary:
/// - Stealth isolation: the `WKScriptMessageHandler` is registered exclusively in
///   `WKContentWorld.defaultClient`, never `.page`, so `window.webkit.messageHandlers`
///   is never exposed to web pages (matching native Safari and avoiding Google
///   embedded-WebView risk checks).
/// - Auth-host opt-out: Google authentication hosts (`accounts.google.com`,
///   `myaccount.google.com`, `accounts.youtube.com`) are skipped completely so no
///   prototype wrappers or listeners run during Google Sign-In.
/// - Write-only: never exposes clipboard contents back to web content.
/// - Gesture-gated in `.defaultClient`: the isolated relay tracks trusted user
///   gestures (`event.isTrusted` / `navigator.userActivation`) independently of
///   page JavaScript.
/// - Per-session token & opaque event channel: the native token stays exclusively
///   inside `.defaultClient`, and `.page` <-> `.defaultClient` communicate over
///   per-session randomized `MessageEvent` names without adding any `window` globals.
enum CompanionClipboardBridge {
    static let messageHandlerName = "yopdfClipboard"
    static let gestureWindowMilliseconds = 5_000
    static let maxPayloadUTF8Bytes = 10 * 1024 * 1024
    static let excludedAuthHosts: [String] = [
        "accounts.google.com",
        "myaccount.google.com",
        "accounts.youtube.com"
    ]

    static func isExcludedAuthHost(_ host: String?) -> Bool {
        guard let normalized = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !normalized.isEmpty
        else {
            return false
        }
        return excludedAuthHosts.contains { excluded in
            normalized == excluded || normalized.hasSuffix("." + excluded)
        }
    }

    /// Parses and validates a script message body from the injected bridge script.
    static func parsePayload(
        from body: Any,
        expectedToken: String
    ) -> CompanionClipboardPayload? {
        guard let dict = body as? [String: Any],
              let token = dict["token"] as? String,
              token == expectedToken
        else {
            return nil
        }

        let text = dict["text"] as? String
        let html = dict["html"] as? String
        guard text != nil || html != nil else { return nil }

        let totalBytes = (text?.utf8.count ?? 0) + (html?.utf8.count ?? 0)
        guard totalBytes <= maxPayloadUTF8Bytes else { return nil }

        return CompanionClipboardPayload(text: text, html: html)
    }

    /// Writes a validated payload to the given pasteboard.
    @discardableResult
    @MainActor
    static func write(
        _ payload: CompanionClipboardPayload,
        to pasteboard: NSPasteboard = .general
    ) -> Bool {
        guard payload.text != nil || payload.html != nil else { return false }
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        if let html = payload.html {
            item.setString(html, forType: .html)
        }
        if let text = payload.text {
            item.setString(text, forType: .string)
        }
        return pasteboard.writeObjects([item])
    }

    private static func escapeForJSString(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static var excludedHostCheckJS: String {
        let hostList = excludedAuthHosts
            .map { "\"\(escapeForJSString($0))\"" }
            .joined(separator: ", ")
        return """
          var host = (window.location && window.location.hostname || '').toLowerCase();
          var excludedHosts = [\(hostList)];
          for (var i = 0; i < excludedHosts.length; i++) {
            var excluded = excludedHosts[i];
            if (host === excluded || host.slice(-(excluded.length + 1)) === '.' + excluded) {
              return;
            }
          }
        """
    }

    /// Isolated-world (`WKContentWorld.defaultClient`) script that owns the native
    /// `WKScriptMessageHandler` token and trusted-gesture tracking, relaying
    /// fallback clipboard requests from the `.page` wrapper.
    static func clientRelayScriptSource(
        token: String,
        requestEventName: String,
        responseEventName: String
    ) -> String {
        let escapedToken = escapeForJSString(token)
        let escapedReq = escapeForJSString(requestEventName)
        let escapedRes = escapeForJSString(responseEventName)

        return """
        (function() {
        \(excludedHostCheckJS)
          var handlers = window.webkit && window.webkit.messageHandlers;
          var handler = handlers && handlers.\(messageHandlerName);
          if (!handler || typeof handler.postMessage !== 'function') { return; }

          var token = "\(escapedToken)";
          var reqEvent = "\(escapedReq)";
          var resEvent = "\(escapedRes)";
          var gestureWindowMs = \(gestureWindowMilliseconds);
          var postClipboardMessage = handler.postMessage.bind(handler);
          var lastTrustedGestureTime = 0;

          var recordGesture = function(event) {
            if (event && event.isTrusted) {
              lastTrustedGestureTime = Date.now();
            }
          };

          ['pointerdown', 'mousedown', 'mouseup', 'click', 'keydown', 'keyup'].forEach(function(type) {
            window.addEventListener(type, recordGesture, { capture: true, passive: true });
          });

          var hasRecentTrustedGesture = function() {
            if (navigator.userActivation && navigator.userActivation.isActive) {
              return true;
            }
            return lastTrustedGestureTime > 0 && (Date.now() - lastTrustedGestureTime) <= gestureWindowMs;
          };

          var replyToPage = function(id, ok) {
            try {
              window.dispatchEvent(new MessageEvent(resEvent, {
                data: JSON.stringify({ id: id, ok: !!ok })
              }));
            } catch (_) {}
          };

          window.addEventListener(reqEvent, function(event) {
            var raw = event && event.data;
            if (typeof raw !== 'string') { return; }
            var req;
            try {
              req = JSON.parse(raw);
            } catch (_) {
              return;
            }
            if (!req || typeof req.id !== 'string') { return; }
            if (!hasRecentTrustedGesture()) {
              replyToPage(req.id, false);
              return;
            }
            var message = { token: token };
            if (typeof req.text === 'string') { message.text = req.text; }
            if (typeof req.html === 'string') { message.html = req.html; }
            if (message.text === undefined && message.html === undefined) {
              replyToPage(req.id, false);
              return;
            }
            postClipboardMessage(message).then(function(ok) {
              replyToPage(req.id, !!ok);
            }, function() {
              replyToPage(req.id, false);
            });
          });
        })();
        """
    }

    /// Page-world (`WKContentWorld.page`) document-start script that wraps
    /// `Clipboard.prototype.writeText` and `Clipboard.prototype.write` without
    /// touching `window.webkit` or setting any properties on `window`.
    static func pageScriptSource(
        requestEventName: String,
        responseEventName: String
    ) -> String {
        let escapedReq = escapeForJSString(requestEventName)
        let escapedRes = escapeForJSString(responseEventName)

        return """
        (function() {
        \(excludedHostCheckJS)
          var clipboardProto = (window.Clipboard && window.Clipboard.prototype)
            || (navigator.clipboard && Object.getPrototypeOf(navigator.clipboard));
          if (!clipboardProto) { return; }

          var reqEvent = "\(escapedReq)";
          var resEvent = "\(escapedRes)";
          var nextId = 1;
          var pending = Object.create(null);

          window.addEventListener(resEvent, function(event) {
            var raw = event && event.data;
            if (typeof raw !== 'string') { return; }
            var res;
            try {
              res = JSON.parse(raw);
            } catch (_) {
              return;
            }
            if (!res || typeof res.id !== 'string') { return; }
            var entry = pending[res.id];
            if (!entry) { return; }
            delete pending[res.id];
            clearTimeout(entry.timer);
            if (res.ok) {
              entry.resolve();
            } else {
              entry.reject(new DOMException('Clipboard write rejected.', 'NotAllowedError'));
            }
          });

          var sendToNative = function(payload) {
            return new Promise(function(resolve, reject) {
              var id = String(nextId++);
              var timer = setTimeout(function() {
                if (pending[id]) {
                  delete pending[id];
                  reject(new DOMException('Clipboard write timed out.', 'NotAllowedError'));
                }
              }, 2000);
              pending[id] = { resolve: resolve, reject: reject, timer: timer };
              var message = { id: id };
              if (typeof payload.text === 'string') { message.text = payload.text; }
              if (typeof payload.html === 'string') { message.html = payload.html; }
              try {
                window.dispatchEvent(new MessageEvent(reqEvent, {
                  data: JSON.stringify(message)
                }));
              } catch (err) {
                delete pending[id];
                clearTimeout(timer);
                reject(err);
              }
            });
          };

          var origWriteText = typeof clipboardProto.writeText === 'function' ? clipboardProto.writeText : null;
          var origWrite = typeof clipboardProto.write === 'function' ? clipboardProto.write : null;

          clipboardProto.writeText = function(text) {
            var stringText = (text === undefined || text === null) ? '' : String(text);
            var fallback = function(err) {
              return sendToNative({ text: stringText }).catch(function() {
                throw err || new DOMException('Document is not focused.', 'NotAllowedError');
              });
            };

            if (!origWriteText) {
              return Promise.resolve().then(function() { return fallback(null); });
            }
            try {
              return Promise.resolve(origWriteText.call(this, stringText)).catch(fallback);
            } catch (err) {
              return Promise.resolve().then(function() { return fallback(err); });
            }
          };

          if (origWrite) {
            clipboardProto.write = function(items) {
              var fallback = function(err) {
                var itemArray = items ? Array.from(items) : [];
                if (itemArray.length === 0) {
                  throw err || new DOMException('No clipboard items provided.', 'NotAllowedError');
                }
                var item = itemArray[0];
                var types = Array.isArray(item && item.types) ? item.types : [];
                var hasPlain = types.indexOf('text/plain') !== -1;
                var hasHtml = types.indexOf('text/html') !== -1;
                if (!hasPlain && !hasHtml) {
                  throw err || new DOMException('Unsupported clipboard item types.', 'NotAllowedError');
                }
                var plainPromise = hasPlain
                  ? item.getType('text/plain').then(function(blob) { return blob.text(); })
                  : Promise.resolve(undefined);
                var htmlPromise = hasHtml
                  ? item.getType('text/html').then(function(blob) { return blob.text(); })
                  : Promise.resolve(undefined);

                return Promise.all([plainPromise, htmlPromise]).then(function(results) {
                  return sendToNative({ text: results[0], html: results[1] });
                }).catch(function() {
                  throw err || new DOMException('Document is not focused.', 'NotAllowedError');
                });
              };

              try {
                return Promise.resolve(origWrite.call(this, items)).catch(fallback);
              } catch (err) {
                return Promise.resolve().then(function() { return fallback(err); });
              }
            };
          }
        })();
        """
    }
}

/// Weak-referencing proxy to break the `WKUserContentController -> handler` retain cycle.
private final class WeakCompanionClipboardMessageHandler: NSObject, WKScriptMessageHandlerWithReply {
    weak var session: CompanionBrowserSession?

    init(session: CompanionBrowserSession) {
        self.session = session
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor (Any?, String?) -> Void
    ) {
        guard let session else {
            replyHandler(false, nil)
            return
        }
        let succeeded = session.handleClipboardBridgeMessage(message.body)
        replyHandler(succeeded, nil)
    }
}

/// Owns one window's lightweight companion `WKWebView` session.
///
/// The `WKWebView` is created lazily only when the user first opens the panel,
/// so normal offline PDF reading incurs zero WebKit process overhead. Closing
/// the panel keeps the instance alive for instant resume; `closeAndReleaseMemory()`
/// tears down the WebView and its WebContent process on demand.
@MainActor
final class CompanionBrowserSession: NSObject, ObservableObject {

    /// Deterministic UUID for macOS 14+ persistent `WKWebsiteDataStore(forIdentifier:)`.
    /// Keeps Google/Gemini login cookies persistent across launches while isolated to YoPDF.
    private static let persistentDataStoreID = UUID(uuidString: "9D3E6A41-6C74-4E53-9B3C-6F1A4B2E8C10")!

    #if DEBUG
    private static let logger = Logger(subsystem: "app.yopdf", category: "CompanionBrowser")
    #endif

    @Published var isPresented: Bool = false
    @Published var panelWidth: CGFloat
    @Published private(set) var currentURL: URL
    @Published var addressText: String
    @Published private(set) var pageTitle: String
    @Published private(set) var canGoBack: Bool = false
    @Published private(set) var canGoForward: Bool = false
    @Published private(set) var isLoading: Bool = false
    @Published private(set) var estimatedProgress: Double = 0
    @Published private(set) var isWebViewLoaded: Bool = false
    @Published private(set) var selectionToastMessage: String? = nil

    private let userDefaults: UserDefaults
    private let usePersistentDataStore: Bool
    private let clipboardWriter: @MainActor (CompanionClipboardPayload) -> Bool
    private let clipboardBridgeToken = UUID().uuidString
    private let clipboardRequestEventName = "yopdf-cb-req-\(UUID().uuidString.lowercased())"
    private let clipboardResponseEventName = "yopdf-cb-res-\(UUID().uuidString.lowercased())"
    private var backingWebView: WKWebView?
    private var kvoObservations: [NSKeyValueObservation] = []
    private var popupWindows: [ObjectIdentifier: NSWindow] = [:]
    private var toastDismissTask: Task<Void, Never>?

    var activePreset: CompanionBrowserPreset? {
        CompanionBrowserPreset.matching(url: currentURL)
    }

    init(
        initialPreset: CompanionBrowserPreset = .gemini,
        userDefaults: UserDefaults = .standard,
        usePersistentDataStore: Bool = true,
        clipboardWriter: @escaping @MainActor (CompanionClipboardPayload) -> Bool = { payload in
            CompanionClipboardBridge.write(payload)
        }
    ) {
        self.userDefaults = userDefaults
        self.usePersistentDataStore = usePersistentDataStore
        self.clipboardWriter = clipboardWriter
        let storedWidth = userDefaults.double(forKey: CompanionBrowserLayoutPolicy.widthDefaultsKey)
        self.panelWidth = storedWidth > 0 ? CGFloat(storedWidth) : CompanionBrowserLayoutPolicy.defaultWidth
        self.currentURL = initialPreset.url
        self.addressText = initialPreset.url.absoluteString
        self.pageTitle = initialPreset.title
        super.init()
    }

    deinit {
        toastDismissTask?.cancel()
    }

    // MARK: - Presentation & Lifecycle

    func toggle() {
        if isPresented {
            hide()
        } else {
            present()
        }
    }

    func present() {
        isPresented = true
        _ = ensureWebView()
        Task { @MainActor [weak self] in
            self?.focusWebView()
        }
    }

    /// Hides the drawer while keeping the live `WKWebView` warm so reopening
    /// resumes an active Gemini conversation instantaneously.
    func hide() {
        isPresented = false
    }

    /// Hides the drawer and destroys the underlying `WKWebView` to reclaim
    /// WebContent process memory.
    func closeAndReleaseMemory() {
        isPresented = false
        toastDismissTask?.cancel()
        selectionToastMessage = nil
        closeAllPopups()

        kvoObservations.removeAll()
        if let webView = backingWebView {
            webView.stopLoading()
            webView.configuration.userContentController.removeScriptMessageHandler(
                forName: CompanionClipboardBridge.messageHandlerName,
                contentWorld: .defaultClient
            )
            webView.configuration.userContentController.removeAllUserScripts()
            webView.navigationDelegate = nil
            webView.uiDelegate = nil
            webView.removeFromSuperview()
        }
        backingWebView = nil
        isWebViewLoaded = false
        canGoBack = false
        canGoForward = false
        isLoading = false
        estimatedProgress = 0
    }

    func updatePanelWidth(_ width: CGFloat, containerWidth: CGFloat) {
        let clamped = CompanionBrowserLayoutPolicy.clampedWidth(width, in: containerWidth)
        panelWidth = clamped
        userDefaults.set(Double(clamped), forKey: CompanionBrowserLayoutPolicy.widthDefaultsKey)
    }

    // MARK: - Navigation

    func selectPreset(_ preset: CompanionBrowserPreset) {
        currentURL = preset.url
        addressText = preset.url.absoluteString
        pageTitle = preset.title
        if isPresented || isWebViewLoaded {
            ensureWebView().load(URLRequest(url: preset.url))
        }
    }

    @discardableResult
    func navigate(toInput rawInput: String) -> Bool {
        guard let url = CompanionBrowserLayoutPolicy.normalizedURL(from: rawInput) else {
            return false
        }
        currentURL = url
        addressText = url.absoluteString
        let webView = ensureWebView()
        webView.load(URLRequest(url: url))
        return true
    }

    func goBack() {
        backingWebView?.goBack()
    }

    func goForward() {
        backingWebView?.goForward()
    }

    func reloadOrStop() {
        guard let webView = backingWebView else {
            _ = ensureWebView()
            return
        }
        if isLoading {
            webView.stopLoading()
        } else {
            webView.reload()
        }
    }

    func openInExternalBrowser() {
        NSWorkspace.shared.open(currentURL)
    }

    /// Copies user-selected PDF text to the pasteboard, reveals the companion panel,
    /// and focuses the web view so the user can press ⌘V immediately.
    func sendSelectedText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(trimmed, forType: .string)

        present()
        focusWebView()

        toastDismissTask?.cancel()
        selectionToastMessage = "Selection copied — press ⌘V to paste"
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.4))
            guard !Task.isCancelled else { return }
            self?.selectionToastMessage = nil
        }
    }

    func focusWebView() {
        guard let webView = backingWebView, let window = webView.window else { return }
        window.makeFirstResponder(webView)
    }

    // MARK: - Lazy WKWebView Creation

    func ensureWebView() -> WKWebView {
        if let existing = backingWebView {
            return existing
        }

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = usePersistentDataStore
            ? WKWebsiteDataStore(forIdentifier: Self.persistentDataStoreID)
            : .nonPersistent()
        configuration.applicationNameForUserAgent = CompanionBrowserUserAgentPolicy.applicationName()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true

        let userContentController = WKUserContentController()
        userContentController.addScriptMessageHandler(
            WeakCompanionClipboardMessageHandler(session: self),
            contentWorld: .defaultClient,
            name: CompanionClipboardBridge.messageHandlerName
        )
        let clientRelayScript = WKUserScript(
            source: CompanionClipboardBridge.clientRelayScriptSource(
                token: clipboardBridgeToken,
                requestEventName: clipboardRequestEventName,
                responseEventName: clipboardResponseEventName
            ),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false,
            in: .defaultClient
        )
        let pageClipboardScript = WKUserScript(
            source: CompanionClipboardBridge.pageScriptSource(
                requestEventName: clipboardRequestEventName,
                responseEventName: clipboardResponseEventName
            ),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false,
            in: .page
        )
        userContentController.addUserScript(clientRelayScript)
        userContentController.addUserScript(pageClipboardScript)
        configuration.userContentController = userContentController

        let webView = WKWebView(frame: .zero, configuration: configuration)
        #if DEBUG
        webView.isInspectable = true
        #endif
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.underPageBackgroundColor = .windowBackgroundColor

        backingWebView = webView
        isWebViewLoaded = true
        installObservations(on: webView)
        webView.load(URLRequest(url: currentURL))
        return webView
    }

    private func installObservations(on webView: WKWebView) {
        kvoObservations = [
            webView.observe(\.url, options: [.new]) { [weak self] view, _ in
                let newURL = view.url
                Task { @MainActor [weak self] in
                    guard let self, let newURL else { return }
                    self.currentURL = newURL
                    self.addressText = newURL.absoluteString
                }
            },
            webView.observe(\.title, options: [.new]) { [weak self] view, _ in
                let newTitle = view.title
                Task { @MainActor [weak self] in
                    guard let self, let newTitle, !newTitle.isEmpty else { return }
                    self.pageTitle = newTitle
                }
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] view, _ in
                let value = view.canGoBack
                Task { @MainActor [weak self] in
                    self?.canGoBack = value
                }
            },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] view, _ in
                let value = view.canGoForward
                Task { @MainActor [weak self] in
                    self?.canGoForward = value
                }
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self] view, _ in
                let value = view.isLoading
                Task { @MainActor [weak self] in
                    self?.isLoading = value
                }
            },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
                let value = view.estimatedProgress
                Task { @MainActor [weak self] in
                    self?.estimatedProgress = value
                }
            }
        ]
    }

    @discardableResult
    func handleClipboardBridgeMessage(_ body: Any) -> Bool {
        guard let payload = CompanionClipboardBridge.parsePayload(
            from: body,
            expectedToken: clipboardBridgeToken
        ) else {
            return false
        }
        return clipboardWriter(payload)
    }

    private func closeAllPopups() {
        let windows = Array(popupWindows.values)
        popupWindows.removeAll()
        for window in windows {
            window.close()
        }
    }
}

// MARK: - WKNavigationDelegate & WKUIDelegate

extension CompanionBrowserSession: WKNavigationDelegate, WKUIDelegate {

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        // Open OAuth / popup windows in a lightweight child window sharing the same
        // WKWebViewConfiguration so `window.opener` and Google Sign-In complete cleanly.
        if navigationAction.targetFrame == nil {
            let isLikelyPopup = (windowFeatures.width != nil || windowFeatures.height != nil)
                || (navigationAction.request.url?.host?.contains("accounts.google.com") == true)

            if isLikelyPopup {
                let popupWebView = WKWebView(frame: NSRect(x: 0, y: 0, width: 520, height: 680), configuration: configuration)
                #if DEBUG
                popupWebView.isInspectable = true
                #endif
                popupWebView.uiDelegate = self
                popupWebView.navigationDelegate = self

                let window = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: 520, height: 680),
                    styleMask: [.titled, .closable, .resizable],
                    backing: .buffered,
                    defer: false
                )
                window.title = "Sign In"
                window.contentView = popupWebView
                window.isReleasedWhenClosed = false
                window.center()
                window.makeKeyAndOrderFront(nil)

                popupWindows[ObjectIdentifier(popupWebView)] = window
                return popupWebView
            }

            if let url = navigationAction.request.url {
                webView.load(URLRequest(url: url))
            }
        }
        return nil
    }

    func webViewDidClose(_ webView: WKWebView) {
        let key = ObjectIdentifier(webView)
        if let window = popupWindows.removeValue(forKey: key) {
            window.close()
        }
    }

    #if DEBUG
    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        let nsError = error as NSError
        guard !(nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled) else {
            return
        }
        Self.logger.error(
            "Provisional navigation failed (url=\(webView.url?.absoluteString ?? "nil", privacy: .public)): \(error.localizedDescription, privacy: .public)"
        )
    }

    func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: Error
    ) {
        let nsError = error as NSError
        guard !(nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled) else {
            return
        }
        Self.logger.error(
            "Navigation failed (url=\(webView.url?.absoluteString ?? "nil", privacy: .public)): \(error.localizedDescription, privacy: .public)"
        )
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Self.logger.error(
            "WebContent process terminated (url=\(webView.url?.absoluteString ?? "nil", privacy: .public))"
        )
    }
    #endif

    func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor ([URL]?) -> Void
    ) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection

        if let window = webView.window {
            panel.beginSheetModal(for: window) { response in
                completionHandler(response == .OK ? panel.urls : nil)
            }
        } else {
            let response = panel.runModal()
            completionHandler(response == .OK ? panel.urls : nil)
        }
    }
}
