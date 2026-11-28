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

    /// Window title — only available if Screen Recording is granted; nil otherwise (that's fine).
    static func title(pid: pid_t) -> String? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        return list.first { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }?[kCGWindowName as String] as? String
    }
}
