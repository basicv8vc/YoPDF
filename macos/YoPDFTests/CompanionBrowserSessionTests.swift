import WebKit
import XCTest
@testable import YoPDFCore

final class CompanionBrowserSessionTests: XCTestCase {

    // MARK: - URL Normalization

    func testNormalizedURLAcceptsHTTPSAndHTTP() {
        XCTAssertEqual(
            CompanionBrowserLayoutPolicy.normalizedURL(from: "https://gemini.google.com/app")?.absoluteString,
            "https://gemini.google.com/app"
        )
        XCTAssertEqual(
            CompanionBrowserLayoutPolicy.normalizedURL(from: "  http://localhost:8080/docs  ")?.absoluteString,
            "http://localhost:8080/docs"
        )
    }

    func testNormalizedURLPrependsHTTPSForBareDomains() {
        XCTAssertEqual(
            CompanionBrowserLayoutPolicy.normalizedURL(from: "arxiv.org/abs/2401.00001")?.absoluteString,
            "https://arxiv.org/abs/2401.00001"
        )
        XCTAssertEqual(
            CompanionBrowserLayoutPolicy.normalizedURL(from: "localhost:3000")?.absoluteString,
            "http://localhost:3000"
        )
    }

    func testNormalizedURLTurnsPlainQueriesIntoSearchURL() {
        let url = CompanionBrowserLayoutPolicy.normalizedURL(from: "attention is all you need")
        XCTAssertEqual(url?.host, "www.google.com")
        XCTAssertEqual(url?.path, "/search")
        let components = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        XCTAssertEqual(components?.queryItems?.first(where: { $0.name == "q" })?.value, "attention is all you need")
    }

    func testNormalizedURLRejectsUnsafeSchemesAndEmptyInput() {
        XCTAssertNil(CompanionBrowserLayoutPolicy.normalizedURL(from: ""))
        XCTAssertNil(CompanionBrowserLayoutPolicy.normalizedURL(from: "   \n  "))
        XCTAssertNil(CompanionBrowserLayoutPolicy.normalizedURL(from: "javascript:alert(1)"))
        XCTAssertNil(CompanionBrowserLayoutPolicy.normalizedURL(from: "file:///etc/passwd"))
        XCTAssertNil(CompanionBrowserLayoutPolicy.normalizedURL(from: "data:text/html,<h1>hi</h1>"))
    }

    func testDisplayHostStripsWWWPrefix() {
        XCTAssertEqual(
            CompanionBrowserLayoutPolicy.displayHost(for: URL(string: "https://www.arxiv.org/abs/1234")),
            "arxiv.org"
        )
        XCTAssertEqual(
            CompanionBrowserLayoutPolicy.displayHost(for: URL(string: "https://gemini.google.com/app")),
            "gemini.google.com"
        )
    }

    // MARK: - Width Clamping

    func testClampedWidthEnforcesMinAndMaxRatio() {
        XCTAssertEqual(CompanionBrowserLayoutPolicy.clampedWidth(100, in: 1200), 320)
        XCTAssertEqual(CompanionBrowserLayoutPolicy.clampedWidth(900, in: 1200), 720)
        XCTAssertEqual(CompanionBrowserLayoutPolicy.clampedWidth(450, in: 1200), 450)
    }

    func testClampedWidthHandlesNarrowContainerGracefully() {
        XCTAssertEqual(CompanionBrowserLayoutPolicy.clampedWidth(420, in: 400), 240)
        XCTAssertEqual(CompanionBrowserLayoutPolicy.clampedWidth(.nan, in: 1000), 420)
    }

    func testReaderWidthComplementsCompanionPanelWithoutOverflow() {
        // Hidden panel leaves the full container width for the reader.
        XCTAssertEqual(
            CompanionBrowserLayoutPolicy.readerWidth(in: 1100, panelWidth: 420, isPresented: false),
            1100
        )

        // Default 1100pt window + 420pt companion panel -> 680pt reader column.
        let defaultReader = CompanionBrowserLayoutPolicy.readerWidth(in: 1100, panelWidth: 420, isPresented: true)
        let defaultPanel = CompanionBrowserLayoutPolicy.clampedWidth(420, in: 1100)
        XCTAssertEqual(defaultReader, 680)
        XCTAssertEqual(defaultReader + defaultPanel, 1100)

        // Narrow 900pt window with wide proposed panel clamps panel to 60% (540pt) and leaves 360pt.
        let narrowReader = CompanionBrowserLayoutPolicy.readerWidth(in: 900, panelWidth: 700, isPresented: true)
        let narrowPanel = CompanionBrowserLayoutPolicy.clampedWidth(700, in: 900)
        XCTAssertEqual(narrowPanel, 540)
        XCTAssertEqual(narrowReader, 360)
        XCTAssertEqual(narrowReader + narrowPanel, 900)

        // Invalid container widths return 0 safely.
        XCTAssertEqual(
            CompanionBrowserLayoutPolicy.readerWidth(in: 0, panelWidth: 420, isPresented: true),
            0
        )
        XCTAssertEqual(
            CompanionBrowserLayoutPolicy.readerWidth(in: .nan, panelWidth: 420, isPresented: true),
            0
        )
    }

    // MARK: - Preset Matching

    func testPresetMatchingRecognizesBuiltInHosts() {
        XCTAssertEqual(
            CompanionBrowserPreset.matching(url: URL(string: "https://gemini.google.com/app/123")),
            .gemini
        )
        XCTAssertEqual(
            CompanionBrowserPreset.matching(url: URL(string: "https://chatgpt.com/c/abc")),
            .chatgpt
        )
        XCTAssertEqual(
            CompanionBrowserPreset.matching(url: URL(string: "https://claude.ai/new")),
            .claude
        )
        XCTAssertEqual(
            CompanionBrowserPreset.matching(url: URL(string: "https://arxiv.org/pdf/2301.00001")),
            .arxiv
        )
        XCTAssertNil(CompanionBrowserPreset.matching(url: URL(string: "https://example.com")))
    }

    // MARK: - Session Lazy Lifecycle & Memory Release

    @MainActor
    func testSessionIsLazyUntilFirstPresentAndSurvivesHideUntilReleased() {
        let suiteName = "app.yopdf.tests.companion.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let session = CompanionBrowserSession(
            initialPreset: .gemini,
            userDefaults: defaults,
            usePersistentDataStore: false
        )

        XCTAssertFalse(session.isPresented)
        XCTAssertFalse(session.isWebViewLoaded)
        XCTAssertEqual(session.currentURL, CompanionBrowserPreset.gemini.url)

        session.present()
        XCTAssertTrue(session.isPresented)
        XCTAssertTrue(session.isWebViewLoaded)

        // Hiding preserves the warm WKWebView instance for instant reopen.
        session.hide()
        XCTAssertFalse(session.isPresented)
        XCTAssertTrue(session.isWebViewLoaded)

        // Releasing memory tears down the WKWebView instance.
        session.closeAndReleaseMemory()
        XCTAssertFalse(session.isPresented)
        XCTAssertFalse(session.isWebViewLoaded)
    }

    @MainActor
    func testSessionPersistsClampedPanelWidth() {
        let suiteName = "app.yopdf.tests.companion.width.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let session = CompanionBrowserSession(
            userDefaults: defaults,
            usePersistentDataStore: false
        )
        session.updatePanelWidth(510, containerWidth: 1200)
        XCTAssertEqual(session.panelWidth, 510)

        let reloaded = CompanionBrowserSession(
            userDefaults: defaults,
            usePersistentDataStore: false
        )
        XCTAssertEqual(reloaded.panelWidth, 510)
    }

    @MainActor
    func testSessionRejectsUnsafeNavigationInput() {
        let suiteName = "app.yopdf.tests.companion.nav.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let session = CompanionBrowserSession(
            userDefaults: defaults,
            usePersistentDataStore: false
        )
        XCTAssertFalse(session.navigate(toInput: "javascript:alert(1)"))
        XCTAssertFalse(session.isWebViewLoaded)
        XCTAssertEqual(session.currentURL, CompanionBrowserPreset.gemini.url)
    }

    // MARK: - Clipboard Bridge

    func testClipboardBridgeParsesValidTextAndHTMLPayloads() {
        let token = "test-token-123"

        let textOnly = CompanionClipboardBridge.parsePayload(
            from: ["token": token, "text": "https://github.com/marin-community/levanter"],
            expectedToken: token
        )
        XCTAssertEqual(
            textOnly,
            CompanionClipboardPayload(text: "https://github.com/marin-community/levanter", html: nil)
        )

        let htmlOnly = CompanionClipboardBridge.parsePayload(
            from: ["token": token, "html": "<p>Hello</p>"],
            expectedToken: token
        )
        XCTAssertEqual(
            htmlOnly,
            CompanionClipboardPayload(text: nil, html: "<p>Hello</p>")
        )

        let rich = CompanionClipboardBridge.parsePayload(
            from: ["token": token, "text": "Hello", "html": "<b>Hello</b>"],
            expectedToken: token
        )
        XCTAssertEqual(
            rich,
            CompanionClipboardPayload(text: "Hello", html: "<b>Hello</b>")
        )
    }

    func testClipboardBridgeRejectsInvalidTokenEmptyAndOversizedPayloads() {
        let token = "expected-token"

        // Wrong or missing token.
        XCTAssertNil(CompanionClipboardBridge.parsePayload(
            from: ["token": "wrong-token", "text": "hello"],
            expectedToken: token
        ))
        XCTAssertNil(CompanionClipboardBridge.parsePayload(
            from: ["text": "hello"],
            expectedToken: token
        ))

        // Non-dictionary body or missing text/html fields.
        XCTAssertNil(CompanionClipboardBridge.parsePayload(from: "hello", expectedToken: token))
        XCTAssertNil(CompanionClipboardBridge.parsePayload(
            from: ["token": token],
            expectedToken: token
        ))

        // Oversized payload exceeds maxPayloadUTF8Bytes.
        let oversized = String(repeating: "a", count: CompanionClipboardBridge.maxPayloadUTF8Bytes + 1)
        XCTAssertNil(CompanionClipboardBridge.parsePayload(
            from: ["token": token, "text": oversized],
            expectedToken: token
        ))
    }

    @MainActor
    func testClipboardBridgeWritesTextAndHTMLToDisposablePasteboard() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let payload = CompanionClipboardPayload(
            text: "Levanter #1203",
            html: "<a href=\"https://github.com/marin-community/levanter\">Levanter #1203</a>"
        )
        XCTAssertTrue(CompanionClipboardBridge.write(payload, to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), payload.text)
        XCTAssertEqual(pasteboard.string(forType: .html), payload.html)

        // Empty payload with neither text nor html is rejected without crashing.
        XCTAssertFalse(CompanionClipboardBridge.write(
            CompanionClipboardPayload(text: nil, html: nil),
            to: pasteboard
        ))
    }

    @MainActor
    func testSessionInstallsClipboardScriptAndReleasesWithoutRetainCycle() {
        let suiteName = "app.yopdf.tests.companion.clipboard.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var writtenPayloads: [CompanionClipboardPayload] = []
        weak var weakSession: CompanionBrowserSession?

        autoreleasepool {
            let session = CompanionBrowserSession(
                initialPreset: .chatgpt,
                userDefaults: defaults,
                usePersistentDataStore: false,
                clipboardWriter: { payload in
                    writtenPayloads.append(payload)
                    return true
                }
            )
            weakSession = session

            let webView = session.ensureWebView()
            XCTAssertEqual(webView.configuration.userContentController.userScripts.count, 2)
            XCTAssertEqual(
                webView.configuration.applicationNameForUserAgent,
                CompanionBrowserUserAgentPolicy.applicationName()
            )
            XCTAssertTrue(webView.customUserAgent?.isEmpty ?? true)

            // Reject forged message with invalid token.
            XCTAssertFalse(session.handleClipboardBridgeMessage(["token": "forged", "text": "nope"]))
            XCTAssertTrue(writtenPayloads.isEmpty)

            session.closeAndReleaseMemory()
            XCTAssertEqual(webView.configuration.userContentController.userScripts.count, 0)
        }

        XCTAssertNil(weakSession, "WKUserContentController must not strongly retain CompanionBrowserSession.")
    }

    // MARK: - Safari UA Policy & Stealth Isolation

    func testUserAgentPolicySanitizesVersionsAndBuildsSafariSuffix() {
        XCTAssertEqual(CompanionBrowserUserAgentPolicy.sanitizedVersion("27.2"), "27.2")
        XCTAssertEqual(CompanionBrowserUserAgentPolicy.sanitizedVersion(" 18.3.1 \n"), "18.3.1")
        XCTAssertNil(CompanionBrowserUserAgentPolicy.sanitizedVersion(""))
        XCTAssertNil(CompanionBrowserUserAgentPolicy.sanitizedVersion("27..2"))
        XCTAssertNil(CompanionBrowserUserAgentPolicy.sanitizedVersion("27.2 beta"))
        XCTAssertNil(CompanionBrowserUserAgentPolicy.sanitizedVersion(".27"))

        XCTAssertEqual(
            CompanionBrowserUserAgentPolicy.installedSafariVersion(safariBundlePath: "/nonexistent/Safari.app"),
            CompanionBrowserUserAgentPolicy.fallbackSafariVersion
        )
        XCTAssertEqual(
            CompanionBrowserUserAgentPolicy.applicationName(safariVersion: "27.2"),
            "Version/27.2 Safari/605.1.15"
        )
    }

    func testClipboardBridgeExcludesGoogleAuthHostsOnly() {
        XCTAssertTrue(CompanionClipboardBridge.isExcludedAuthHost("accounts.google.com"))
        XCTAssertTrue(CompanionClipboardBridge.isExcludedAuthHost("ACCOUNTS.GOOGLE.COM"))
        XCTAssertTrue(CompanionClipboardBridge.isExcludedAuthHost("sub.accounts.google.com"))
        XCTAssertTrue(CompanionClipboardBridge.isExcludedAuthHost("myaccount.google.com"))
        XCTAssertTrue(CompanionClipboardBridge.isExcludedAuthHost("accounts.youtube.com"))

        XCTAssertFalse(CompanionClipboardBridge.isExcludedAuthHost("gemini.google.com"))
        XCTAssertFalse(CompanionClipboardBridge.isExcludedAuthHost("chatgpt.com"))
        XCTAssertFalse(CompanionClipboardBridge.isExcludedAuthHost("claude.ai"))
        XCTAssertFalse(CompanionClipboardBridge.isExcludedAuthHost("evil-accounts.google.com"))
        XCTAssertFalse(CompanionClipboardBridge.isExcludedAuthHost(nil))
    }

    @MainActor
    func testWebViewHidesWebKitMessageHandlersFromPageWorldAndSkipsGoogleAuthHost() async throws {
        let suiteName = "app.yopdf.tests.companion.stealth.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let session = CompanionBrowserSession(
            initialPreset: .gemini,
            userDefaults: defaults,
            usePersistentDataStore: false
        )
        defer { session.closeAndReleaseMemory() }

        let webView = session.ensureWebView()
        webView.stopLoading()

        // Load a disposable local HTML string with an accounts.google.com base URL so
        // the document-start scripts observe hostname == "accounts.google.com" without network IO.
        let loadExpectation = expectation(description: "accounts.google.com HTML loaded")
        final class LoadDelegate: NSObject, WKNavigationDelegate {
            let onFinish: @MainActor () -> Void
            init(onFinish: @escaping @MainActor () -> Void) { self.onFinish = onFinish }
            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
                onFinish()
            }
        }
        let loadDelegate = LoadDelegate { loadExpectation.fulfill() }
        webView.navigationDelegate = loadDelegate
        webView.loadHTMLString(
            "<!doctype html><html><body>auth</body></html>",
            baseURL: URL(string: "https://accounts.google.com/v3/signin")
        )
        await fulfillment(of: [loadExpectation], timeout: 10)

        let inspection = try await webView.evaluateJavaScript("""
            ({
                userAgent: navigator.userAgent,
                hasWebkitMessageHandlers: !!(window.webkit && window.webkit.messageHandlers),
                hasBridgeGlobal: ('__yopdfClipboardBridgeInstalled' in window),
                writeTextSource: (window.Clipboard && window.Clipboard.prototype && window.Clipboard.prototype.writeText)
                    ? String(window.Clipboard.prototype.writeText)
                    : ''
            })
        """) as? [String: Any]

        let userAgent = try XCTUnwrap(inspection?["userAgent"] as? String)
        XCTAssertTrue(
            userAgent.contains(CompanionBrowserUserAgentPolicy.applicationName()),
            "Expected Safari UA suffix in navigator.userAgent, got: \(userAgent)"
        )
        XCTAssertEqual(inspection?["hasWebkitMessageHandlers"] as? Bool, false)
        XCTAssertEqual(inspection?["hasBridgeGlobal"] as? Bool, false)

        if let writeTextSource = inspection?["writeTextSource"] as? String, !writeTextSource.isEmpty {
            XCTAssertTrue(
                writeTextSource.contains("[native code]"),
                "accounts.google.com must keep native Clipboard.prototype.writeText untouched, got: \(writeTextSource)"
            )
        }
    }

    @MainActor
    func testMessageEventBridgeCrossesPageToDefaultClientWorld() async throws {
        let suiteName = "app.yopdf.tests.companion.worldbridge.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var writtenPayloads: [CompanionClipboardPayload] = []
        let session = CompanionBrowserSession(
            initialPreset: .chatgpt,
            userDefaults: defaults,
            usePersistentDataStore: false,
            clipboardWriter: { payload in
                writtenPayloads.append(payload)
                return true
            }
        )
        defer { session.closeAndReleaseMemory() }

        let webView = session.ensureWebView()
        webView.stopLoading()

        let loadExpectation = expectation(description: "chatgpt.com HTML loaded")
        final class LoadDelegate: NSObject, WKNavigationDelegate {
            let onFinish: @MainActor () -> Void
            init(onFinish: @escaping @MainActor () -> Void) { self.onFinish = onFinish }
            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
                onFinish()
            }
        }
        let loadDelegate = LoadDelegate { loadExpectation.fulfill() }
        webView.navigationDelegate = loadDelegate
        webView.loadHTMLString(
            "<!doctype html><html><body>chat</body></html>",
            baseURL: URL(string: "https://chatgpt.com/")
        )
        await fulfillment(of: [loadExpectation], timeout: 10)

        // Confirm `.page` still sees no window.webkit.messageHandlers on chatgpt.com,
        // while `.defaultClient` has the handler and `.page` wrapped Clipboard.prototype.writeText.
        let pageCheck = try await webView.evaluateJavaScript("""
            ({
                hasWebkitMessageHandlers: !!(window.webkit && window.webkit.messageHandlers),
                hasBridgeGlobal: ('__yopdfClipboardBridgeInstalled' in window),
                writeTextIsNative: (window.Clipboard && window.Clipboard.prototype && window.Clipboard.prototype.writeText)
                    ? String(window.Clipboard.prototype.writeText).includes('[native code]')
                    : true
            })
        """) as? [String: Any]

        XCTAssertEqual(pageCheck?["hasWebkitMessageHandlers"] as? Bool, false)
        XCTAssertEqual(pageCheck?["hasBridgeGlobal"] as? Bool, false)
        XCTAssertEqual(pageCheck?["writeTextIsNative"] as? Bool, false)

        let clientHasHandler = try await webView.callAsyncJavaScript(
            "return !!(window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.yopdfClipboard);",
            arguments: [:],
            in: nil,
            contentWorld: .defaultClient
        ) as? Bool
        XCTAssertEqual(clientHasHandler, true)

        // Prove MessageEvent string payloads actually traverse .page <-> .defaultClient
        // in this WebKit runtime (not stripped across isolated worlds).
        _ = try await webView.callAsyncJavaScript(
            """
            window.addEventListener('yopdf-test-ping', function(e) {
                window.dispatchEvent(new MessageEvent('yopdf-test-pong', { data: 'echo:' + e.data }));
            }, { once: true });
            """,
            arguments: [:],
            in: nil,
            contentWorld: .defaultClient
        )
        let roundTrip = try await webView.callAsyncJavaScript(
            """
            return await new Promise(function(resolve) {
                var timer = setTimeout(function() { resolve('timeout'); }, 1000);
                window.addEventListener('yopdf-test-pong', function(e) {
                    clearTimeout(timer);
                    resolve(e.data);
                }, { once: true });
                window.dispatchEvent(new MessageEvent('yopdf-test-ping', { data: 'payload-123' }));
            });
            """,
            arguments: [:],
            in: nil,
            contentWorld: .page
        ) as? String
        XCTAssertEqual(roundTrip, "echo:payload-123")

        // Trigger the fallback path without touching NSPasteboard.general: invoking
        // Clipboard.prototype.writeText with an invalid receiver causes native origWriteText
        // to reject/throw, exercising the full .page -> .defaultClient -> native clipboardWriter
        // round-trip (callAsyncJavaScript supplies active user activation).
        let fallbackOutcome = try await webView.callAsyncJavaScript(
            """
            try {
                await window.Clipboard.prototype.writeText.call({}, 'bridged-from-page-world');
                return 'resolved';
            } catch (err) {
                return (err && err.name) || 'error';
            }
            """,
            arguments: [:],
            in: nil,
            contentWorld: .page
        ) as? String
        XCTAssertEqual(fallbackOutcome, "resolved")
        XCTAssertEqual(
            writtenPayloads,
            [CompanionClipboardPayload(text: "bridged-from-page-world", html: nil)]
        )
    }

    @MainActor
    func testWebViewKeepsDefaultDrawsBackgroundEnabled() {
        let suiteName = "app.yopdf.tests.companion.bg.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let session = CompanionBrowserSession(
            initialPreset: .gemini,
            userDefaults: defaults,
            usePersistentDataStore: false
        )
        defer { session.closeAndReleaseMemory() }

        let webView = session.ensureWebView()
        webView.stopLoading()

        // Disabling private `drawsBackground` on macOS WKWebView causes magenta
        // compositing tile artifacts during cross-origin navigation (e.g. Google Sign-In).
        XCTAssertEqual(webView.value(forKey: "drawsBackground") as? Bool, true)
        XCTAssertNotNil(webView.underPageBackgroundColor)
    }
}
