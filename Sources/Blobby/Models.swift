import Foundation
import Combine

struct TaskItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var done = false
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
}

@MainActor
final class Store: ObservableObject {
    @Published var state: SavedState { didSet { scheduleSave() } }
    @Published var automationHint: String?

    private var saveWork: DispatchWorkItem?

    static var fileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Blobby/state.json")
    }

    init() {
        if let data = try? Data(contentsOf: Self.fileURL),
           let saved = try? JSONDecoder().decode(SavedState.self, from: data) {
            state = saved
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
    func addTask(_ text: String) { state.tasks.append(TaskItem(text: text)) }
    func toggle(_ id: UUID) {
        if let i = state.tasks.firstIndex(where: { $0.id == id }) { state.tasks[i].done.toggle() }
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
