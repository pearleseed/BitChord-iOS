import BitChordCore
import Foundation

extension CanvasSpotifyTokenStore {

    // MARK: - Web-view harvest support

    /// The script the app's `WKWebView` injects at document start. It hooks `fetch` and `XHR`
    /// and reports raw `/api/token` response bodies to `bridge` (a `WKScriptMessageHandler`
    /// named `bridgeName`). Must run before the player's own bundle — inject at
    /// `.atDocumentStart`, and re-inject on navigation.
    public static func harvestHookScript(bridge bridgeName: String) -> String {
        """
        (function () {
          if (window.__bitchordTokenHook) return;
          window.__bitchordTokenHook = true;
          var report = function (body) {
            try { window.webkit.messageHandlers.\(bridgeName).postMessage(body); } catch (e) {}
          };
          var isToken = function (u) {
            try { return String(u).indexOf('/api/token') !== -1; } catch (e) { return false; }
          };
          var origFetch = window.fetch;
          if (origFetch) {
            window.fetch = function (input, init) {
              var url = (input && input.url) ? input.url : input;
              var result = origFetch.apply(this, arguments);
              if (isToken(url)) {
                try {
                  result.then(function (res) {
                    res.clone().text().then(report).catch(function () {});
                  }).catch(function () {});
                } catch (e) {}
              }
              return result;
            };
          }
          var origOpen = XMLHttpRequest.prototype.open;
          XMLHttpRequest.prototype.open = function (method, url) {
            this.__bitchordUrl = url;
            return origOpen.apply(this, arguments);
          };
          var origSend = XMLHttpRequest.prototype.send;
          XMLHttpRequest.prototype.send = function () {
            var xhr = this;
            try {
              xhr.addEventListener('load', function () {
                if (isToken(xhr.__bitchordUrl)) {
                  try { report(xhr.responseText); } catch (e) {}
                }
              });
            } catch (e) {}
            return origSend.apply(this, arguments);
          };
        })();
        """
    }

    /// Picks the logged-in token out of a raw `/api/token` response body, or nil when this
    /// isn't one to keep. The player also mints an anonymous token before the cookie takes
    /// effect; that one can't read canvases, so the harvester keeps waiting for the
    /// logged-in one.
    public static func harvestedToken(
        in payload: String, now: Date = Date(),
        defaultLifetime: TimeInterval = defaultTokenLifetime
    ) -> CanvasHarvestedToken? {
        guard !payload.isEmpty,
            let root = CanvasJSON.parse(payload)?.object,
            let token = root["accessToken"]?.string, !token.isEmpty
        else { return nil }
        if root["isAnonymous"]?.boolValue == true { return nil }
        // The default lifetime is for a response that doesn't say; one that says the token is
        // already expired is not a token to keep. The harvester keeps waiting for a fresh one.
        let expiresAt: Date
        if let millis = root["accessTokenExpirationTimestampMs"]?.millisValue {
            expiresAt = Date(timeIntervalSince1970: TimeInterval(millis) / 1000)
            if expiresAt <= now { return nil }
        } else {
            expiresAt = now.addingTimeInterval(defaultLifetime)
        }
        return CanvasHarvestedToken(
            token: token, expiresAt: expiresAt, clientId: root["clientId"]?.string)
    }
}

extension CanvasJSON {
    fileprivate var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        if case .string(let text) = self {
            return Bool(text.lowercased())
        }
        return nil
    }

    fileprivate var millisValue: Int64? {
        if case .number(let value) = self { return Int64(value) }
        if case .string(let text) = self { return Int64(text) }
        return nil
    }
}
