import Foundation

struct WebSessionBridgePolicy {
    static let supabaseStorageKey = "sb-rgqerimdxkthkcewqbbe-auth-token"

    static let origin = "https://maroowell.com"

    static func trustedURL(path raw: String) -> URL? {
        guard raw.hasPrefix("/"), !raw.hasPrefix("//"), !raw.contains("\\"),
              let url = URL(string: origin + raw), isTrusted(url),
              !url.pathComponents.contains("..") else { return nil }
        return url
    }

    static func isTrusted(_ url: URL?) -> Bool {
        guard let url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.percentEncodedHost?.lowercased() == "maroowell.com",
              components.user == nil, components.password == nil,
              components.port == nil || components.port == 443 else { return false }
        return true
    }

    static func bridgeJavaScript(payload: String) -> String {
        let quotedPayload = jsQuoted(payload)
        let quotedKey = jsQuoted(supabaseStorageKey)
        return """
        (function() {
          try {
            if (window !== window.top || location.protocol !== "https:" ||
                location.origin !== "\(origin)" || new URL(location.href).username ||
                new URL(location.href).password) return;
            const key = \(quotedKey);
            try { localStorage.removeItem(key); } catch (_) {}
            if (sessionStorage.getItem(key) === null) sessionStorage.setItem(key, \(quotedPayload));
          } catch (_) {}
        })();
        """
    }

    static func chromeJavaScript() -> String {
        """
        (function() {
          function tune() {
            try {
              const path = (location.pathname.endsWith('/') ? location.pathname.slice(0, -1) : location.pathname) || '/';
              let css = '';
              if (path === '/zipcode_search') css += 'header .brand,header .titleGroup{display:none!important}header{min-height:44px!important;height:auto!important;padding:6px 10px!important}';
              if (path === '/coupangRouteMap.html') css += '.title>a,.titleText{display:none!important}';
              if (path === '/coupang_camp') css += '.topbar .logo,.topbar .titleText,#btnMap{display:none!important}.topbar{min-height:48px!important}';
              if (path === '/coupang_camp_map') css += '.top .logo,.top .title{display:none!important}.app{grid-template-rows:48px 1fr!important}';
              if (path === '/coupang_freshbag') css += '.top .brand{display:none!important}';
              if (path === '/cleansing_history') css += '.top .logo,.top .title{display:none!important}';
              let style = document.getElementById('mw-ios-embed-style');
              if (!style) { style = document.createElement('style'); style.id = 'mw-ios-embed-style'; document.head.appendChild(style); }
              style.textContent = css;
            } catch (_) {}
          }
          if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', tune); else tune();
        })();
        """
    }

    static func jsQuoted(_ raw: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [raw], options: []),
              let json = String(data: data, encoding: .utf8),
              json.count >= 2 else { return "\"\"" }
        return String(json.dropFirst().dropLast())
    }
}
