import Foundation

for allowed in [
    "https://maroowell.com/",
    "https://MAROOWELL.com:443/coupangRouteMap.html?mw_app=1",
    "https://maroowell.com/maroowell_schedule?app_meta_upload=1"
] {
    precondition(WebSessionBridgePolicy.isTrusted(URL(string: allowed)))
}
for blocked in [
    "http://maroowell.com",
    "https://maroowell.com:8443/",
    "https://maroowell.com./",
    "https://www.maroowell.com/",
    "https://route.maroowell.com/",
    "https://maroowell.com.example.org/",
    "https://other.example@maroowell.com/",
    "https://maroowell.com@other.example/",
    "file:///maroowell.com",
    "about:blank"
] {
    precondition(!WebSessionBridgePolicy.isTrusted(URL(string: blocked)))
}
precondition(WebSessionBridgePolicy.trustedURL(path: "//other.example") == nil)
precondition(WebSessionBridgePolicy.trustedURL(path: "/coupangRouteMap.html?mw_app=1")?.query == "mw_app=1")
let script = WebSessionBridgePolicy.bridgeJavaScript(payload: "{}")
precondition(script.contains("window !== window.top"))
precondition(script.contains("location.origin !== \"https://maroowell.com\""))
precondition(script.contains("sessionStorage.setItem"))
precondition(!script.contains("localStorage.setItem"))
print("PASS WebView exact HTTPS origin and session-only storage")
