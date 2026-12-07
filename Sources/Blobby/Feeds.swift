import Foundation
import Security

/// Something from Canvas/Ed worth doing next.
struct Suggestion: Identifiable, Hashable {
    enum Kind { case task, news }
    var id: String
    var source: String      // "Canvas" / "Ed"
    var course: String      // "BIO 2100"
    var title: String
    var date: Date?         // due date (task) or posted date (news)
    var overdue = false
    var url: URL?
    var kind: Kind

    var todayText: String { course.isEmpty ? title : "\(course): \(title)" }
}

enum Keychain {
    private static func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "Blobby",
         kSecAttrAccount as String: account]
    }
    static func set(_ value: String?, _ account: String) {
        SecItemDelete(base(account) as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var q = base(account)
        q[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(q as CFDictionary, nil)
    }
    static func get(_ account: String) -> String? {
        var q = base(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}

/// Tokens live in a file only your user account can read. (The Keychain asked for your Mac
/// password after every rebuild, because each build looks like a different app to it.)
enum Secrets {
    static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Blobby/tokens.json")
    }
    private static var cache: [String: String]?

    private static func all() -> [String: String] {
        if let cache { return cache }
        let loaded = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        cache = loaded
        return loaded
    }
    static func get(_ key: String) -> String? { all()[key] }
    static func set(_ value: String?, _ key: String) {
        var a = all()
        a[key] = (value?.isEmpty ?? true) ? nil : value
        cache = a
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(a) {
            try? d.write(to: url, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }
    /// One-time move from the old Keychain items (may ask for your password one last time).
    static func migrateFromKeychain() {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        for k in ["canvas", "ed"] {
            if let v = Keychain.get(k) { set(v, k); Keychain.set(nil, k) }
        }
        if !FileManager.default.fileExists(atPath: url.path) { set(nil, "canvas") }
    }
}

enum FeedError: LocalizedError {
    case unauthorized, http(Int)
    var errorDescription: String? {
        switch self {
        case .unauthorized: return "token was rejected, try making a new one"
        case .http(let c): return "server error \(c)"
        }
    }
}

enum HTTP {
    static func getJSON(_ url: URL, token: String) async throws -> Any {
        var r = URLRequest(url: url)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.timeoutInterval = 20
        let (data, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw FeedError.unauthorized }
        guard (200..<300).contains(code) else { throw FeedError.http(code) }
        return try JSONSerialization.jsonObject(with: data)
    }

    static func url(_ base: URL, _ path: String, _ query: [(String, String)] = []) -> URL {
        var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { c.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        return c.url!
    }
}

enum ISO {
    private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()
    /// Handles "2026-12-01T04:59:00Z" and Ed-style "2026-11-20T10:00:00.913164+11:00".
    static func parse(_ s: String?) -> Date? {
        guard let s else { return nil }
        let trimmed = s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        return plain.date(from: trimmed)
    }
    static func string(_ d: Date) -> String { plain.string(from: d) }
}

enum CourseName {
    private static let re = try! NSRegularExpression(pattern: #"([A-Z]{2,5})[ _-]?(\d{3,4})"#)

    /// "BIO 2100-401 Fall Cell Biology…" → "BIO 2100"
    static func short(_ name: String, code: String = "") -> String {
        for s in [name, code] {
            let ns = s as NSString
            if let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) {
                return "\(ns.substring(with: m.range(at: 1))) \(ns.substring(with: m.range(at: 2)))"
            }
        }
        return name.count > 18 ? String(name.prefix(16)) + "…" : name
    }

    /// Skip clubs/orientation "courses" (codes starting with z, or no course number).
    static func isRealCourse(name: String, code: String) -> Bool {
        if code.lowercased().hasPrefix("z") { return false }
        return [name, code].contains { re.firstMatch(in: $0, range: NSRange(location: 0, length: ($0 as NSString).length)) != nil }
    }
}

struct CanvasAPI {
    let base: URL
    let token: String

    func fetch(now: Date = Date()) async throws -> (tasks: [Suggestion], news: [Suggestion], titles: [String: String]) {
        let todo = try await HTTP.getJSON(HTTP.url(base, "api/v1/users/self/todo", [("per_page", "100")]), token: token)
        let courses = (try? await HTTP.getJSON(HTTP.url(base, "api/v1/courses", [("enrollment_state", "active"), ("per_page", "100")]), token: token)) as? [[String: Any]] ?? []
        let missing = (try? await HTTP.getJSON(HTTP.url(base, "api/v1/users/self/missing_submissions",
                                                         [("include[]", "course"), ("filter[]", "submittable"), ("per_page", "100")]), token: token)) ?? []

        var titles: [String: String] = [:]
        var names: [Int: String] = [:]
        var real: [Int] = []
        for c in courses {
            guard let id = c["id"] as? Int else { continue }
            let name = c["name"] as? String ?? "", code = c["course_code"] as? String ?? ""
            names[id] = CourseName.short(name, code: code)
            titles[CourseName.short(name, code: code).lowercased()] = Topics.cleanTitle(name)
            if CourseName.isRealCourse(name: name, code: code) { real.append(id) }
        }

        var seen = Set<String>()
        let tasks = (Self.parseMissing(missing, names, now: now) + Self.parseTodo(todo, names, now: now))
            .filter { seen.insert($0.id).inserted }

        var news: [Suggestion] = []
        if !real.isEmpty {
            var q = real.map { ("context_codes[]", "course_\($0)") }
            q += [("start_date", ISO.string(now.addingTimeInterval(-7 * 86400))), ("active_only", "true"), ("per_page", "50")]
            if let ann = try? await HTTP.getJSON(HTTP.url(base, "api/v1/announcements", q), token: token) {
                news = Self.parseAnnouncements(ann, names)
            }
        }
        return (tasks, news, titles)
    }

    static func parseTodo(_ any: Any, _ names: [Int: String], now: Date) -> [Suggestion] {
        guard let arr = any as? [[String: Any]] else { return [] }
        return arr.compactMap { item in
            guard let a = (item["assignment"] as? [String: Any]) ?? (item["quiz"] as? [String: Any]) else { return nil }
            let cid = item["course_id"] as? Int ?? a["course_id"] as? Int
            let course = cid.flatMap { names[$0] } ?? CourseName.short(item["context_name"] as? String ?? "")
            let due = ISO.parse(a["due_at"] as? String)
            return Suggestion(
                id: "canvas-\(a["id"] as? Int ?? 0)", source: "Canvas", course: course,
                title: a["name"] as? String ?? a["title"] as? String ?? "Assignment",
                date: due, overdue: due.map { $0 < now } ?? false,
                url: ((item["html_url"] as? String) ?? (a["html_url"] as? String)).flatMap(URL.init(string:)),
                kind: .task)
        }
    }

    /// Past-due and not turned in — only the last 2 weeks so ancient stuff doesn't nag forever.
    static func parseMissing(_ any: Any, _ names: [Int: String], now: Date) -> [Suggestion] {
        guard let arr = any as? [[String: Any]] else { return [] }
        return arr.compactMap { a in
            let due = ISO.parse(a["due_at"] as? String)
            guard let due, now.timeIntervalSince(due) < 14 * 86400 else { return nil }
            let cid = a["course_id"] as? Int
            let courseName = (a["course"] as? [String: Any])?["name"] as? String
            return Suggestion(
                id: "canvas-\(a["id"] as? Int ?? 0)", source: "Canvas",
                course: cid.flatMap { names[$0] } ?? CourseName.short(courseName ?? ""),
                title: a["name"] as? String ?? "Assignment", date: due, overdue: true,
                url: (a["html_url"] as? String).flatMap(URL.init(string:)), kind: .task)
        }
    }

    static func parseAnnouncements(_ any: Any, _ names: [Int: String]) -> [Suggestion] {
        guard let arr = any as? [[String: Any]] else { return [] }
        return arr.compactMap { a in
            guard (a["read_state"] as? String) != "read" else { return nil }
            let cid = (a["context_code"] as? String).flatMap { Int($0.replacingOccurrences(of: "course_", with: "")) }
            return Suggestion(
                id: "canvas-ann-\(a["id"] as? Int ?? 0)", source: "Canvas",
                course: cid.flatMap { names[$0] } ?? "", title: a["title"] as? String ?? "Announcement",
                date: ISO.parse(a["posted_at"] as? String),
                url: (a["html_url"] as? String).flatMap(URL.init(string:)), kind: .news)
        }
    }
}

struct EdAPI {
    let token: String
    var region = "us"
    private var api: URL { URL(string: "https://\(region).edstem.org/api/")! }

    func fetchNews(now: Date = Date()) async throws -> [Suggestion] {
        let user = try await HTTP.getJSON(api.appendingPathComponent("user"), token: token) as? [String: Any]
        let courses = (user?["courses"] as? [[String: Any]] ?? [])
            .compactMap { $0["course"] as? [String: Any] }
            .filter { ($0["status"] as? String ?? "active") == "active" }
        var out: [Suggestion] = []
        for c in courses {
            guard let id = c["id"] as? Int else { continue }
            let code = CourseName.short(c["code"] as? String ?? c["name"] as? String ?? "Ed")
            let url = HTTP.url(api, "courses/\(id)/threads", [("limit", "30"), ("sort", "new")])
            guard let obj = try? await HTTP.getJSON(url, token: token) as? [String: Any],
                  let threads = obj["threads"] as? [[String: Any]] else { continue }
            out += Self.parseThreads(threads, courseID: id, course: code, region: region, now: now)
        }
        return out
    }

    /// Unseen announcements from the last week.
    static func parseThreads(_ threads: [[String: Any]], courseID: Int, course: String, region: String, now: Date) -> [Suggestion] {
        threads.compactMap { t in
            guard (t["type"] as? String) == "announcement", (t["is_seen"] as? Bool) != true,
                  let tid = t["id"] as? Int else { return nil }
            let posted = ISO.parse(t["created_at"] as? String)
            if let posted, now.timeIntervalSince(posted) > 7 * 86400 { return nil }
            return Suggestion(
                id: "ed-\(tid)", source: "Ed", course: course, title: t["title"] as? String ?? "Announcement",
                date: posted, url: URL(string: "https://edstem.org/\(region)/courses/\(courseID)/discussion/\(tid)"),
                kind: .news)
        }
    }
}

/// Pulls "what's due / what's new" from Canvas + Ed every 30 min.
@MainActor
final class Feeds: ObservableObject {
    @Published private(set) var tasks: [Suggestion] = []
    @Published private(set) var news: [Suggestion] = []
    @Published private(set) var problem: String?
    @Published private(set) var formError: String?
    @Published private(set) var loading = false
    @Published private(set) var canvasConnected = false
    @Published private(set) var edConnected = false
    @Published private(set) var canvasBase: String
    @Published private var dismissed: Set<String>
    @Published private var snoozed: [String: Date]
    /// Suggestions that have been put on Today at some point (not @Published: updated while views read upNext).
    private var added: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "addedSuggestions") ?? [])

    private var timer: Timer?
    private let defaults = UserDefaults.standard
    /// "bio 1100" → "cell biology" (from Canvas; saved for offline)
    var courseTitles: [String: String] = UserDefaults.standard.dictionary(forKey: "courseTitles") as? [String: String] ?? [:]

    var anyConnected: Bool { canvasConnected || edConnected }

    init() {
        canvasBase = defaults.string(forKey: "canvasBase") ?? ""
        Secrets.migrateFromKeychain()
        dismissed = Set(defaults.stringArray(forKey: "dismissedSuggestions") ?? [])
        snoozed = (defaults.dictionary(forKey: "snoozedSuggestions") as? [String: Date] ?? [:]).filter { $0.value > Date() }
        canvasConnected = Secrets.get("canvas") != nil && !canvasBase.isEmpty
        edConnected = Secrets.get("ed") != nil
    }

    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// Tasks not dismissed and not already on the Today list.
    func upNext(excluding today: [TaskItem]) -> [Suggestion] {
        let have = Set(today.map { $0.text.lowercased() })
        // Once something's been on Today, deleting it there shouldn't bring it back here.
        let newlyAdded = tasks.filter { have.contains($0.todayText.lowercased()) && !added.contains($0.id) }.map(\.id)
        if !newlyAdded.isEmpty {
            added.formUnion(newlyAdded)
            defaults.set(Array(added), forKey: "addedSuggestions")
        }
        let now = Date()
        return tasks.filter { !dismissed.contains($0.id) && !added.contains($0.id) && !have.contains($0.todayText.lowercased()) && (snoozed[$0.id] ?? .distantPast) <= now }
            .sorted {
                if $0.overdue != $1.overdue { return $0.overdue }
                return ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture)
            }
    }
    var freshNews: [Suggestion] {
        news.filter { !dismissed.contains($0.id) }.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    /// Hide until the day before it's due (or a few hours if it's due sooner than that).
    nonisolated static func snoozeUntil(_ s: Suggestion, now: Date = Date()) -> Date {
        guard let due = s.date, !s.overdue else { return now.addingTimeInterval(3 * 3600) }
        let dayBefore = due.addingTimeInterval(-24 * 3600)
        return dayBefore > now.addingTimeInterval(3 * 3600) ? dayBefore : now.addingTimeInterval(3 * 3600)
    }
    nonisolated static func snoozeHelp(_ s: Suggestion) -> String {
        let until = snoozeUntil(s)
        return "Remind me later (" + until.formatted(.dateTime.weekday(.abbreviated).hour().minute()) + ")"
    }
    func snooze(_ s: Suggestion) {
        snoozed[s.id] = Self.snoozeUntil(s)
        defaults.set(snoozed, forKey: "snoozedSuggestions")
    }

    func dismiss(_ s: Suggestion) {
        dismissed.insert(s.id)
        defaults.set(Array(dismissed), forKey: "dismissedSuggestions")
    }

    nonisolated static func normalize(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }
        if !s.contains("://") { s = "https://" + s }
        guard let u = URL(string: s), let host = u.host else { return "" }
        return "https://\(host)"
    }

    /// Canvas access tokens look like "1234~AbCd…" (a number, a tilde, then letters/digits).
    nonisolated static func looksLikeCanvasToken(_ t: String) -> Bool {
        t.range(of: #"^\d+~[A-Za-z0-9]{20,}$"#, options: .regularExpression) != nil
    }

    /// Returns false (and sets formError) if something pasted is clearly the wrong thing.
    @discardableResult
    func connect(canvasURL: String, canvasToken: String, edToken: String) -> Bool {
        let canvasToken = canvasToken.components(separatedBy: .whitespacesAndNewlines).joined()
        let edToken = edToken.components(separatedBy: .whitespacesAndNewlines).joined()
        if !canvasToken.isEmpty && !Self.looksLikeCanvasToken(canvasToken) {
            formError = "That doesn't look like a Canvas token. They look like 1234~AbCd… Make one at Canvas → Account → Settings → + New access token. (An Ed token goes in the Ed box.)"
            return false
        }
        formError = nil
        let base = Self.normalize(canvasURL)
        if !base.isEmpty { canvasBase = base; defaults.set(base, forKey: "canvasBase") }
        if !canvasToken.isEmpty { Secrets.set(canvasToken, "canvas") }
        if !edToken.isEmpty { Secrets.set(edToken, "ed") }
        canvasConnected = Secrets.get("canvas") != nil && !canvasBase.isEmpty
        edConnected = Secrets.get("ed") != nil
        refresh()
        return true
    }

    func disconnect() {
        Secrets.set(nil, "canvas"); Secrets.set(nil, "ed")
        canvasConnected = false; edConnected = false
        tasks = []; news = []; problem = nil
    }

    func refresh() {
        guard !loading, anyConnected else { return }
        loading = true
        let base = URL(string: canvasBase)
        let canvasToken = canvasConnected ? Secrets.get("canvas") : nil
        let edToken = edConnected ? Secrets.get("ed") : nil
        Task {
            var t: [Suggestion] = [], n: [Suggestion] = [], errs: [String] = []
            var badCanvas = false, badEd = false, offline = false
            // no internet (Wi-Fi dropped, asleep…) isn't a real problem: keep what we had and try again next time
            func isOffline(_ e: Error) -> Bool {
                let codes: [URLError.Code] = [.notConnectedToInternet, .cannotFindHost, .dnsLookupFailed, .networkConnectionLost,
                                              .timedOut, .cannotConnectToHost, .internationalRoamingOff, .dataNotAllowed]
                return (e as? URLError).map { codes.contains($0.code) } ?? false
            }
            if let base, let canvasToken {
                do {
                    let r = try await CanvasAPI(base: base, token: canvasToken).fetch()
                    t += r.tasks; n += r.news
                    if !r.titles.isEmpty { courseTitles = r.titles; defaults.set(r.titles, forKey: "courseTitles") }
                } catch FeedError.unauthorized {
                    badCanvas = true
                    errs.append("Canvas rejected that token, so Blobby removed it.")
                } catch { if isOffline(error) { offline = true } else { errs.append("Canvas: \(error.localizedDescription)") } }
            }
            if let edToken {
                do { n += try await EdAPI(token: edToken).fetchNews() }
                catch FeedError.unauthorized { badEd = true; errs.append("Ed rejected that token, so Blobby removed it.") }
                catch { if isOffline(error) { offline = true } else { errs.append("Ed: \(error.localizedDescription)") } }
            }
            // A rejected token will never start working, so forget it and let the user paste a new one.
            if badCanvas { Secrets.set(nil, "canvas"); canvasConnected = false }
            if badEd { Secrets.set(nil, "ed"); edConnected = false }
            if offline && errs.isEmpty && !badCanvas && !badEd { return }   // keep the last suggestions, no error
            tasks = t; news = n
            problem = errs.isEmpty ? nil : errs.joined(separator: " · ")
            formError = (badCanvas || badEd) ? problem : formError
            loading = false
        }
    }
}
