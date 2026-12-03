import AppKit

struct TabInfo {
    var url: String?
    var title: String?
    var denied = false
}

/// Talks to Chrome / Safari over AppleScript on a background queue
/// (the first call triggers macOS's "Blobby wants to control Chrome" prompt).
final class BrowserBridge {
    static let chrome = "com.google.Chrome"
    static let safari = "com.apple.Safari"
    static func isBrowser(_ id: String) -> Bool { id == chrome || id == safari }

    private let queue = DispatchQueue(label: "blobby.applescript")

    private static func readScript(_ id: String) -> String {
        if id == safari {
            return """
            tell application "Safari"
              if (count of windows) = 0 then return ""
              set t to current tab of front window
              return (URL of t) & linefeed & (name of t)
            end tell
            """
        }
        return """
        tell application "Google Chrome"
          if (count of windows) = 0 then return ""
          set t to active tab of front window
          return (URL of t) & linefeed & (title of t)
        end tell
        """
    }

    private static func closeScript(_ id: String) -> String {
        id == safari
            ? "tell application \"Safari\" to close current tab of front window"
            : "tell application \"Google Chrome\" to close active tab of front window"
    }

    private static func run(_ source: String) -> (out: String?, error: Int?) {
        var err: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&err)
        if let err { return (nil, err[NSAppleScript.errorNumber] as? Int ?? -1) }
        return (result?.stringValue, nil)
    }

    private static func parse(_ out: String?) -> (String?, String?) {
        guard let out, !out.isEmpty else { return (nil, nil) }
        let parts = out.components(separatedBy: "\n")
        return (parts.first, parts.count > 1 ? parts.dropFirst().joined(separator: " ") : nil)
    }

    func activeTab(_ id: String, done: @escaping (TabInfo) -> Void) {
        let src = Self.readScript(id)
        queue.async {
            let r = Self.run(src)
            let (url, title) = Self.parse(r.out)
            let info = TabInfo(url: url, title: title, denied: r.error == -1743)
            DispatchQueue.main.async { done(info) }
        }
    }

    struct TabRef { var window: Int; var tab: Int; var url: String; var title: String }

    /// The last ~3000 characters of the front tab's visible text (the latest chat messages).
    /// Needs "Allow JavaScript from Apple Events" turned on in the browser; `blocked` = it's off.
    func pageText(_ id: String, done: @escaping (_ text: String?, _ blocked: Bool) -> Void) {
        let js = "(document.body && document.body.innerText || '').slice(-3000)"
        let src = id == Self.safari
            ? "tell application \"Safari\" to do JavaScript \"\(js)\" in current tab of front window"
            : "tell application \"Google Chrome\" to execute active tab of front window javascript \"\(js)\""
        queue.async {
            var err: NSDictionary?
            let out = NSAppleScript(source: src)?.executeAndReturnError(&err)
            let msg = (err?[NSAppleScript.errorMessage] as? String ?? "").lowercased()
            let blocked = err != nil && (msg.contains("javascript") || msg.contains("apple events"))
            let text = err == nil ? out?.stringValue : nil
            DispatchQueue.main.async { done(text, blocked) }
        }
    }

    /// Every tab in every window, but only if that browser is already running (never launches it).
    func allTabs(_ id: String, done: @escaping ([TabRef]) -> Void) {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty == false else { done([]); return }
        let app = id == Self.safari ? "Safari" : "Google Chrome"
        let titleProp = id == Self.safari ? "name" : "title"
        // the separator is made outside the tell block: inside it, `tab` means a browser tab, not a tab character
        let src = """
        set sep to character id 9
        tell application "\(app)"
          set out to ""
          repeat with w from 1 to count of windows
            repeat with t from 1 to count of tabs of window w
              set out to out & w & sep & t & sep & (URL of tab t of window w) & sep & (\(titleProp) of tab t of window w) & linefeed
            end repeat
          end repeat
          return out
        end tell
        """
        queue.async {
            let out = Self.run(src).out ?? ""
            let tabs: [TabRef] = out.components(separatedBy: "\n").compactMap { line in
                let f = line.components(separatedBy: "\t")
                guard f.count >= 3, let w = Int(f[0]), let t = Int(f[1]) else { return nil }
                return TabRef(window: w, tab: t, url: f[2], title: f.count > 3 ? f[3] : "")
            }
            DispatchQueue.main.async { done(tabs) }
        }
    }

    /// Close these tabs (highest index first so the others don't shift), each only if its URL still matches.
    func close(_ id: String, tabs: [TabRef], done: @escaping (Int) -> Void) {
        let app = id == Self.safari ? "Safari" : "Google Chrome"
        let sorted = tabs.sorted { ($0.window, $0.tab) > ($1.window, $1.tab) }
        queue.async {
            var closed = 0
            for t in sorted {
                let esc = t.url.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                let src = "tell application \"\(app)\" to if (URL of tab \(t.tab) of window \(t.window)) is \"\(esc)\" then close tab \(t.tab) of window \(t.window)"
                if Self.run(src).error == nil { closed += 1 }
            }
            DispatchQueue.main.async { done(closed) }
        }
    }

    /// Closes the front tab only if it's still on `host` (you may have switched in the meantime).
    func closeTab(_ id: String, ifHost host: String?, done: @escaping (Bool) -> Void) {
        let read = Self.readScript(id), close = Self.closeScript(id)
        queue.async {
            let (url, _) = Self.parse(Self.run(read).out)
            var h = url.flatMap { URL(string: $0)?.host?.lowercased() }
            if let x = h, x.hasPrefix("www.") { h = String(x.dropFirst(4)) }
            var closed = false
            if h == host { closed = Self.run(close).error == nil }
            DispatchQueue.main.async { done(closed) }
        }
    }
}

enum WindowInfo {
    /// Frontmost normal window of `pid`, in Cocoa (bottom-left origin) coordinates.
    static func frontWindow(pid: pid_t) -> NSRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        for w in list {
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b), r.width > 200, r.height > 150 else { continue }
            return NSRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
        }
        return nil
    }

    /// A floating picture-in-picture video (Chrome's PiP window, or the system PiP used by Safari/TV).
    static func pictureInPicture() -> (owner: String, frame: NSRect)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        for w in list {
            let owner = w[kCGWindowOwnerName as String] as? String ?? ""
            let layer = w[kCGWindowLayer as String] as? Int ?? 0
            guard let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b) else { continue }
            let videoSized = r.width >= 150 && r.width <= 1200 && r.height >= 90 && r.height <= 900
            let isPiP = owner == "PIPAgent" || (["Google Chrome", "Safari"].contains(owner) && layer > 0 && videoSized)
            if isPiP { return (owner, NSRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)) }
        }
        return nil
    }

    /// Window title — only available if Screen Recording is granted; nil otherwise (that's fine).
    /// The front window's title. Accessibility first (window names from the window list are blank without
    /// Screen Recording permission), then the window list.
    static func title(pid: pid_t) -> String? {
        if AXIsProcessTrusted() {
            let app = AXUIElementCreateApplication(pid)
            var win: CFTypeRef?, title: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &win) == .success, let win,
               AXUIElementCopyAttributeValue(win as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success,
               let t = title as? String, !t.isEmpty { return t }
        }
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        return list.first { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }?[kCGWindowName as String] as? String
    }
}
