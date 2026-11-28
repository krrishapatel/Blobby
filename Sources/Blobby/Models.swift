import Foundation
import Combine

struct TaskItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var done = false
    var added: Date?       // Later items: when it went in (to spot ones sitting too long)
    var planned: Date?     // Later items: the day you planned to do it
    var fromLater: UUID?   // Today items: the Later item it came from (checked off → removed from Later)
}

/// Quick "plan for…" choices for Later items.
enum PlanDay: CaseIterable {
    case today, tomorrow, weekend, nextWeek
    var title: String {
        switch self { case .today: return "Today"; case .tomorrow: return "Tomorrow"; case .weekend: return "This weekend"; case .nextWeek: return "Next week" }
    }
    func date(from now: Date = Date()) -> Date {
        let cal = Calendar.current
        let start = cal.startOfDay(for: now)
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
        if cal.isDateInToday(d) || d < cal.startOfDay(for: now) { return "Today" }
        if cal.isDateInTomorrow(d) { return "Tomorrow" }
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: d).day ?? 0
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

struct SessionStats: Codable {
    var interventions = 0
    var awaySeconds: Double = 0
    var distractions: [String: Int] = [:]
}

struct Session: Codable {
    var goal: String
    var keywords: [String]
    var approvedHosts: [String] = []
    var start: Date
    var end: Date?
    var stats = SessionStats()
    var timeUpAsked = false

    var isTimeUp: Bool { end.map { Date() >= $0 } ?? false }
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
}

struct SavedState: Codable {
    var tasks: [TaskItem] = []
    var session: Session?
    var recap: Recap?
    var later: [LaterItem] = []
    var notes: String?   // free-form "what I wanna get done today"
    var goals: [Goal]?   // long-term goals (optional so older saves still load)
    var backlog: [TaskItem]?   // "Later" tab: someday stuff, not today
    var laterNotes: String?    // free-form notes on the Later tab
}

@MainActor
final class Store: ObservableObject {
    @Published var state: SavedState { didSet { scheduleSave() } }
    @Published var automationHint: String?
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
            if saved.session == nil { state.later.removeAll() }   // leftover from an old session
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
    func addLater(_ text: String) { state.backlog = backlog + [TaskItem(text: text.lowercased(), added: Date())] }
    func renameLater(_ id: UUID, _ text: String) {
        var b = backlog
        if let i = b.firstIndex(where: { $0.id == id }) { b[i].text = text; state.backlog = b }
    }
    func removeLater(_ id: UUID) { state.backlog = backlog.filter { $0.id != id } }
    func moveLater(_ id: UUID, onto target: UUID) {
        var b = backlog
        guard let from = b.firstIndex(where: { $0.id == id }),
              let to = b.firstIndex(where: { $0.id == target }), from != to else { return }
        b.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        state.backlog = b
    }
    /// Later → Today
    /// Later → Today. It stays in Later (marked "in Today") until you check it off.
    func pullToToday(_ id: UUID) {
        guard let item = backlog.first(where: { $0.id == id }), !isInToday(id) else { return }
        state.tasks.append(TaskItem(text: item.text.lowercased(), fromLater: id))
    }
    func isInToday(_ laterID: UUID) -> Bool { state.tasks.contains { $0.fromLater == laterID && !$0.done } }

    func plan(_ id: UUID, _ day: Date?) {
        var b = backlog
        if let i = b.firstIndex(where: { $0.id == id }) { b[i].planned = day; state.backlog = b }
    }

    static let staleAfterDays = 7
    /// Later items to suggest under Today: planned for today (or overdue), or sitting a week+ with no plan.
    func laterDue(now: Date = Date()) -> [TaskItem] {
        let cal = Calendar.current
        let endOfToday = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now))!
        return backlog.filter { t in
            guard !isInToday(t.id) else { return false }
            if let p = t.planned { return p < endOfToday }
            guard let added = t.added else { return false }
            return (cal.dateComponents([.day], from: added, to: now).day ?? 0) >= Self.staleAfterDays
        }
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
    func moveGoal(_ id: UUID, onto target: UUID) {
        var g = goals
        guard let from = g.firstIndex(where: { $0.id == id }),
              let to = g.firstIndex(where: { $0.id == target }), from != to else { return }
        g.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        state.goals = g
    }
    func removeGoal(_ id: UUID) { state.goals = goals.filter { $0.id != id } }

    func addTask(_ text: String) { state.tasks.append(TaskItem(text: text.lowercased())) }
    func toggle(_ id: UUID) {
        guard let i = state.tasks.firstIndex(where: { $0.id == id }) else { return }
        state.tasks[i].done.toggle()
        // finished something that came from Later → it's done there too
        if state.tasks[i].done, let from = state.tasks[i].fromLater { removeLater(from) }
    }
    func renameTask(_ id: UUID, _ text: String) {
        if let i = state.tasks.firstIndex(where: { $0.id == id }) { state.tasks[i].text = text }
    }
    /// Move `id` into `target`'s spot (drag-to-reorder).
    func moveTask(_ id: UUID, onto target: UUID) {
        guard let from = state.tasks.firstIndex(where: { $0.id == id }),
              let to = state.tasks.firstIndex(where: { $0.id == target }), from != to else { return }
        state.tasks.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
    }
    func removeTask(_ id: UUID) { state.tasks.removeAll { $0.id == id } }
    func clearDone() { state.tasks.removeAll { $0.done } }

    // MARK: session
    func startSession(goal: String, end: Date?) {
        state.session = Session(goal: goal, keywords: Keywords.extract(goal), start: Date(), end: end)
        state.recap = nil
        state.later.removeAll()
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
    func removeKeyword(_ k: String) { state.session?.keywords.removeAll { $0 == k } }

    func endSession() {
        state.session = nil
        state.recap = nil
        state.later.removeAll()
    }
}

enum Commands {
    /// "lock in on bio 2100 exam for 90m" / "lock in on cover letter until 6pm"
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
