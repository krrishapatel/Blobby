import Foundation
import Combine

/// Something in a draggable list: a row, or a section heading rows can be dragged past.
enum DragKey: Hashable {
    case row(UUID), head(Area)
    var rowID: UUID? { if case .row(let id) = self { return id }; return nil }
}

/// Where a dragged row lands. Works from the rows' starting positions, so tall and short rows can't flip back and forth.
enum DragMath {
    /// How many spots the block has passed: + down, − up. It passes a row once its edge crosses that row's middle.
    static func steps(_ f: [CGRect], block: Range<Int>, dy: CGFloat, floor: Int = 0) -> Int {
        guard !block.isEmpty, f.indices.contains(block.upperBound - 1) else { return 0 }
        if dy > 0 {
            let edge = f[block.upperBound - 1].maxY + dy
            return f[block.upperBound...].prefix { edge > $0.midY }.count
        }
        let edge = f[block.lowerBound].minY + dy
        guard floor < block.lowerBound else { return 0 }
        return -f[floor..<block.lowerBound].reversed().prefix { edge < $0.midY }.count
    }
    /// How far each passed row slides to fill the space the block left.
    static func shifts(_ f: [CGRect], block: Range<Int>, steps: Int) -> [Int: CGFloat] {
        guard steps != 0 else { return [:] }
        let top = f[block.lowerBound].minY, bottom = f[block.upperBound - 1].maxY
        let gap = block.upperBound < f.count ? f[block.upperBound].minY - bottom : top - f[block.lowerBound - 1].maxY
        let room = bottom - top + gap
        let passed = steps > 0 ? block.upperBound..<(block.upperBound + steps) : (block.lowerBound + steps)..<block.lowerBound
        return Dictionary(uniqueKeysWithValues: passed.map { ($0, steps > 0 ? -room : room) })
    }
    static func moved<T>(_ items: [T], block: Range<Int>, steps: Int) -> [T] {
        var out = items
        let b = Array(items[block])
        out.removeSubrange(block)
        out.insert(contentsOf: b, at: block.lowerBound + steps)
        return out
    }
}

struct TaskItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var done = false
    var added: Date?       // Later items: when it went in (to spot ones sitting too long)
    var planned: Date?     // Later items: the day you planned to do it
    var fromLater: UUID?   // Today items: the Later item it came from (checked off → removed from Later)
    var daily: Bool?       // Today items: comes back unchecked every day until you delete it
    var area: Area?        // School / Growth / Life (nil on older items: guessed from the words)
    var indent: Bool?      // Today items: tucked under the item above (drag it right to indent, left to undo)
    var snoozed: Date?     // Later items: don't suggest it under Today until then
    var isDaily: Bool { daily == true }
    var kind: Area { area ?? Area.guess(text) }
}

/// Quick "plan for…" choices for Later items.
enum PlanDay: CaseIterable {
    case today, tomorrow, weekend, nextWeek
    var title: String {
        switch self { case .today: return "Today"; case .tomorrow: return "Tomorrow"; case .weekend: return "This weekend"; case .nextWeek: return "Next week" }
    }
    func date(from now: Date = Date()) -> Date {
        let cal = Calendar.current
        let start = Calendar.current.startOfDay(for: now)
        switch self {
        case .today: return start
        case .tomorrow: return cal.date(byAdding: .day, value: 1, to: start)!
        case .weekend:  // next Saturday (today if it's Saturday)
            return cal.nextDate(after: start.addingTimeInterval(-1), matching: DateComponents(weekday: 7), matchingPolicy: .nextTime)!
        case .nextWeek: // next Monday
            return cal.nextDate(after: start, matching: DateComponents(weekday: 2), matchingPolicy: .nextTime)!
        }
    }
    /// "Today", "Tomorrow", "Sat", or "Dec 9"
    static func label(_ d: Date, now: Date = Date()) -> String {
        let cal = Calendar.current
        if Calendar.current.isDateInToday(d) || d < Calendar.current.startOfDay(for: now) { return "Today" }
        if Calendar.current.isDateInTomorrow(d) { return "Tmrw" }
        let days = cal.dateComponents([.day], from: Calendar.current.startOfDay(for: now), to: d).day ?? 0
        return days < 7 ? d.formatted(.dateTime.weekday(.abbreviated)) : d.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// A long-term goal: not a to-do, just something to look back at.
struct Goal: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var why = ""

    /// What the blob says to remind you.
    var reminder: String {
        let first = why.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        return first.map { "remember why: \(text), \($0) 💗" } ?? "remember why: \(text) 💗"
    }
}

/// Picks which goal the blob brings up, so it fits what you're locked in on
/// (studying → career/school goals, never a health goal).
enum GoalMatch {
    enum Kind { case health, school, career, build, money, learning }

    static let personal = ["skin", "skincare", "hair", "health", "water", "gym", "workout", "sleep", "diet",
                           "eat", "food", "fitness", "run", "running", "self-care", "selfcare", "meditate", "body", "weight"]
    static let kindWords: [(Kind, [String])] = [
        (.health, personal),
        (.school, ["semester", "school", "grade", "grades", "gpa", "class", "classes", "exam", "exams", "course", "courses",
                   "midterm", "midterms", "final", "finals", "homework", "hw", "pset", "lecture", "quiz", "degree", "graduate"]),
        (.career, ["internship", "internships", "job", "jobs", "career", "full-time", "interview", "interviews", "resume",
                   "offer", "offers", "recruit", "recruiting", "company", "networking", "leetcode", "behavioral", "oa"]),
        (.build, ["ship", "app", "apps", "product", "products", "startup", "side-hustle", "hustle", "profit", "business",
                  "build", "building", "launch", "users", "project", "projects"]),
        (.money, ["markets", "market", "investing", "invest", "finance", "trading", "quant", "stocks", "money", "savings"]),
        (.learning, ["self-learning", "learn", "learning", "skill", "skills", "reading", "read", "book", "books",
                     "videos", "system", "ai", "ml", "self-study"]),
    ]
    /// Which goal kinds fit a session of each kind. (Exams → school/career, never self-learning.)
    static let fits: [Kind: Set<Kind>] = [
        .health: [.health],
        .school: [.school, .career],
        .career: [.career, .learning],
        .build: [.build, .learning, .career],
        .money: [.money, .learning],
        .learning: [.learning, .career],
    ]

    private static func words(_ s: String) -> Set<String> {
        Set(s.lowercased().components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-")).inverted)
            .filter { $0.count >= 2 })
    }
    static func kinds(_ text: String) -> Set<Kind> {
        let w = words(text)
        var k = Set(kindWords.filter { !w.isDisjoint(with: $0.1) }.map(\.0))
        // a course code ("bio 2200", "math101") means schoolwork
        if text.lowercased().range(of: #"\b[a-z]{2,5}\s*-?\s*\d{3,4}\b"#, options: .regularExpression) != nil { k.insert(.school) }
        return k
    }

    /// nil = no goal fits this session (the blob just says its normal line).
    static func pick(_ goals: [Goal], for session: String?) -> Goal? {
        let text = session ?? ""
        let sk = kinds(text)
        // what kinds of goals are fair game for this session
        let allowed: Set<Kind>
        if sk.contains(.health) { allowed = [.health] }
        else if sk.isEmpty { allowed = [.school, .career, .build, .money, .learning] }
        else if sk.contains(.school) { allowed = fits[.school]! }       // schoolwork wins over everything else
        else { allowed = sk.reduce(into: Set<Kind>()) { $0.formUnion(fits[$1] ?? []) } }
        let sw = words(text)
        let scored: [(Goal, Int)] = goals.compactMap { g in
            let gk = kinds(g.text + " " + g.why)
            guard !gk.isDisjoint(with: allowed) else { return nil }
            if gk == [.health] && !allowed.contains(.health) { return nil }
            var score = 1 + 3 * sw.intersection(words(g.text + " " + g.why)).count
            if !gk.isDisjoint(with: sk) { score += 2 }    // same kind as the session
            return (g, score)
        }
        guard let best = scored.map(\.1).max() else { return nil }
        return scored.filter { $0.1 == best }.randomElement()?.0
    }
}

/// Hours locked in + day streak. The blob earns accessories as hours add up.
struct Progress: Codable, Equatable {
    var seconds: Double = 0          // all-time focused time
    var dayKey: Double = 0           // which day daySeconds belongs to
    var daySeconds: Double = 0
    var streak = 0
    var lastStreakDay: Double = 0    // last day that counted toward the streak
    var byDay: [String: Double]?     // focused seconds per day (last year), keyed by day start

    static let streakMinutes: Double = 25   // a day counts once you've locked in this long

    mutating func add(_ secs: Double, now: Date = Date()) {
        let cal = Calendar.current
        let today = Calendar.current.startOfDay(for: now).timeIntervalSince1970
        let yesterday = cal.date(byAdding: .day, value: -1, to: Calendar.current.startOfDay(for: now))!.timeIntervalSince1970
        let s = max(0, secs)
        seconds += s
        // add to that day's total (it can be an earlier day, e.g. the part of a lock-in before midnight)
        var d = byDay ?? [:]
        let k = String(Int(today))
        let total = (d[k] ?? (dayKey == today ? daySeconds : 0)) + s
        d[k] = total
        if today >= dayKey { dayKey = today; daySeconds = total }
        d = d.filter { (Double($0.key) ?? 0) > max(today, dayKey) - Week.keepFor }
        byDay = d
        if total >= Self.streakMinutes * 60 && lastStreakDay < today {
            streak = lastStreakDay == yesterday ? streak + 1 : 1
            lastStreakDay = today
        }
    }

    /// Streak still alive if you counted today or yesterday.
    func currentStreak(now: Date = Date()) -> Int {
        let cal = Calendar.current
        let today = Calendar.current.startOfDay(for: now).timeIntervalSince1970
        let yesterday = cal.date(byAdding: .day, value: -1, to: Calendar.current.startOfDay(for: now))!.timeIntervalSince1970
        return (lastStreakDay == today || lastStreakDay == yesterday) ? streak : 0
    }
    var hours: Double { seconds / 3600 }

    /// Focused seconds since Monday, and how many days of the week have gone by (today included).
    func thisWeek(now: Date = Date()) -> (seconds: Double, days: Int) {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = .current
        let today = Calendar.current.startOfDay(for: now)
        let sinceMonday = (cal.component(.weekday, from: today) + 5) % 7   // Mon 0 … Sun 6
        let monday = cal.date(byAdding: .day, value: -sinceMonday, to: today)!.timeIntervalSince1970
        var d = byDay ?? [:]
        if dayKey > 0 { d[String(Int(dayKey))] = daySeconds }
        let secs = d.filter { (Double($0.key) ?? 0) >= monday - 1 && (Double($0.key) ?? 0) <= today.timeIntervalSince1970 + 1 }
                    .values.reduce(0, +)
        return (secs, sinceMonday + 1)
    }
}

enum Growth {
    /// (hours needed, accessory)
    static let tiers: [(Double, String)] = [(3, "🎀"), (10, "🌸"), (25, "🎓"), (50, "👑")]
    static func accessory(hours: Double) -> String? { tiers.last { hours >= $0.0 }?.1 }
    static func tier(hours: Double) -> Int { tiers.filter { hours >= $0.0 }.count }
    static func next(hours: Double) -> (Double, String)? { tiers.first { hours < $0.0 } }
    static func hoursText(_ h: Double) -> String { h < 1 ? "\(Int(h * 60))m" : (h < 10 ? String(format: "%.1fh", h) : "\(Int(h))h") }
}

struct SessionStats: Codable {
    var interventions = 0
    var awaySeconds: Double = 0
    var distractions: [String: Int] = [:]
    var drifts: Int?          // times you wandered to an off-task tab or app (even if you came back on your own)
}

struct Session: Codable {
    var goal: String
    var keywords: [String]
    var approvedHosts: [String] = []
    var approvedPages: [String]? // exact pages/files/windows you said were for this lock-in (Rules.pageKey)
    var start: Date
    var end: Date?
    var stats = SessionStats()
    var timeUpAsked = false
    var pausedAt: Date?          // set while paused
    var pausedTotal: Double?     // seconds spent paused (doesn't count as locked in)
    var autoPaused: Bool?        // paused by Blobby for a call → it resumes by itself after
    var sleepPaused: Bool?       // paused because the Mac went to sleep → resumes when it wakes
    var focusBeforeDay: Double?  // locked-in secs it already had when the new day started (those count for yesterday)
    var contextWords: [String]?  // subject words for reading chats ("sql", "index"…), set when you lock in
    var saidHalfway: Bool?       // "halfway there" already shown (saved, so a restart doesn't repeat it)
    // "until done": no timer, it ends when you tap Done
    var untilDone: Bool?
    var thingURL: String?        // the tab you were on when you locked in (the lecture, the PDF…)
    var thingTitle: String?
    var videoPos: Double?        // where the lecture video is, if Blobby can see one
    var videoLen: Double?
    var askedDone: Bool?         // "finished?" already asked when the video hit the end
    var lastCheckIn: Date?
    var idleScale: Double?       // "phone down?" waits this many times longer (doubles each time you were really working offline)

    var isUntilDone: Bool { untilDone == true }
    /// How far through the lecture video (0…1), if there is one.
    var progress: Double? {
        guard isUntilDone, let p = videoPos, let l = videoLen, l > 0 else { return nil }
        return max(0, min(1, p / l))
    }


    var isPaused: Bool { pausedAt != nil }
    var isTimeUp: Bool { !isPaused && (end.map { Date() >= $0 } ?? false) }
    /// Time actually locked in so far (minus pauses).
    func focusedSeconds(now: Date = Date()) -> Double {
        (pausedAt ?? now).timeIntervalSince(start) - (pausedTotal ?? 0) - stats.awaySeconds
    }
}

struct Recap: Codable {
    var goal: String
    var minutes: Int
    var awayMinutes: Int
    var interventions: Int
    var top: [String]
}

struct LaterItem: Codable, Identifiable {
    var id = UUID()
    var url: String
    var title: String
    var closedAt: Date? = Date()
}

struct SavedState: Codable {
    var tasks: [TaskItem] = []
    var session: Session?
    var recap: Recap?
    var later: [LaterItem] = []
    var notes: String?   // free-form "what I wanna get done today"
    var goals: [Goal]?   // long-term goals (optional so older saves still load)
    var backlog: [TaskItem]?   // "Later" tab: someday stuff, not today
    var progress: Progress?    // hours locked in + streak
    var laterNotes: String?    // free-form notes on the Later tab (the first page, before pages existed)
    var notePages: [NotePage]? // Notes split into a few pages
    var deletedNotes: [NotePage]? // deleted pages, kept 30 days so you can bring them back
    var history: [String: DayStats]?   // per-day stats for the stats card, keyed like Progress.byDay
}

/// One day's numbers for the stats card.
struct DayStats: Codable, Equatable {
    var water = 0
    var drifts = 0
    var tasksDone = 0
    var tasksTotal = 0
    var distractions: [String: Int]?      // what you drifted to → times
    var distractionSecs: [String: Double]? // … → roughly how long you stayed
    var driftHours: [Int: Int]?           // hour of day → drifts
    var focusHours: [Int: Double]?        // hour of day → seconds locked in and on task
}

/// Mon–Sun helpers for the stats card.
enum Week {
    /// How long daily stats are kept: a year, plus the rest of its first week.
    static let keepFor: Double = 372 * 86400
    /// Focus seconds for a day. Days from before the daily totals start use their by-hour log instead.
    static func focusSecs(_ key: String, by: [String: Double], stats: DayStats) -> Double {
        if let s = by[key] { return s }
        guard let first = by.keys.compactMap(Int.init).min(), let k = Int(key), k < first else { return 0 }
        return (stats.focusHours ?? [:]).values.reduce(0, +)
    }
    /// Day keys (as stored) for Mon…Sun of this week, or `weeksBack` weeks ago.
    static func keys(weeksBack: Int = 0, now: Date = Date()) -> [String] {
        let cal = Calendar.current
        let today = Calendar.current.startOfDay(for: now)
        let sinceMonday = (cal.component(.weekday, from: today) + 5) % 7
        let monday = cal.date(byAdding: .day, value: -sinceMonday - 7 * weeksBack, to: today)!
        return (0..<7).map { String(Int(cal.startOfDay(for: cal.date(byAdding: .day, value: $0, to: monday)!).timeIntervalSince1970)) }
    }
    /// How many weeks back the earliest of these days is (0 = nothing before this week).
    static func oldestBack(days: [String], now: Date = Date()) -> Int {
        guard let first = days.compactMap(Int.init).min() else { return 0 }
        return (0...52).last { (Int(keys(weeksBack: $0, now: now)[6]) ?? 0) >= first && (Int(keys(weeksBack: $0, now: now)[0]) ?? 0) <= first } ?? 0
    }
    /// How many days of this week have started (today included), 1…7.
    static func daysIn(now: Date = Date()) -> Int { (Calendar.current.component(.weekday, from: Calendar.current.startOfDay(for: now)) + 5) % 7 + 1 }
}

struct NotePage: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var text: String
    var styles: [NoteStyle]?   // bold / italic / underline / strike / color / font runs over `text`
    var deletedAt: Date?       // set while it sits in Recently deleted
}

/// One formatted stretch of a note (character offsets into the page's text, UTF-16 like NSString).
struct NoteStyle: Codable, Equatable {
    var loc: Int
    var len: Int
    var b: Bool?
    var i: Bool?
    var u: Bool?
    var s: Bool?
    var color: String?
    var font: String?
}

@MainActor
final class Store: ObservableObject {
    @Published var state: SavedState { didSet { scheduleSave() } }
    @Published var automationHint: String?
    @Published var chatHint: String?   // how to let Blobby read chats, shown once if the browser blocks it
    @Published var focusShortcutsMissing = false

    private var saveWork: DispatchWorkItem?

    static var fileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Blobby/state.json")
    }

    init() {
        if let data = try? Data(contentsOf: Self.fileURL),
           let saved = try? JSONDecoder().decode(SavedState.self, from: data) {
            state = saved
            // Later items saved before dates existed start their clock now
            if let b = saved.backlog, b.contains(where: { $0.added == nil }) {
                state.backlog = b.map { var t = $0; if t.added == nil { t.added = Date() }; return t }
            }
            pruneLater()
            // Old free-form notes → checklist items (one per line)
            if let notes = saved.notes, !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let lines = notes.components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t-•*")) }
                    .filter { !$0.isEmpty }
                state.tasks += lines.map { TaskItem(text: $0) }
                state.notes = nil
            }
        } else {
            state = SavedState()
        }
        scheduleSave()   // persist any migration right away
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let snapshot = state
        let work = DispatchWorkItem {
            let url = Store.fileURL
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url, options: .atomic) }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    // MARK: tasks
    // MARK: Later (backlog)
    var backlog: [TaskItem] { state.backlog ?? [] }
    // MARK: note pages
    static let maxNotePages = 15
    /// Your note pages (old single notes become the first page).
    var notePages: [NotePage] {
        if let p = state.notePages, !p.isEmpty { return p }
        return [NotePage(id: Self.firstPageID, name: "notes", text: state.laterNotes ?? "")]
    }
    private static let firstPageID = UUID()   // same one every time, or the notes box rebuilds itself forever
    func setNoteText(_ i: Int, _ text: String) {
        var p = notePages
        guard p.indices.contains(i), p[i].text != text else { return }
        p[i].text = text
        state.notePages = p
    }
    func setNoteStyles(_ i: Int, _ styles: [NoteStyle]) {
        var p = notePages
        let new: [NoteStyle]? = styles.isEmpty ? nil : styles
        guard p.indices.contains(i), p[i].styles != new else { return }
        p[i].styles = new
        state.notePages = p
    }
    /// Adds a blank page and returns its index (nil when you're at the max).
    func addNotePage() -> Int? {
        var p = notePages
        guard p.count < Self.maxNotePages else { return nil }
        p.append(NotePage(name: "page \(p.count + 1)", text: ""))
        state.notePages = p
        return p.count - 1
    }
    func renameNotePage(_ i: Int, _ name: String) {
        var p = notePages
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard p.indices.contains(i), !n.isEmpty else { return }
        p[i].name = String(n.prefix(20))
        state.notePages = p
    }
    /// Moves a page to a new spot in the row of dots.
    func moveNotePage(from: Int, to: Int) {
        var p = notePages
        guard p.indices.contains(from), p.indices.contains(to), from != to else { return }
        p.insert(p.remove(at: from), at: to)
        state.notePages = p
    }
    func deleteNotePage(_ i: Int) {
        var p = notePages
        guard p.count > 1, p.indices.contains(i) else { return }
        var gone = p.remove(at: i)
        state.notePages = p
        // anything with words in it goes to Recently deleted for 30 days
        guard !gone.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        gone.deletedAt = Date()
        state.deletedNotes = Array((recentlyDeleted + [gone]).suffix(30))
    }
    static let keepDeletedFor: TimeInterval = 30 * 86400
    /// Deleted pages from the last 30 days, oldest first.
    var recentlyDeleted: [NotePage] {
        let cutoff = Date().addingTimeInterval(-Self.keepDeletedFor)
        return (state.deletedNotes ?? []).filter { ($0.deletedAt ?? .distantPast) > cutoff }
    }
    /// Puts a deleted page back at the end. Returns its index, or nil if you're at the page limit.
    func restoreNotePage(_ id: UUID) -> Int? {
        var p = notePages
        guard p.count < Self.maxNotePages, var page = recentlyDeleted.first(where: { $0.id == id }) else { return nil }
        page.deletedAt = nil
        p.append(page)
        state.notePages = p
        state.deletedNotes = recentlyDeleted.filter { $0.id != id }
        return p.count - 1
    }
    func clearDeletedNotes() { state.deletedNotes = nil }
    func forgetDeletedPage(_ id: UUID) {
        state.deletedNotes = recentlyDeleted.filter { $0.id != id }
    }

    func addLater(_ text: String) {
        let tagged = Area.takeTag(text)
        let clean = tagged.text.lowercased()
        state.backlog = backlog + [TaskItem(text: clean, added: Date(), area: tagged.area ?? Area.guess(clean))]
    }
    func renameLater(_ id: UUID, _ text: String) {
        var b = backlog
        if let i = b.firstIndex(where: { $0.id == id }) { b[i].text = text; state.backlog = b }
    }
    func removeLater(_ id: UUID) { state.backlog = backlog.filter { $0.id != id } }
    func reorderLater(_ ids: [UUID]) { state.backlog = Self.inOrder(backlog, ids) }
    /// `items` in the order of `ids`; anything not listed keeps its order at the end.
    nonisolated static func inOrder<T: Identifiable>(_ items: [T], _ ids: [UUID]) -> [T] where T.ID == UUID {
        ids.compactMap { id in items.first { $0.id == id } } + items.filter { !ids.contains($0.id) }
    }
    /// Later → Today
    /// Later → Today. It stays in Later (marked "in Today") until you check it off.
    func pullToToday(_ id: UUID) {
        guard let item = backlog.first(where: { $0.id == id }), !isInToday(id) else { return }
        state.tasks.append(TaskItem(text: item.text.lowercased(), fromLater: id, area: item.kind))
    }
    func isInToday(_ laterID: UUID) -> Bool { state.tasks.contains { $0.fromLater == laterID && !$0.done } }
    /// Scheduled Later items wait in Upcoming, then land in Today on their day. They keep their date in Later
    /// until you check them off (deleting one from Today just unschedules it).
    func pullScheduledLater() {
        let end = Self.endOfToday()
        for t in backlog where (t.planned ?? .distantFuture) < end && !isInToday(t.id) { pullToToday(t.id) }
    }

    func plan(_ id: UUID, _ day: Date?) {
        var b = backlog
        if let i = b.firstIndex(where: { $0.id == id }) { b[i].planned = day; state.backlog = b }
    }

    static let staleAfterDays = 7
    /// Later items to suggest under Today: sitting a week+ with no plan (scheduled ones move into Today by themselves).
    func laterDue(now: Date = Date()) -> [TaskItem] {
        let cal = Calendar.current
        return backlog.filter { t in
            guard !isInToday(t.id) else { return false }
            if t.planned != nil { return false }
            guard let added = t.added else { return false }
            if let until = t.snoozed, now < until { return false }
            return (cal.dateComponents([.day], from: added, to: now).day ?? 0) >= Self.staleAfterDays
        }
    }
    /// Stop suggesting this Later item under Today for a while (it comes back on its own after).
    func snoozeLater(_ id: UUID, days: Int, now: Date = Date()) {
        var b = backlog
        guard let i = b.firstIndex(where: { $0.id == id }) else { return }
        b[i].snoozed = Calendar.current.date(byAdding: .day, value: days, to: Calendar.current.startOfDay(for: now))
        state.backlog = b
    }
    func daysInLater(_ t: TaskItem, now: Date = Date()) -> Int {
        guard let added = t.added else { return 0 }
        return Calendar.current.dateComponents([.day], from: added, to: now).day ?? 0
    }

    // MARK: long-term goals
    var goals: [Goal] { state.goals ?? [] }
    func addGoal(_ text: String) { state.goals = goals + [Goal(text: text.lowercased())] }
    func updateGoal(_ id: UUID, text: String? = nil, why: String? = nil) {
        var g = goals
        guard let i = g.firstIndex(where: { $0.id == id }) else { return }
        if let text { g[i].text = text }
        if let why { g[i].why = why }
        state.goals = g
    }
    func reorderGoals(_ ids: [UUID]) { state.goals = Self.inOrder(goals, ids) }
    func removeGoal(_ id: UUID) { state.goals = goals.filter { $0.id != id } }

    /// Typing a day ("… monday", "… dec 3") schedules it: hidden from Today until then.
    func addTask(_ text: String, parseDate: Bool = true, area: Area? = nil) {
        // "pushups #life" → that label; "reading every day" / "ai work daily" → a daily item
        let tagged = Area.takeTag(text)
        var raw = tagged.text
        var daily = false
        if parseDate, let r = raw.range(of: #"\s*\b(every ?day|daily)\b"#, options: [.regularExpression, .caseInsensitive]) {
            raw.removeSubrange(r); daily = true
        }
        let p = parseDate ? DueParse.parse(raw) : (text: raw, date: nil)
        let future = p.date.map { $0 >= Self.endOfToday() } ?? false
        let clean = p.text.lowercased()
        state.tasks.append(TaskItem(text: clean, planned: future ? p.date : nil, daily: daily ? true : nil,
                                    area: tagged.area ?? area ?? Area.guess(clean)))
    }
    static func endOfToday(_ now: Date = Date()) -> Date {
        Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now))!
    }
    /// Today's list (anything scheduled for a later day waits in Upcoming).
    var todayTasks: [TaskItem] { state.tasks.filter { ($0.planned ?? .distantPast) < Self.endOfToday() } }
    var upcomingTasks: [TaskItem] {
        state.tasks.filter { !$0.done && ($0.planned ?? .distantPast) >= Self.endOfToday() }
            .sorted { ($0.planned ?? .distantPast) < ($1.planned ?? .distantPast) }
    }
    // MARK: stats history
    static func dayID(_ now: Date = Date()) -> String { String(Int(Calendar.current.startOfDay(for: now).timeIntervalSince1970)) }
    func bumpStats(_ now: Date = Date(), _ change: (inout DayStats) -> Void) {
        var h = state.history ?? [:]
        let k = Self.dayID(now)
        var d = h[k] ?? DayStats()
        change(&d)
        h[k] = d
        let cutoff = Calendar.current.startOfDay(for: now).timeIntervalSince1970 - Week.keepFor
        state.history = h.filter { (Double($0.key) ?? 0) > cutoff }
    }
    /// Keeps today's "3 of 8 done" in the history (yesterday's checked-off items get cleared at the start of a new day).
    /// Progress plus the lock-in that's running now (split at the start of the day), so totals count it right away.
    func liveProgress(now: Date = Date()) -> Progress {
        var p = progress
        if let s = state.session {
            let running = max(0, s.focusedSeconds(now: now))
            let dayBegan = Calendar.current.startOfDay(for: now)
            // paused: the focused part stopped at the pause, so a session paused yesterday adds nothing to today
            let today = s.focusBeforeDay.map { max(0, running - $0) } ?? min(running, max(0, (s.pausedAt ?? now).timeIntervalSince(dayBegan)))
            if running - today > 0 { p.add(running - today, now: dayBegan.addingTimeInterval(-1)) }
            if today > 0 { p.add(today, now: now) }
        }
        return p
    }

    func noteTodayTasks() {
        let t = todayTasks
        let done = t.filter(\.done).count, total = t.count
        let cur = stats(Self.dayID())
        guard cur.tasksDone != done || cur.tasksTotal != total else { return }
        bumpStats { $0.tasksDone = done; $0.tasksTotal = total }
    }
    func stats(_ key: String) -> DayStats { state.history?[key] ?? DayStats() }
    /// The furthest week back with anything recorded, so the stats card stops there.
    func oldestWeekBack() -> Int {
        let logged = (state.history ?? [:]).filter { $0.value != DayStats() }.map(\.key)
        let focused = (state.progress?.byDay ?? [:]).filter { $0.value > 0 }.map(\.key)
        return Week.oldestBack(days: logged + focused)
    }

    /// Drops Today items with no text (except the one you're typing in).
    func removeEmptyTasks(except keep: UUID? = nil) {
        state.tasks.removeAll { $0.id != keep && $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
    /// A blank item right below `id`: under a sub-item it's another sub-item; under a main item it's a main item
    /// (after that item's sub-items). Returns its id for editing.
    func insertBlank(after id: UUID) -> UUID? {
        guard let i = state.tasks.firstIndex(where: { $0.id == id }) else { return nil }
        let sub = state.tasks[i].indent == true
        let end = sub ? i : (subItems(of: i).last ?? i)
        var t = TaskItem(text: "", area: state.tasks[i].kind)
        if sub { t.indent = true }
        state.tasks.insert(t, at: end + 1)
        return t.id
    }
    func addTaskOnTop(_ text: String) {
        let tagged = Area.takeTag(text)
        let p = DueParse.parse(tagged.text)
        let future = p.date.map { $0 >= Self.endOfToday() } ?? false
        let clean = p.text.lowercased()
        state.tasks.insert(TaskItem(text: clean, planned: future ? p.date : nil, area: tagged.area ?? Area.guess(clean)), at: 0)
    }
    /// Everything dated after today: Today to-dos waiting for their day + Later items you planned.
    var upcoming: [(item: TaskItem, fromLater: Bool)] {
        let end = Self.endOfToday()
        let later = backlog.filter { ($0.planned ?? .distantPast) >= end && !isInToday($0.id) }
        return (upcomingTasks.map { ($0, false) } + later.map { ($0, true) })
            .sorted { ($0.0.planned ?? .distantPast) < ($1.0.planned ?? .distantPast) }
            .map { (item: $0.0, fromLater: $0.1) }
    }
    /// Today/Upcoming to-do → Later (no date). Already-linked Later items just get un-scheduled.
    func moveTaskToLater(_ id: UUID) {
        guard let t = state.tasks.first(where: { $0.id == id }) else { return }
        removeTask(id)
        if let from = t.fromLater { plan(from, nil) } else {
            state.backlog = backlog + [TaskItem(text: t.text, added: Date(), area: t.kind)]
        }
    }
    /// Everything due tomorrow (dated to-dos + planned Later items).
    var dueTomorrow: [TaskItem] {
        let cal = Calendar.current
        return upcoming.map(\.item).filter { $0.planned.map { Calendar.current.isDateInTomorrow($0) } == true }
    }
    var progress: Progress { state.progress ?? Progress() }
    var accessory: String? { Growth.accessory(hours: progress.hours) }
    /// Adds focused time; returns the new accessory if this unlocked one.
    @discardableResult
    /// The moment a lock-in crosses into a new day, remember how much it already had (that part is yesterday's).
    func noteDayEdge(now: Date = Date()) {
        guard let s = state.session, s.focusBeforeDay == nil else { return }
        guard s.start < Calendar.current.startOfDay(for: now) else { return }
        state.session?.focusBeforeDay = max(0, s.focusedSeconds(now: now))
    }
    func recordFocus(_ secs: Double, now: Date = Date(), beforeDay: Double? = nil) -> String? {
        var p = progress
        let before = Growth.tier(hours: p.hours)
        // A session that ran past the start of the day: the part before it counts for yesterday.
        let dayBegan = Calendar.current.startOfDay(for: now)
        let today = beforeDay.map { max(0, secs - $0) } ?? min(max(0, secs), max(0, now.timeIntervalSince(dayBegan)))
        if secs - today > 0 { p.add(secs - today, now: dayBegan.addingTimeInterval(-1)) }
        if today > 0 { p.add(today, now: now) }
        state.progress = p
        return Growth.tier(hours: p.hours) > before ? Growth.accessory(hours: p.hours) : nil
    }
    func planTask(_ id: UUID, _ day: Date?) {
        if let i = state.tasks.firstIndex(where: { $0.id == id }) { state.tasks[i].planned = day }
    }
    func toggle(_ id: UUID) {
        guard let i = state.tasks.firstIndex(where: { $0.id == id }) else { return }
        state.tasks[i].done.toggle()
        let done = state.tasks[i].done
        var changed = 1
        // a main item takes its indented sub-items with it (checked or unchecked together)
        if state.tasks[i].indent != true {
            for j in subItems(of: i) where state.tasks[j].done != done { state.tasks[j].done = done; changed += 1 }
        }
        _ = changed
        noteTodayTasks()
        // finished something that came from Later → it's done there too
        for j in [i] + (state.tasks[i].indent != true ? subItems(of: i) : []) where done {
            if let from = state.tasks[j].fromLater { removeLater(from) }
        }
    }
    /// Display order for Today: each main item keeps its indented sub-items right under it (open ones first),
    /// and finished main items (with their sub-items) sink to the bottom of their section.
    nonisolated static func doneLast(_ items: [TaskItem]) -> [TaskItem] {
        var out: [TaskItem] = []
        for area in Area.allCases {
            var groups: [[TaskItem]] = []
            for t in items where t.kind == area {
                if t.indent == true, !groups.isEmpty { groups[groups.count - 1].append(t) } else { groups.append([t]) }
            }
            let sorted = groups.filter { !$0[0].done } + groups.filter { $0[0].done }
            for g in sorted { out += [g[0]] + g.dropFirst().filter { !$0.done } + g.dropFirst().filter(\.done) }
        }
        return out
    }
    /// The indented items right under task `i` in its section (stops at the next main item).
    func subItems(of i: Int) -> [Int] {
        let kind = state.tasks[i].kind
        var out: [Int] = []
        for j in state.tasks.indices.dropFirst(i + 1) where state.tasks[j].kind == kind {
            guard state.tasks[j].indent == true else { break }
            out.append(j)
        }
        return out
    }
    func renameTask(_ id: UUID, _ text: String) {
        if let i = state.tasks.firstIndex(where: { $0.id == id }) { state.tasks[i].text = text }
    }
    /// Saves Today's new order after a drag. What was carried takes the section of the heading it landed under.
    func reorderToday(_ lines: [DragKey], carried: [DragKey]) { state.tasks = Self.reordered(state.tasks, lines, carried: carried) }
    nonisolated static func reordered(_ tasks: [TaskItem], _ lines: [DragKey], carried: [DragKey]) -> [TaskItem] {
        var out = inOrder(tasks, lines.compactMap(\.rowID))
        var area: Area?
        for line in lines {
            if case .head(let a) = line { area = a }
            else if carried.contains(line), let area, let i = out.firstIndex(where: { $0.id == line.rowID }), out[i].kind != area { out[i].area = area }
        }
        return out
    }
    func setIndent(_ id: UUID, _ on: Bool) {
        guard let i = state.tasks.firstIndex(where: { $0.id == id }), (state.tasks[i].indent == true) != on else { return }
        state.tasks[i].indent = on ? true : nil
    }
    func setArea(_ id: UUID, _ area: Area) {
        if let i = state.tasks.firstIndex(where: { $0.id == id }) { state.tasks[i].area = area }
        var b = backlog
        if let i = b.firstIndex(where: { $0.id == id }) { b[i].area = area; state.backlog = b }
    }
    func removeTask(_ id: UUID) {
        if let from = state.tasks.first(where: { $0.id == id })?.fromLater { plan(from, nil) }   // so it doesn't come right back
        state.tasks.removeAll { $0.id == id }
    }
    /// Removes finished one-off items; daily items stay (they reset tomorrow).
    func clearDone() { state.tasks.removeAll { $0.done && !$0.isDaily } }
    /// New day: finished one-offs go away, daily items come back unchecked.
    func startNewDay() {
        clearDone()
        for i in state.tasks.indices where state.tasks[i].isDaily { state.tasks[i].done = false }
    }
    func toggleDaily(_ id: UUID) {
        if let i = state.tasks.firstIndex(where: { $0.id == id }) {
            state.tasks[i].daily = state.tasks[i].isDaily ? nil : true
            state.tasks[i].planned = nil
        }
    }

    // MARK: session
    func startSession(goal: String, end: Date?, untilDone: Bool = false) {
        state.session = Session(goal: goal, keywords: Keywords.extract(goal), start: Date(), end: end)
        if untilDone { state.session?.untilDone = true }
        state.recap = nil
        pruneLater()
    }

    func pause() {
        guard state.session?.isPaused == false else { return }
        state.session?.pausedAt = Date()
    }
    /// Resume: the timer picks up where it left off (end time moves later by however long you paused).
    func resume() {
        guard var s = state.session, let p = s.pausedAt else { return }
        let gap = Date().timeIntervalSince(p)
        s.pausedTotal = (s.pausedTotal ?? 0) + gap
        s.end = s.end?.addingTimeInterval(gap)
        s.pausedAt = nil
        s.autoPaused = nil
        s.sleepPaused = nil
        state.session = s
    }

    func extend(minutes: Int) {
        guard var s = state.session else { return }
        let base = max(Date(), s.end ?? Date())
        s.end = base.addingTimeInterval(Double(minutes) * 60)
        s.timeUpAsked = false
        state.session = s
    }

    func addKeyword(_ k: String) {
        let k = k.lowercased().trimmingCharacters(in: .whitespaces)
        guard !k.isEmpty, state.session?.keywords.contains(k) == false else { return }
        state.session?.keywords.append(k)
    }
    /// Removing "bio 2200" also removes its other spellings.
    func removeKeyword(_ k: String) {
        let gone = Set(Keywords.variants(k))
        state.session?.keywords.removeAll { gone.contains($0) }
    }

    func endSession() {
        state.session = nil
        state.recap = nil
        pruneLater()
    }

    // MARK: closed for later: tabs Blobby closed, kept for a day so you can get back to them
    /// What's still worth showing (closed in the last day), newest first.
    var recentLater: [LaterItem] {
        let cutoff = Rules.last5AM(Date())   // closed tabs clear out every morning at 5am
        return state.later.filter { ($0.closedAt ?? .distantPast) > cutoff }
    }
    func pruneLater() {
        let keep = recentLater
        if keep.count != state.later.count { state.later = keep }
    }
    func saveClosed(url: String, title: String) {
        var l = state.later.filter { $0.url != url }
        l.insert(LaterItem(url: url, title: title.isEmpty ? url : title), at: 0)
        state.later = Array(l.prefix(50))
    }
}

enum DueParse {
    private static let weekdays: [(String, Int)] = [
        ("sunday", 1), ("sun", 1), ("monday", 2), ("mon", 2), ("tuesday", 3), ("tues", 3), ("tue", 3),
        ("wednesday", 4), ("weds", 4), ("wed", 4), ("thursday", 5), ("thurs", 5), ("thur", 5), ("thu", 5),
        ("friday", 6), ("fri", 6), ("saturday", 7), ("sat", 7)]
    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    /// "ask prof abt extra credit monday" → ("ask prof abt extra credit", next Monday)
    /// Understands today/tonight, tomorrow/tmrw, weekdays (optionally "on"/"by"/"next"), "dec 3", "12/3".
    static func parse(_ raw: String, now: Date = Date()) -> (text: String, date: Date?) {
        let cal = Calendar.current
        let today = Calendar.current.startOfDay(for: now)
        var text = raw
        var date: Date?

        func take(_ pattern: String) -> [String]? {
            guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
            let ns = text as NSString
            guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
            let groups = (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
            text = ns.replacingCharacters(in: m.range, with: " ")
            return groups
        }
        let lead = #"(?:\s+(?:on|by|due|this|next)\b)?"#

        if take(lead + #"\s+(?:today|tonight)\b"#) != nil || take(#"^(?:today|tonight)\s+"#) != nil {
            date = today
        } else if take(lead + #"\s+(?:tomorrow|tmrw|tmr)\b"#) != nil || take(#"^(?:tomorrow|tmrw|tmr)\s+"#) != nil {
            date = cal.date(byAdding: .day, value: 1, to: today)
        } else if let g = take(#"(?:\s+(?:on|by|due))?\s+(?:(next)\s+)?("# + weekdays.map(\.0).joined(separator: "|") + #")\b"#) {
            let wd = weekdays.first { $0.0 == g[2].lowercased() }!.1
            var d = cal.nextDate(after: today.addingTimeInterval(-1), matching: DateComponents(weekday: wd), matchingPolicy: .nextTime)!
            if !g[1].isEmpty && d == today { d = cal.date(byAdding: .day, value: 7, to: d)! }
            date = d
        } else if let g = take(#"(?:\s+(?:on|by|due))?\s+("# + months.joined(separator: "|") + #")[a-z]*\.?\s+(\d{1,2})(?:st|nd|rd|th)?\b"#) {
            let month = months.firstIndex(of: String(g[1].lowercased().prefix(3)))! + 1
            date = Self.nextDate(month: month, day: Int(g[2]) ?? 1, today: today)
        } else if let g = take(#"(?:\s+(?:on|by|due))?\s+(\d{1,2})/(\d{1,2})\b"#) {
            date = Self.nextDate(month: Int(g[1]) ?? 1, day: Int(g[2]) ?? 1, today: today)
        }
        let clean = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        return (clean.isEmpty ? raw : clean, date)
    }

    private static func nextDate(month: Int, day: Int, today: Date) -> Date? {
        let cal = Calendar.current
        var c = cal.dateComponents([.year], from: today)
        c.month = month; c.day = day
        guard var d = cal.date(from: c) else { return nil }
        if d < today { c.year! += 1; d = cal.date(from: c) ?? d }
        return d
    }
}

enum Commands {
    /// "lock in on bio 2200 exam for 90m" / "lock in on cover letter until 6pm"
    static func parseLockIn(_ raw: String, now: Date = Date()) -> (goal: String, end: Date?)? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        let lower = text.lowercased()
        let prefixes = ["lock in on ", "lock in: ", "lock in ", "lockin "]
        guard let p = prefixes.first(where: { lower.hasPrefix($0) }) else { return nil }
        var goal = String(text.dropFirst(p.count))
        var end: Date?

        if let m = goal.range(of: #"\s+for\s+(\d+)\s*(m|min|mins|minutes|h|hr|hrs|hour|hours)\b"#, options: [.regularExpression, .caseInsensitive]) {
            let chunk = goal[m].lowercased()
            let n = Double(chunk.filter(\.isNumber)) ?? 0
            let isHours = chunk.range(of: #"\d\s*h"#, options: .regularExpression) != nil
            end = now.addingTimeInterval(n * (isHours ? 3600 : 60))
            goal.removeSubrange(m)
        } else if let m = goal.range(of: #"\s+until\s+(\d{1,2})(:\d{2})?\s*(am|pm)?"#, options: [.regularExpression, .caseInsensitive]) {
            let chunk = goal[m].lowercased()
            let nums = chunk.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            var hour = nums.first ?? 0
            let minute = nums.count > 1 ? nums[1] : 0
            if chunk.contains("pm"), hour < 12 { hour += 12 }
            if chunk.contains("am"), hour == 12 { hour = 0 }
            if !chunk.contains("am"), !chunk.contains("pm"), hour < 8 { hour += 12 } // "until 6" means 6pm
            var d = Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: now) ?? now
            if d <= now { d = d.addingTimeInterval(86400) }
            end = d
            goal.removeSubrange(m)
        }
        goal = goal.trimmingCharacters(in: .whitespaces)
        return goal.isEmpty ? nil : (goal, end)
    }
}
