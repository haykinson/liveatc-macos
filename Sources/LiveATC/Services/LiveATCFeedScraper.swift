import Foundation
import WebKit

@MainActor
public class LiveATCFeedScraper: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<(feeds: [ATCFeed], metar: String?), Error>?
    private var timeoutTask: Task<Void, Never>?
    
    public override init() {
        super.init()
    }
    
    public func fetchFeeds(for icao: String) async throws -> (feeds: [ATCFeed], metar: String?) {
        let cleanIcao = icao.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: "https://www.liveatc.net/search/?icao=\(cleanIcao)") else {
            throw URLError(.badURL)
        }
        
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            
            let config = WKWebViewConfiguration()
            let wv = WKWebView(frame: .zero, configuration: config)
            wv.navigationDelegate = self
            self.webView = wv
            
            // Timeout after 10 seconds
            self.timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                if !Task.isCancelled {
                    self?.finishWithError(URLError(.timedOut))
                }
            }
            
            var request = URLRequest(url: url)
            request.timeoutInterval = 10.0
            wv.load(request)
        }
    }
    
    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let js = #"""
        (function() {
            var tables = Array.from(document.querySelectorAll("table.body, table"));
            var feeds = [];
            var seenMounts = new Set();
            
            tables.forEach(table => {
                var plsLink = table.querySelector("a[href*='.pls']");
                var popupLink = table.querySelector("a[onclick*='myHTML5Popup']");
                
                var mount = null;
                if (plsLink) {
                    var m = plsLink.href.match(/\/play\/([a-zA-Z0-9_-]+)\.pls/);
                    if (m && m[1]) mount = m[1];
                } else if (popupLink) {
                    var m = popupLink.getAttribute("onclick").match(/myHTML5Popup\('([^']+)'/);
                    if (m && m[1]) mount = m[1];
                }
                
                if (!mount || seenMounts.has(mount)) return;
                seenMounts.add(mount);
                
                var nameEl = table.querySelector("td[bgcolor='lightblue'] strong, strong");
                var feedName = nameEl ? nameEl.innerText.trim() : mount;
                var isUp = table.innerText.includes("UP");
                
                var freqs = [];
                var next = table.nextElementSibling;
                while (next && next.tagName !== "TABLE" && !next.querySelector("table")) {
                    next = next.nextElementSibling;
                }
                if (next && next.tagName === "TABLE") {
                    var rows = Array.from(next.querySelectorAll("tr"));
                    rows.forEach(r => {
                        var cells = Array.from(r.querySelectorAll("td"));
                        if (cells.length >= 2) {
                            var freq = cells[1].innerText.trim();
                            if (freq && !freq.toLowerCase().includes("frequency")) {
                                freqs.push(freq);
                            }
                        }
                    });
                }
                
                var freqStr = freqs.length > 0 ? freqs.join(" / ") + " MHz" : null;
                
                var type = "Tower";
                var lower = feedName.toLowerCase();
                if (lower.includes("atis")) {
                    type = "ATIS";
                } else if ((lower.includes("ground") || lower.includes("gnd")) && !lower.includes("tower") && !lower.includes("twr")) {
                    type = "Ground";
                } else if (lower.includes("approach") || lower.includes("app") || lower.includes("arrival") || lower.includes("arr")) {
                    type = "Approach";
                } else if (lower.includes("departure") || lower.includes("dep")) {
                    type = "Departure";
                } else if (lower.includes("clearance") || lower.includes("del") || lower.includes("delivery")) {
                    type = "Clearance";
                } else if (lower.includes("center") || lower.includes("artcc") || lower.includes("ctr")) {
                    type = "Center";
                } else if (lower.includes("tower") || lower.includes("twr")) {
                    type = "Tower";
                } else if (lower.includes("guard") || lower.includes("emergency") || lower.includes("unicom") || lower.includes("multicom") || lower.includes("ctaf")) {
                    type = "General";
                }
                
                feeds.push({
                    id: mount,
                    name: feedName,
                    mount: mount,
                    type: type,
                    frequency: freqStr,
                    streamUrl: "https://d.liveatc.net/" + mount,
                    isUp: isUp
                });
            });
            
            var metar = null;
            var bodyText = document.body.innerText;
            var metarMatch = bodyText.match(/METAR Weather:\s*([A-Z0-9\s\/]+)(?=\n|$)/);
            if (metarMatch && metarMatch[1]) {
                metar = metarMatch[1].trim();
            }
            
            return JSON.stringify({ feeds: feeds, metar: metar });
        })()
        """#
        
        webView.evaluateJavaScript(js) { [weak self] res, err in
            guard let self = self else { return }
            if let err = err {
                self.finishWithError(err)
                return
            }
            guard let jsonStr = res as? String,
                  let data = jsonStr.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                self.finishWithSuccess(([], nil))
                return
            }
            
            let rawFeeds = (obj["feeds"] as? [[String: Any]]) ?? []
            let metar = obj["metar"] as? String
            
            var parsedFeeds: [ATCFeed] = []
            for rf in rawFeeds {
                guard let mount = rf["mount"] as? String, !mount.isEmpty else { continue }
                let name = (rf["name"] as? String) ?? mount
                let typeStr = (rf["type"] as? String) ?? "General"
                let freq = rf["frequency"] as? String
                let streamUrl = (rf["streamUrl"] as? String) ?? "https://d.liveatc.net/\(mount)"
                
                let feedType = FeedType(rawValue: typeStr) ?? .general
                let feed = ATCFeed(
                    id: mount,
                    name: name,
                    mount: mount,
                    type: feedType,
                    frequency: freq,
                    streamUrl: streamUrl,
                    isCustom: false
                )
                parsedFeeds.append(feed)
            }
            
            self.finishWithSuccess((parsedFeeds, metar))
        }
    }
    
    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finishWithError(error)
    }
    
    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finishWithError(error)
    }
    
    private func finishWithSuccess(_ result: (feeds: [ATCFeed], metar: String?)) {
        timeoutTask?.cancel()
        timeoutTask = nil
        webView = nil
        continuation?.resume(returning: result)
        continuation = nil
    }
    
    private func finishWithError(_ error: Error) {
        timeoutTask?.cancel()
        timeoutTask = nil
        webView = nil
        continuation?.resume(throwing: error)
        continuation = nil
    }
}
