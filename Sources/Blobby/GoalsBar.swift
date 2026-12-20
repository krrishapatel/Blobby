import AppKit
import SwiftUI
import Combine
import UniformTypeIdentifiers

struct BarActions {
    var start: (String, Date?) -> Void
    var end: () -> Void
    var extend: (Int) -> Void
    var pause: () -> Void = {}
    var resume: () -> Void = {}
    var cornerChanged: () -> Void = {}   // the blob-in-corner switch was flipped
    var startUntilDone: (String) -> Void = { _ in }   // no timer: ends when you tap Done
    var finish: () -> Void = {}          // Done: you finished the thing
    var notYet: () -> Void = {}          // "finished?" → not yet
}

@MainActor
final class BarUI: ObservableObject {
    weak var window: NSWindow?
    @Published var expanded = false {
        // reopen on Today, with Upcoming folded and Notes back to page 1 at its normal size (switching tabs keeps them)
        didSet { if !expanded { showUpcoming = false; laterNotesHeight = NoteFormat.height(lines: 4); tab = .today; notePage = 0; showStats = false } }
    }
    @Published var notesExpanded = false
    @Published var laterNotesHeight: CGFloat = NoteFormat.height(lines: 4)   // drag the bottom edge to change
    @Published var showStats = false                // the week's stats card (tap the hours line)
    @Published var notePage = 0                     // which note page is on top
    @Published var confirmingEnd = false
    @Published var showLater = false
    @Published var showConnect = false
    @Published var tab: Tab = .today {
        didSet { if tab != oldValue { showStats = false } }   // the stats card closes when you switch tabs
    }
    @Published var morningIndex: Int?   // morning check-in: which goal is showing (count = the final question)
    @Published var showUpcoming = false
    @Published var previewTimeUp = false   // blobby://timeup: show the time's-up row without ending your timer
    @Published var focusRequest = 0   // bumped by ⌃⌥B to put the cursor in the main field
    @Published var editingTask: UUID?
    var pendingBlank: UUID?
    @Published var pickingDay: UUID?      // the to-do whose "Pick a day…" calendar is open
    var blankOpenedAt = Date.distantPast   // focus hiccups right after Return opens a line shouldn't close it   // the new line Return just made, before it opens for typing (so cleanup leaves it alone)
    var statsFrame: CGRect = .zero      // the hours line + stats card, in window coords (clicks elsewhere close it)
    var editingFrame: CGRect = .zero    // where the item being edited is, in window coords
    @Published var editingGoal: UUID?   // published so the bar resizes when the extra line appears
    @Published var tucked = false        // folded into the screen edge as a little peeking tab
    var tuckedRight = true
    enum Tab { case today, later, goals }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 420
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > maxW, x > 0 { x = 0; y += rowH + spacing; rowH = 0 }
            x += sz.width + spacing; rowH = max(rowH, sz.height); widest = max(widest, x)
        }
        return CGSize(width: min(widest, maxW), height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing; rowH = max(rowH, sz.height)
        }
    }
}

struct Chip: View {
    @ObservedObject private var themeStore = ThemeStore.shared   // redraw when the theme flips
    var text: String
    var onRemove: (() -> Void)?
    var body: some View {
        HStack(spacing: 4) {
            Text(text)
            if let onRemove {
                Button(action: onRemove) { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                    .buttonStyle(.plain)
            }
        }
        .font(.system(size: 11, weight: .medium, design: .rounded))
        .foregroundColor(Palette.ink)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Capsule().fill(Palette.fill.opacity(0.7)))
    }
}

struct MiniBlob: View {
    var accessory: String?
    var body: some View {
        BlobArt(mood: .calm, accessory: accessory).frame(width: 24, height: 21)
    }
}

struct GoalsBarView: View {
    @ObservedObject private var themeStore = ThemeStore.shared
    @AppStorage("blobStaysInCorner") private var blobInCorner = false
    @AppStorage("tuckBar") private var tuckOn = true
    @ObservedObject var store: Store
    @ObservedObject var ui: BarUI
    @ObservedObject var feeds: Feeds
    let actions: BarActions
    @State private var canvasURLField = ""
    @State private var ghostHover: String?   // the suggestion row under the mouse (its buttons show only then)
    @State private var canvasTokenField = ""
    @State private var edTokenField = ""

    @State private var goalText = ""
    @State private var minutes = 60
    @State private var phrase = ""
    @State private var phraseError = false
    @State private var newTask = ""
    // one per list; not observed here, so a drag only redraws the rows
    @State private var todayDrag = ListDrag()
    @State private var laterDrag = ListDrag()
    @State private var goalDrag = ListDrag()
    @State private var newGoal = ""
    @State private var newLater = ""
    @State private var renamingPage: Int?
    @State private var pageName = ""
    @State private var showDeleted = false          // Notes: the Recently deleted list instead of the page
    @State private var confirmClearDeleted = false
    @State private var confirmForget: UUID?          // one Recently Deleted page waiting on "delete for good?"
    @State private var clearAskWatch: [Any] = []     // while "delete these for good?" is up: any other click means no
    @ObservedObject private var fmt = NoteFormat.shared
    @State private var draggingPage: (id: UUID, from: Int)?   // a page dot being dragged to reorder
    @FocusState private var pageNameFocused: Bool
    @State private var morningAnswer = ""
    @FocusState private var mainField: MainField?
    enum MainField: Hashable { case lockIn, addToday }
    @State private var hovered: UUID?   // row under the mouse: only it shows its ✕
    @FocusState private var goalFocus: GoalField?
    enum GoalField: Hashable { case text(UUID), why(UUID) }
    @FocusState private var editFocused: Bool

    static let quitPhrase = "i am choosing to stop"

    var body: some View {
        // colors blend in place when the theme flips (no rebuild, so nothing closes/reopens)
        themed.animation(.easeInOut(duration: 0.35), value: themeStore.theme)
    }

    private var themed: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if ui.expanded {
                pill
                card
            } else if ui.tucked {
                EdgeTab(session: store.state.session, right: ui.tuckedRight)
                    .contentShape(Rectangle())
                    .onTapGesture { ui.expanded = true }
                    .transition(.opacity)
            } else {
                blobButton
            }
        }
        .padding(ui.tucked ? 0 : 8)
        .frame(width: ui.expanded ? 450 : nil)
        .tint(Palette.stroke)   // theme-colored typing cursor and accents instead of system blue
        .focusEffectDisabled()   // no blue focus ring around text boxes
        // content stays pinned to the top while the window animates to its new size (no bump)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .onChange(of: ui.focusRequest) {
            ui.tab = .today
            // not locked in → "what are you locking in on?"; locked in → "add something for today"
            DispatchQueue.main.async { mainField = store.state.session == nil ? .lockIn : .addToday }
        }
    }

    // MARK: collapsed: just the blob (sleepy when idle, ring = time left when locked in)
    private var blobButton: some View {
        let s = store.state.session
        return VStack(spacing: 3) {
            ZStack {
                if let s {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        ZStack {
                            Circle().stroke(Palette.fill.opacity(0.35), lineWidth: 3)
                            Circle()
                                .trim(from: 0, to: Self.fractionLeft(s, now: ctx.date))
                                .stroke(Palette.stroke, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                        .padding(2.5)
                    }
                }
                BlobArt(mood: s == nil ? .sleepy : (s!.isTimeUp ? .happy : .calm), accessory: store.accessory)
                    .frame(width: s == nil ? 38 : 28, height: s == nil ? 34 : 25)
            }
            .frame(width: 46, height: 46)
            if let s {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text(Self.clock(s, now: ctx.date))
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(s.isTimeUp ? Palette.stroke : Color.secondary)
                }
            }
        }
        .contentShape(Rectangle())
        .modifier(MovesWindow(ui: ui) { ui.expanded = true })
        .help(s.map { "Locked in: \($0.goal)" } ?? "Click to lock in")
    }

    static func fractionLeft(_ s: Session, now: Date) -> CGFloat {
        if let p = s.progress { return CGFloat(p) }   // until done: the dark part fills up as the lecture goes
        guard let end = s.end else { return 1 }
        let total = end.timeIntervalSince(s.start) - (s.pausedTotal ?? 0)
        guard total > 0 else { return 0 }
        return CGFloat(max(0, min(1, end.timeIntervalSince(s.pausedAt ?? now) / total)))
    }

    // MARK: collapsed pill
    private var pill: some View {
        HStack(spacing: 10) {
            MiniBlob(accessory: store.accessory)
            Text(store.state.session.map { ($0.isPaused ? "Paused: " : "Locked in: ") + $0.goal } ?? "Not locked in")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .lineLimit(1)
            Spacer(minLength: 8)
            if let s = store.state.session {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Label(Self.clock(s, now: ctx.date), systemImage: "clock")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(s.end.map { ctx.date >= $0 } == true ? Palette.stroke : Color.secondary)
                }
            }
            // chevron, theme blob, quit: packed tight together
            HStack(spacing: 7) {
                Button { ui.expanded.toggle(); ui.editingGoal = nil } label: {
                    Image(systemName: ui.expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // tap to switch pink ↔ lavender
                Button { withAnimation(.easeInOut(duration: 0.35)) { themeStore.toggle() } } label: {
                    ThemeBuddy(theme: themeStore.theme)
                }
                .buttonStyle(.plain)
                .help(themeStore.theme == .pink ? "Switch to lavender" : "Switch to pink")
                // shrink into the little corner triangle when the mouse is away
                Button { withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { tuckOn.toggle() } } label: {
                    GumdropTriangle(on: tuckOn)
                        .offset(y: -1)   // its point sits low; line its middle up with the blob and power button
                }
                .buttonStyle(.plain)
                .help(tuckOn ? "Shrinks to a triangle in the corner (click to keep it full size)"
                             : "Stays full size (click to shrink to a triangle in the corner)")
                // locked in: keep the blob in the corner, or only show it when it has something to say
                if store.state.session != nil {
                    Button { blobInCorner.toggle(); actions.cornerChanged() } label: {
                        // open eye = sitting in the corner watching, closed eye = hiding until it's needed
                        CuteEye(open: blobInCorner)
                    }
                    .buttonStyle(.plain)
                    .help(blobInCorner ? "Blob stays in the corner (click to only show it when needed)"
                                       : "Blob only pops up when needed (click to keep it in the corner)")
                }
                Button { NSApp.terminate(nil) } label: {
                    Image(systemName: "power").font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(.plain).foregroundStyle(.tertiary).help("Quit Blobby")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Capsule().fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(Capsule().stroke(Color.primary.opacity(0.12), lineWidth: 0.5))
        .contentShape(Capsule())
        // clicking the bar only opens it; it folds up when you click outside Blobby (or tap the chevron)
        .modifier(MovesWindow(ui: ui) { if !ui.expanded { ui.expanded = true; ui.editingGoal = nil } })
    }

    static func clock(_ s: Session, now: Date) -> String {
        func fmt(_ t: TimeInterval) -> String {
            let t = Int(t), h = t / 3600, m = (t % 3600) / 60, sec = t % 60
            return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%02d:%02d", m, sec)
        }
        let ref = s.pausedAt ?? now   // frozen while paused
        if let end = s.end {
            let left = end.timeIntervalSince(ref)
            return left <= 0 ? "time's up" : fmt(left)
        }
        let up = "+" + fmt(ref.timeIntervalSince(s.start) - (s.pausedTotal ?? 0))
        if let p = s.progress { return up + " · \(Int((p * 100).rounded()))%" }
        return up
    }

    // MARK: expanded card
    private var card: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let hint = store.chatHint {
                Label(hint, systemImage: "text.bubble")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let hint = store.automationHint {
                Label(hint, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if ui.morningIndex != nil {
                morningView
            } else {
            tabPicker
            if ui.tab == .later {
                backlogSection
            } else if ui.tab == .goals {
                goalsSection
            } else {
                if let s = store.state.session {
                    // re-render every second so "Time's up! Keep going?" shows the moment the timer hits zero
                    TimelineView(.periodic(from: .now, by: 1)) { _ in sessionSection(s) }
                } else {
                    if ui.previewTimeUp { timeUpRow }
                    startSection
                }
                Divider()
                todaySection
            }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.12), lineWidth: 0.5))
    }

    // MARK: morning check-in: read your goals, then pick one thing for today
    private var morningView: some View {
        let goals = store.goals
        let i = ui.morningIndex ?? 0
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Icons.text("good morning 💗").font(.system(size: 16, weight: .semibold, design: .rounded))
                Spacer()
                HStack(spacing: 4) {
                    ForEach(0...goals.count, id: \.self) { k in
                        Circle().fill(k <= i ? Palette.stroke : Palette.fill.opacity(0.5)).frame(width: 5, height: 5)
                    }
                }
            }
            if i < goals.count {
                let g = goals[i]
                VStack(alignment: .leading, spacing: 4) {
                    (Text("✦ ").foregroundColor(Palette.stroke) + Text(g.text))
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                        .fixedSize(horizontal: false, vertical: true)
                    let subs = g.why.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !subs.isEmpty {
                        Text(subs).font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12).fill(Palette.fill.opacity(0.25)))
                .contentShape(Rectangle())
                .onTapGesture { ui.morningIndex = i + 1 }
                HStack {
                    Spacer()
                    Button(i == goals.count - 1 ? "done" : "next") { ui.morningIndex = i + 1 }
                        .buttonStyle(.borderedProminent).tint(Palette.stroke)
                        .keyboardShortcut(.defaultAction)
                }
            } else {
                Text("what's one thing today that moves you toward these?")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .fixedSize(horizontal: false, vertical: true)
                TextField("one thing for today", text: $morningAnswer)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { finishMorning(add: true) }
                HStack {
                    Spacer()
                    // no skipping: you have to name one thing before the check-in closes
                    Button("add to today") { finishMorning(add: true) }
                        .buttonStyle(.borderedProminent).tint(Palette.stroke)
                        .disabled(morningAnswer.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func finishMorning(add: Bool) {
        let t = morningAnswer.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }   // an answer is required
        if add && !t.isEmpty { store.addTaskOnTop(t) }
        morningAnswer = ""
        ui.morningIndex = nil
        ui.tab = .today
        UserDefaults.standard.set(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970, forKey: "morningDoneDay")
    }

    private var tabPicker: some View {
        HStack(spacing: 4) {
            tabButton("Today", .today)
            tabButton("Later", .later)
            tabButton("Goals", .goals)
            Spacer()
        }
    }

    private func tabButton(_ title: String, _ tab: BarUI.Tab) -> some View {
        let on = ui.tab == tab
        return Text(title)
            .font(.system(size: 12, weight: on ? .semibold : .regular, design: .rounded))
            .foregroundStyle(on ? Color.primary : Color.secondary)
            .padding(.horizontal, 11).padding(.vertical, 4)
            .background(Capsule().fill(on ? Palette.fill.opacity(0.35) : Color.clear))
            .contentShape(Capsule())
            .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { ui.tab = tab }; ui.editingGoal = nil }
    }

    // MARK: long-term goals (no checkboxes, just something to look back at)
    private var goalsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if store.goals.isEmpty {
                Text("The big stuff you're working toward. Blobby will remind you of these when you lock in or get distracted.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 8) {
            ForEach(store.goals) { g in
                let editing = ui.editingGoal == g.id
                HStack(alignment: .top, spacing: 8) {
                    Text("✦").font(.system(size: 12)).foregroundStyle(Palette.stroke).padding(.top, 1)
                    VStack(alignment: .leading, spacing: 2) {
                        if editing {
                            TextField("Goal", text: Binding(get: { g.text }, set: { store.updateGoal(g.id, text: $0) }), axis: .vertical)
                                .textFieldStyle(.plain)
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .focused($goalFocus, equals: .text(g.id))
                                .onSubmit { goalFocus = .why(g.id) }   // Return drops to the extra line
                            TextField("", text: Binding(get: { g.why }, set: { store.updateGoal(g.id, why: $0) }), axis: .vertical)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .focused($goalFocus, equals: .why(g.id))
                                // Tab = break the line right where the cursor is (works mid-sentence too)
                                .onKeyPress(.tab) { Self.breakLineAtCursor() ? .handled : .ignored }
                                .onSubmit {
                                    // Return = new sub-line at the cursor; Return on an empty last line = done
                                    let tv = Self.activeTextView()
                                    let atEnd = tv.map { $0.selectedRange().location >= ($0.string as NSString).length } ?? true
                                    if atEnd && (g.why.isEmpty || g.why.hasSuffix("\n")) {
                                        store.updateGoal(g.id, why: g.why.trimmingCharacters(in: .whitespacesAndNewlines))
                                        goalFocus = nil
                                    } else if !Self.breakLineAtCursor() {
                                        store.updateGoal(g.id, why: g.why + "\n")
                                    }
                                }
                        } else {
                            // plain text: drag to reorder, click to edit
                            Text(g.text)
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .fixedSize(horizontal: false, vertical: true)
                            let subs = g.why.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !subs.isEmpty {
                                Text(subs).font(.system(size: 12)).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard !editing else { return }
                        ui.editingGoal = g.id
                        DispatchQueue.main.async { goalFocus = .text(g.id) }
                    }
                    Spacer(minLength: 4)
                    Button { store.removeGoal(g.id) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) }
                        .buttonStyle(.plain).foregroundStyle(.tertiary).help("Remove goal")
                        .opacity(hovered == g.id ? 1 : 0).allowsHitTesting(hovered == g.id)
                }
                .onHover { over in hover(g.id, over) }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Palette.fill.opacity(0.18)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.1), lineWidth: 0.5))
                .modifier(TracksEditFrame(ui: ui, active: editing))
                .contentShape(Rectangle())
                .modifier(DragRow(drag: goalDrag, key: .row(g.id), space: "goals"))
                .simultaneousGesture(rowDrag(goalDrag, .row(g.id), order: { store.goals.map { .row($0.id) } }) { order, _, _ in
                    store.reorderGoals(order.compactMap(\.rowID))
                }, including: editing ? .subviews : .all)
            }
            }
            .modifier(DragList(drag: goalDrag, space: "goals"))
            .onChange(of: goalFocus) {
                // clicked away from the goal being edited → back to compact; an emptied goal is removed
                guard goalFocus == nil, let id = ui.editingGoal else { return }
                ui.editingGoal = nil
                if let g = store.goals.first(where: { $0.id == id }) {
                    let tidy = g.why.trimmingCharacters(in: .whitespacesAndNewlines)
                    if tidy != g.why { store.updateGoal(id, why: tidy) }
                }
                if let g = store.goals.first(where: { $0.id == id }), g.text.trimmingCharacters(in: .whitespaces).isEmpty {
                    store.removeGoal(id)
                }
            }
            HStack(spacing: 8) {
                Image(systemName: "plus").font(.system(size: 11)).foregroundStyle(.tertiary)
                TextField("Add a long-term goal", text: $newGoal)
                    .textFieldStyle(.plain).font(.system(size: 12))
                    .onSubmit {
                        let t = newGoal.trimmingCharacters(in: .whitespaces)
                        if !t.isEmpty { store.addGoal(t) }
                        newGoal = ""
                    }
            }
            .padding(.horizontal, 10)
        }
    }

    /// "today 25m · 12h total · (flame) 3-day streak"
    private var timeUpRow: some View {
        HStack {
            Text("Time's up! Keep going?").font(.system(size: 14, weight: .semibold, design: .rounded))
            Spacer()
            Menu("Keep going") {
                ForEach(Array(stride(from: 10, through: 120, by: 10)), id: \.self) { m in
                    Button("+\(m) min") { actions.extend(m) }
                }
            }
            .fixedSize()
            Button("I'm done") { actions.end() }.buttonStyle(.borderedProminent).tint(Palette.stroke)
        }
    }

    private var progressFooter: some View {
        // ticks every 6 min (0.1h, the smallest step the hours show) so a running session counts right away, not only once it ends
        TimelineView(.periodic(from: .now, by: 360)) { ctx in progressLine(now: ctx.date) }
    }

    private func progressLine(now: Date) -> some View {
        let p = store.liveProgress(now: now)
        let todayKey = Calendar.current.startOfDay(for: now).timeIntervalSince1970
        let todayHours = p.dayKey == todayKey ? p.daySeconds / 3600 : 0
        let streak = p.currentStreak(now: now)
        return HStack(spacing: 4) {
            let week = p.thisWeek(now: now)
            Text("today \(Growth.hoursText(todayHours)) · \(Growth.hoursText(week.seconds / 3600)) this week · \(Growth.hoursText(week.seconds / 3600 / Double(week.days)))/day")
                .help("\(Growth.hoursText(p.hours)) locked in all time")
            if streak > 0 {
                Text("·")
                // a flame in the theme color (pink or lavender), same icon either way
                Image(systemName: "flame.fill").foregroundStyle(Palette.stroke)
                Text("\(streak)-day streak")
            }
        }
        .font(.caption).foregroundStyle(.tertiary)
        .padding(.top, 4)
    }

    private var startSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What are you locking in on?").font(.system(size: 14, weight: .semibold, design: .rounded))
            HStack {
                TextField("exam, homework, interview prep…", text: $goalText)
                    .focused($mainField, equals: .lockIn)
                    .textFieldStyle(.roundedBorder)
                    .overlay { completionGhost }
                    .onKeyPress(.tab) {
                        guard let full = completion else { return .ignored }
                        goalText = full
                        return .handled
                    }
                    // → does the same, but only at the end of the text (anywhere else it just moves the cursor)
                    .onKeyPress(keys: [.rightArrow]) { press in
                        guard press.modifiers.isDisjoint(with: [.shift, .command, .option, .control]),
                              let full = completion, let tv = Self.activeTextView(),
                              tv.selectedRange() == NSRange(location: (tv.string as NSString).length, length: 0) else { return .ignored }
                        goalText = full
                        return .handled
                    }
                    .onSubmit(startFromField)
                // native menu (arrow keys, type-to-jump, drag-select) behind a cute pink pill
                Menu {
                    Picker("", selection: $minutes) {
                        ForEach(Array(stride(from: 10, through: 120, by: 10)), id: \.self) { m in
                            Text("\(m) min").tag(m)
                        }
                        Text("No timer").tag(0)
                        Text("Until done").tag(-1)
                    }
                    .pickerStyle(.inline).labelsHidden()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: minutes == 0 ? "infinity" : minutes < 0 ? "checkmark.circle" : "timer").font(.system(size: 10, weight: .semibold))
                        Text(minutes == 0 ? "No timer" : minutes < 0 ? "Until done" : "\(minutes) min").font(.system(size: 12, weight: .medium, design: .rounded))
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).opacity(0.7)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10).frame(height: 24)
                    .background(Capsule().fill(Palette.fill.opacity(0.35)))   // same soft pink as the selected tab
                    .contentShape(Capsule())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .fixedSize()
                Button("Lock in", action: startFromField)
                    .disabled(goalText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if store.focusShortcutsMissing {
                HStack(spacing: 4) {
                    Text("Want your phone silenced while you're locked in?").font(.caption).foregroundStyle(.tertiary)
                    Button("Set it up") { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Shortcuts.app")) }
                        .buttonStyle(.link).font(.caption)
                        .help("Make a shortcut named “Blobby Focus On” (Set Focus → Do Not Disturb on)")
                }
            }
            let kws = Keywords.extract(goalText)
            if !kws.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Text("Allows tabs, emails and files mentioning").font(.caption).foregroundStyle(.secondary)
                    FlowLayout { ForEach(Keywords.display(kws), id: \.self) { Chip(text: $0) } }
                }
            }
        }
    }

    /// The to-do from Today that finishes what you're typing in the lock-in box.
    private var completion: String? {
        guard mainField == .lockIn else { return nil }
        return Completion.match(goalText, in: todayLines.compactMap { if case .task(let t, _) = $0, !t.done { return t.text }; return nil })
    }

    /// The rest of that to-do in faded text right after the cursor, with a small "tab" at the end.
    private var completionGhost: some View {
        let typed = (goalText as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)]).width
        let rest = completion.map { String($0.dropFirst(goalText.count)) } ?? ""
        return HStack(spacing: 6) {
            Text(rest).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            Text("tab").font(.system(size: 10, weight: .medium, design: .rounded))
        }
        .foregroundStyle(.tertiary)
        .padding(.leading, 7 + typed).padding(.trailing, 7)
        .opacity(rest.isEmpty || typed > 150 ? 0 : 1)   // no room left to show it
        .animation(.easeOut(duration: 0.15), value: rest.isEmpty)
        .allowsHitTesting(false)
    }

    private func startFromField() {
        let g = goalText.trimmingCharacters(in: .whitespaces)
        guard !g.isEmpty else { return }
        if minutes < 0 {
            actions.startUntilDone(g)   // no timer: ends when you tap Done
        } else if let typed = Commands.parseLockIn("lock in on " + g), typed.end != nil {
            actions.start(typed.goal, typed.end)   // "essay for 90m" / "essay until 6pm"
        } else {
            actions.start(g, minutes > 0 ? Date().addingTimeInterval(Double(minutes) * 60) : nil)
        }
        goalText = ""
        minutes = 60   // next lock-in starts back at 60 min
    }

    private func isEarly(_ s: Session) -> Bool {
        if s.isUntilDone { return true }   // ending without tapping Done = quitting before it's finished
        if let end = s.end { return Date() < end }
        return Date().timeIntervalSince(s.start) < 25 * 60
    }

    private func sessionSection(_ s: Session) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if s.isTimeUp || ui.previewTimeUp { timeUpRow }
            if s.isUntilDone { untilDoneRows(s) }
            // the words that count as on-task are worked out from what you typed; no need to show or edit them
            HStack {
                Text("Blob stepped in \(s.stats.interventions)× · you drifted \(s.stats.drifts ?? 0)×").font(.caption).foregroundStyle(.secondary)
                    .help("Drifted = every time you switched to an off-task tab or app, even if you came back before Blob stepped in")
                Spacer()
                if ui.confirmingEnd {
                    TextField("type “\(Self.quitPhrase)”", text: $phrase)
                        .textFieldStyle(.roundedBorder).frame(width: 190)
                        .onSubmit(tryEnd)
                        .onChange(of: phrase) { phraseError = false }
                    Button("Cancel") { ui.confirmingEnd = false; phrase = "" }
                } else if s.isPaused {
                    Button("end session") {
                        if isEarly(s) { ui.confirmingEnd = true } else { actions.end() }
                    }
                    .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                    Button("Resume") { actions.resume() }
                        .buttonStyle(.borderedProminent).tint(Palette.stroke)
                        .controlSize(.small)
                } else if !s.isTimeUp {
                    Button("end session") {
                        if isEarly(s) { ui.confirmingEnd = true } else { actions.end() }
                    }
                    .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                    Button("Pause") { actions.pause() }
                        .buttonStyle(.borderedProminent).tint(Palette.stroke)
                        .controlSize(.small)
                }
            }
            if ui.confirmingEnd {
                Text(phraseError ? "Type it exactly to quit early."
                     : s.isUntilDone ? "End without finishing? Type the phrase so it's on purpose."
                     : "Ending early? Type the phrase so it's on purpose.")
                    .font(.caption).foregroundStyle(phraseError ? Color.red : Color.secondary)
            }
        }
    }

    /// Until done: what you're on, how far, and the Done button.
    @ViewBuilder private func untilDoneRows(_ s: Session) -> some View {
        if s.askedDone == true {
            HStack {
                Text("Finished \(Rules.short(s.goal))?").font(.system(size: 14, weight: .semibold, design: .rounded))
                Spacer()
                Button("Not yet") { actions.notYet() }
                Button("Done") { actions.finish() }.buttonStyle(.borderedProminent).tint(Palette.stroke)
            }
        } else {
            HStack(spacing: 6) {
                Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(Palette.stroke)
                Text(s.thingTitle.map { "on: \($0)" } ?? "open your lecture and Blobby will stick to it")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                if let p = s.progress {
                    Text("\(Int((p * 100).rounded()))% through").font(.caption.weight(.semibold)).foregroundStyle(Palette.stroke)
                }
                Spacer()
                Button("Done") { actions.finish() }
                    .buttonStyle(.borderedProminent).tint(Palette.stroke).controlSize(.small)
                    .help("Finished \(Rules.short(s.goal))")
            }
        }
    }

    private func tryEnd() {
        if phrase.lowercased().trimmingCharacters(in: .whitespaces) == Self.quitPhrase {
            ui.confirmingEnd = false; phrase = ""; actions.end()
        } else { phraseError = true }
    }

    /// Just the site's name ("LinkedIn", "YouTube"); tapping still opens the exact page.
    nonisolated static func laterTitle(_ item: LaterItem) -> String {
        // most titles end with the site's own name: "… | Site" or "… - Site"
        let t = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        for sep in [" | ", " - ", " – ", " — "] {
            if let r = t.range(of: sep, options: .backwards) {
                let tail = t[r.upperBound...].trimmingCharacters(in: .whitespaces)
                if !tail.isEmpty, tail.count <= 24 { return tail }
            }
        }
        guard let host = URL(string: item.url)?.host?.lowercased() else { return t.isEmpty ? item.url : t }
        let parts = host.split(separator: ".").filter { $0 != "www" && $0 != "m" }
        let name = String(parts.count >= 2 ? parts[parts.count - 2] : parts.first ?? Substring(host))
        let nice = ["linkedin": "LinkedIn", "youtube": "YouTube", "github": "GitHub", "tiktok": "TikTok",
                    "instagram": "Instagram", "x": "X", "reddit": "Reddit", "netflix": "Netflix"]
        return nice[name] ?? name.prefix(1).uppercased() + name.dropFirst()
    }

    private var laterLinks: AttributedString {
        var out = AttributedString()
        for (i, item) in store.recentLater.prefix(12).enumerated() {
            if i > 0 { var dot = AttributedString(" · "); dot.foregroundColor = Palette.stroke.opacity(0.6); out += dot }
            var name = AttributedString(Self.laterTitle(item))
            name.link = URL(string: item.url)
            name.foregroundColor = Palette.stroke
            out += name
        }
        return out
    }

    private var laterSection: some View {
        // in the theme color (pink or lavender), links included
        DisclosureGroup(isExpanded: $ui.showLater) {
            // one line, "LinkedIn · YouTube", each name a link to its exact page (wraps if there are lots)
            VStack(alignment: .leading, spacing: 4) {
                Text(laterLinks)
                    .font(.caption).tint(Palette.stroke)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 10) {
                    Button("reopen all") {
                        for item in store.recentLater.reversed() { if let u = URL(string: item.url) { NSWorkspace.shared.open(u) } }
                        store.state.later.removeAll()
                    }
                    Button("clear") { withAnimation(.easeInOut(duration: 0.2)) { store.state.later.removeAll() } }
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain).font(.caption).foregroundStyle(Palette.stroke)
            }
            .padding(.top, 4)
        } label: {
            Text("Closed for later (\(store.recentLater.count))").foregroundStyle(Palette.stroke)
        }
        .tint(Palette.stroke)
        .font(.caption)
    }

    // MARK: Canvas + Ed suggestions (light rows under Today)
    private func open(_ s: Suggestion) { if let u = s.url { NSWorkspace.shared.open(u) } }

    static func dueLabel(_ s: Suggestion, now: Date = Date()) -> String {
        guard let d = s.date else { return "" }
        if s.overdue || d < now { return "overdue" }
        let cal = Calendar.current
        let time = d.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(d) { return "due today \(time)" }
        if Calendar.current.isDateInTomorrow(d) { return "due tomorrow" }
        let days = cal.dateComponents([.day], from: Calendar.current.startOfDay(for: now), to: cal.startOfDay(for: d)).day ?? 0
        return days < 7 ? "due \(d.formatted(.dateTime.weekday(.abbreviated)))" : "due in \(days)d"
    }

    @ViewBuilder private var suggestionsBlock: some View {
        ForEach(Array(store.laterDue().prefix(3))) { laterGhostRow($0) }
        if ui.showConnect {
            Divider().padding(.vertical, 2)
            connectForm
        } else if !feeds.anyConnected {
            Button { ui.showConnect = true } label: {
                Text("Connect Canvas or Ed to see what's due here").font(.caption).foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
        } else {
            ForEach(Array(feeds.upNext(excluding: store.state.tasks).prefix(3))) { ghostRow($0) }
            ForEach(Array(feeds.freshNews.prefix(2))) { ghostNews($0) }
            if let p = feeds.problem {
                Text(p).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// A Later item that's planned for today or has been sitting too long, in light text.
    private func laterGhostRow(_ t: TaskItem) -> some View {
        HStack(spacing: 8) {
            Button { store.pullToToday(t.id) } label: { Image(systemName: "plus.circle").font(.system(size: 12)) }
                .buttonStyle(.plain).foregroundStyle(.tertiary).help("Add to Today")
            Text(t.text).lineLimit(1).foregroundStyle(.tertiary)
                .onTapGesture { store.pullToToday(t.id) }
            Text(t.planned != nil ? "planned" : "added \(store.daysInLater(t))d ago").font(.caption2).foregroundStyle(.tertiary)
            Spacer(minLength: 4)
            HStack(spacing: 8) {
                Menu {
                    Button("Until tomorrow") { store.snoozeLater(t.id, days: 1) }
                    Button("For 3 days") { store.snoozeLater(t.id, days: 3) }
                    Button("For a week") { store.snoozeLater(t.id, days: 7) }
                } label: { Image(systemName: "clock").font(.system(size: 10)) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .foregroundStyle(.tertiary).help("Snooze this suggestion")
                planMenu(t, hideToday: true)
            }
            .opacity(ghostHover == t.id.uuidString || ui.pickingDay == t.id ? 1 : 0)
        }
        .font(.system(size: 12))
        .contentShape(Rectangle())
        .onHover { ghostHover = $0 ? t.id.uuidString : (ghostHover == t.id.uuidString ? nil : ghostHover) }
    }

    /// 📅 menu: plan a Later item for a day (it stays in Later either way).
    /// `toLater`: for Today to-dos, the last option moves it to Later instead of "clear plan"
    /// (a to-do with no date counts as today, so clearing would drop it into Today).
    private func planMenu(_ t: TaskItem, hideToday: Bool = false, toLater: (() -> Void)? = nil, repeatDaily: (() -> Void)? = nil, set: ((Date?) -> Void)? = nil) -> some View {
        let apply: (Date?) -> Void = set ?? { store.plan(t.id, $0) }
        return planMenuBody(t, hideToday: hideToday, toLater: toLater, repeatDaily: repeatDaily, apply: apply)
    }

    private func planMenuBody(_ t: TaskItem, hideToday: Bool, toLater: (() -> Void)?, repeatDaily: (() -> Void)?, apply: @escaping (Date?) -> Void) -> some View {
        Menu {
            if let repeatDaily {
                Button(t.isDaily ? "Stop repeating" : "Repeat every day") { repeatDaily() }
                Divider()
            }
            ForEach(PlanDay.allCases.filter { !(hideToday && $0 == .today) }, id: \.self) { d in
                Button(d.title) { apply(d.date()) }
            }
            Button("Pick a day…") { ui.pickingDay = t.id }
            if let toLater {
                Divider()
                Button("Move to Later") { toLater() }
            } else if t.planned != nil {
                Divider()
                Button("Clear plan") { apply(nil) }
            }
        } label: {
            Image(systemName: "calendar").font(.system(size: 11))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .foregroundStyle(.tertiary)
        .help("Plan a day for this")
        .popover(isPresented: Binding(get: { ui.pickingDay == t.id }, set: { if !$0, ui.pickingDay == t.id { ui.pickingDay = nil } }),
                 arrowEdge: .bottom) {
            MonthPicker(selected: t.planned, marks: dayMarks(except: t.id)) { d in
                apply(d)
                ui.pickingDay = nil
            }
        }
    }

    /// What's already on each day: planned to-dos and Later items, plus Canvas/Ed due dates.
    private func dayMarks(except id: UUID) -> [Date: [String]] {
        let cal = Calendar.current
        var m: [Date: [String]] = [:]
        for t in store.state.tasks + store.backlog where t.id != id && !t.done {
            if let p = t.planned { m[cal.startOfDay(for: p), default: []].append(Rules.short(t.text)) }
        }
        for s in feeds.tasks { if let d = s.date { m[cal.startOfDay(for: d), default: []].append(s.course.isEmpty ? Rules.short(s.title) : s.course + " " + Rules.short(s.title)) } }
        return m
    }

    /// A suggested assignment, in light text. ＋ adds it, 🕒 hides it until the day before it's due.
    private func ghostRow(_ s: Suggestion) -> some View {
        HStack(spacing: 8) {
            Button { store.addTask(s.todayText, parseDate: false, area: .school) } label: { Image(systemName: "plus.circle").font(.system(size: 12)) }
                .buttonStyle(.plain).foregroundStyle(.tertiary).help("Add to Today")
            Text(s.todayText).lineLimit(1).foregroundStyle(.tertiary)
                .onTapGesture { store.addTask(s.todayText, parseDate: false, area: .school) }
            Text(Self.dueLabel(s)).font(.caption2)
                .foregroundStyle(s.overdue ? AnyShapeStyle(Color.red.opacity(0.6)) : AnyShapeStyle(.tertiary))
            Spacer(minLength: 4)
            HStack(spacing: 8) {
                Button { feeds.snooze(s) } label: { Image(systemName: "clock").font(.system(size: 10)) }
                    .buttonStyle(.plain).foregroundStyle(.tertiary).help(Feeds.snoozeHelp(s))
                Button { open(s) } label: { Image(systemName: "arrow.up.right").font(.system(size: 10)) }
                    .buttonStyle(.plain).foregroundStyle(.tertiary).help("Open in \(s.source)")
                Button { feeds.dismiss(s) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) }
                    .buttonStyle(.plain).foregroundStyle(.tertiary).help("Don't suggest this")
            }
            .opacity(ghostHover == s.id ? 1 : 0)
        }
        .font(.system(size: 12))
        .contentShape(Rectangle())
        .onHover { ghostHover = $0 ? s.id : (ghostHover == s.id ? nil : ghostHover) }
    }

    private func ghostNews(_ s: Suggestion) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "megaphone").font(.system(size: 11)).foregroundStyle(.tertiary)
            Text(s.course.isEmpty ? s.title : "\(s.course): \(s.title)").lineLimit(1).foregroundStyle(.tertiary)
                .onTapGesture { open(s) }.help("Open in \(s.source)")
            Spacer(minLength: 4)
            Button { feeds.dismiss(s) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) }
                .buttonStyle(.plain).foregroundStyle(.tertiary).help("Hide")
        }
        .font(.system(size: 12))
    }

    private var connectForm: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Get what's due from Canvas and new announcements from Ed. Tokens are saved privately on this Mac.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Canvas address, like canvas.yourschool.edu", text: $canvasURLField)
                .textFieldStyle(.roundedBorder)
            SecureField(feeds.canvasConnected ? "Canvas token saved · paste a new one to replace" : "Canvas access token", text: $canvasTokenField)
                .textFieldStyle(.roundedBorder)
            Text("Canvas → Account → Settings → + New access token").font(.caption2).foregroundStyle(.tertiary)
            SecureField(feeds.edConnected ? "Ed token saved · paste a new one to replace" : "Ed API token (optional)", text: $edTokenField)
                .textFieldStyle(.roundedBorder)
            Text("edstem.org → Settings → API tokens").font(.caption2).foregroundStyle(.tertiary)
            if let e = feeds.formError {
                Text(e).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Save") {
                    guard feeds.connect(canvasURL: canvasURLField, canvasToken: canvasTokenField, edToken: edTokenField) else { return }
                    canvasTokenField = ""; edTokenField = ""
                    if feeds.anyConnected { ui.showConnect = false }
                }
                if feeds.anyConnected {
                    Button("Done") { ui.showConnect = false; canvasTokenField = ""; edTokenField = "" }
                    Spacer()
                    Button("Disconnect") { feeds.disconnect() }.foregroundStyle(.red)
                }
            }
        }
        .onAppear { if canvasURLField.isEmpty { canvasURLField = feeds.canvasBase } }
    }

    // MARK: Later: someday stuff + notes
    private var backlogSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                if store.backlog.isEmpty {
                    Text("Stuff you'll get to, just not today.").font(.caption).foregroundStyle(.tertiary)
                }
                VStack(alignment: .leading, spacing: 5) {
                ForEach(store.backlog) { t in
                    HStack(alignment: .top, spacing: 8) {
                        Circle().fill(Palette.stroke.opacity(0.6)).frame(width: 5, height: 5).padding(.top, 7)
                        if ui.editingTask == t.id {
                            TextField("", text: Binding(get: { t.text }, set: { store.renameLater(t.id, $0) }), axis: .vertical)
                                .textFieldStyle(.plain)
                                .focused($editFocused)
                                .onAppear { editFocused = true }
                                .onSubmit { finishLater(t) }
                                .onChange(of: editFocused) { if !editFocused { finishLater(t) } }
                        } else {
                            Text(t.text)
                                .fixedSize(horizontal: false, vertical: true)
                                .contentShape(Rectangle())
                                .onTapGesture { ui.editingTask = t.id }
                        }
                        Spacer(minLength: 4)
                        if store.isInToday(t.id) {
                            Text("in Today").font(.caption2).foregroundStyle(Palette.stroke)
                        } else if let p = t.planned {
                            Text(PlanDay.label(p)).font(.caption2).foregroundStyle(.secondary)
                        }
                        planMenu(t)
                            .opacity(hovered == t.id ? 1 : 0).allowsHitTesting(hovered == t.id)
                        if !store.isInToday(t.id) {
                            Button { withAnimation(.easeInOut(duration: 0.2)) { store.pullToToday(t.id) } } label: {
                                Image(systemName: "arrow.right.circle").font(.system(size: 12))
                            }
                            .buttonStyle(.plain).foregroundStyle(.secondary).help("Add to Today (stays here until you check it off)")
                            .opacity(hovered == t.id ? 1 : 0).allowsHitTesting(hovered == t.id)
                        }
                        Button { store.removeLater(t.id) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) }
                            .buttonStyle(.plain).foregroundStyle(.tertiary)
                            .opacity(hovered == t.id ? 1 : 0).allowsHitTesting(hovered == t.id)
                    }
                    .onHover { over in hover(t.id, over) }
                    .font(.system(size: 13))
                    .modifier(TracksEditFrame(ui: ui, active: ui.editingTask == t.id))
                    .contentShape(Rectangle())
                    .modifier(DragRow(drag: laterDrag, key: .row(t.id), space: "later"))
                    .simultaneousGesture(rowDrag(laterDrag, .row(t.id), order: { store.backlog.map { .row($0.id) } }) { order, _, _ in
                        store.reorderLater(order.compactMap(\.rowID))
                    }, including: ui.editingTask == t.id ? .subviews : .all)
                }
                }
                .modifier(DragList(drag: laterDrag, space: "later"))
                HStack(spacing: 8) {
                    Image(systemName: "plus").font(.system(size: 11)).foregroundStyle(.tertiary)
                    TextField("Add something for later", text: $newLater)
                        .textFieldStyle(.plain).font(.system(size: 12))
                        .onSubmit {
                            let t = newLater.trimmingCharacters(in: .whitespaces)
                            if !t.isEmpty { store.addLater(t) }
                            newLater = ""
                        }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Palette.fill.opacity(0.18)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.1), lineWidth: 0.5))

            notesPad
        }
    }

    // MARK: Notes: a few pages, dots on the right of the title flip between them
    private var notesPad: some View {
        let pages = store.notePages
        let i = min(ui.notePage, pages.count - 1)
        let page = pages[i]
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Notes").font(.system(size: 14, weight: .semibold, design: .rounded))
                Spacer()
                HStack(spacing: 5) {
                    ForEach(Array(pages.enumerated()), id: \.element.id) { k, p in
                        Circle()
                            .fill(k == i ? Palette.stroke : Color.clear)
                            .overlay(Circle().stroke(Palette.stroke, lineWidth: 0.9))
                            .frame(width: 4, height: 4)
                            .scaleEffect(draggingPage?.id == p.id ? 1.6 : 1)
                            .contentShape(Circle().inset(by: -5))
                            .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { ui.notePage = k; showDeleted = false }; renamingPage = nil; confirmClearDeleted = false }
                            .gesture(DragGesture(minimumDistance: 3)
                                .onChanged { v in
                                    if draggingPage == nil { draggingPage = (p.id, k) }
                                    guard let d = draggingPage else { return }
                                    let all = store.notePages
                                    let target = max(0, min(all.count - 1, d.from + Int((v.translation.width / 9).rounded())))
                                    guard let cur = all.firstIndex(where: { $0.id == d.id }), cur != target else { return }
                                    let selected = all.indices.contains(ui.notePage) ? all[ui.notePage].id : nil
                                    withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                                        store.moveNotePage(from: cur, to: target)
                                        if let sid = selected, let n = store.notePages.firstIndex(where: { $0.id == sid }) { ui.notePage = n }
                                    }
                                }
                                .onEnded { _ in withAnimation(.easeOut(duration: 0.15)) { draggingPage = nil } })
                            .help("page \(k + 1) · drag to reorder")
                            .contextMenu {
                                if pages.count > 1 {
                                    Button("Delete page") {   // no "are you sure": it can come back from Recently Deleted
                                        let cur = ui.notePage
                                        store.deleteNotePage(k)
                                        ui.notePage = max(0, min(k < cur ? cur - 1 : cur, store.notePages.count - 1))
                                    }
                                }
                            }
                    }
                    if pages.count < Store.maxNotePages {
                        Button {
                            if let k = store.addNotePage() {
                                withAnimation(.easeInOut(duration: 0.2)) { ui.notePage = k; showDeleted = false }
                            }
                        } label: { Image(systemName: "plus").font(.system(size: 6, weight: .bold)) }
                            .buttonStyle(.plain).foregroundStyle(Palette.stroke).help("New page")
                    }
                    if !store.recentlyDeleted.isEmpty || showDeleted {
                        Button { withAnimation(.easeInOut(duration: 0.15)) { showDeleted.toggle() } } label: {
                            Image(systemName: showDeleted ? "xmark" : "trash")
                                .font(.system(size: 7, weight: .semibold))
                                .frame(width: 10, height: 12).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Palette.stroke)
                        .help(showDeleted ? "Back to your notes" : "Recently Deleted pages")
                    }
                }
                .padding(.trailing, 2)
            }
            if showDeleted {
                deletedList
            } else {
            ZStack(alignment: .topLeading) {
                LinkTextView(text: Binding(get: { store.notePages.indices.contains(i) ? store.notePages[i].text : "" }, set: { store.setNoteText(i, $0) }),
                             styles: Binding(get: { store.notePages.indices.contains(i) ? (store.notePages[i].styles ?? []) : [] }, set: { store.setNoteStyles(i, $0) }),
                             linkColor: NSColor(Palette.stroke))
                    .padding(6)
                if page.text.isEmpty {
                    Text("Anything to remember…").font(.system(size: 13)).foregroundStyle(.tertiary)
                        .padding(.horizontal, 11).padding(.vertical, 6)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topLeading) {
                // formatting only shows up while you have text selected, just above it
                if let r = fmt.selRect {
                    GeometryReader { g in
                        let w: CGFloat = fmt.pick == "color" ? 136 : fmt.pick == "font" ? 122 : 124, h: CGFloat = 22
                        let x = min(max(0, r.minX + 6), max(0, g.size.width - w))
                        let above = r.minY + 6 - h - 3
                        let y = above >= -h / 2 ? above : r.maxY + 6 + 3
                        formatBar
                            .frame(width: w, height: h)
                            .background(GeometryReader { b in
                                Color.clear
                                    .onAppear { fmt.barFrame = b.frame(in: .global) }
                                    .onChange(of: b.frame(in: .global)) { _, f in fmt.barFrame = f }
                            })
                            .offset(x: x, y: y)
                    }
                    .transition(.opacity)
                }
            }
            .id(page.id)
            .transition(.opacity)   // same crossfade as switching Today / Later / Goals
            .frame(height: ui.laterNotesHeight)
            .overlay(alignment: .bottom) { NotesResizeEdge(ui: ui) }
            .background(sheet(0.18))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Palette.stroke.opacity(0.25), lineWidth: 0.5))
            }
        }
    }

    // MARK: Notes formatting: B I U S, color, font (also Cmd+B / Cmd+I / Cmd+U / Cmd+Shift+X)
    private var formatBar: some View {
        HStack(spacing: 2) {
            if fmt.pick != nil {
                Button { fmt.pick = nil } label: {
                    Image(systemName: "chevron.left").font(.system(size: 8, weight: .semibold))
                        .frame(width: 12, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Back")
            }
            if fmt.pick == "color" {
                // tap a dot to color the selected text; the first one goes back to normal
                ForEach([nil] + NoteFormat.colors.map { Optional($0) }, id: \.self) { name in
                    Button { fmt.setColor(name) } label: {
                        Circle().fill(Color(nsColor: NoteFormat.nsColor(name)))
                            .overlay(Circle().stroke(fmt.color == name ? Palette.stroke : Color.primary.opacity(0.15), lineWidth: fmt.color == name ? 1.5 : 0.5))
                            .frame(width: 10, height: 10)
                            .frame(width: 15, height: 18).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(NoteFormat.label(name))
                }
            } else if fmt.pick == "font" {
                ForEach([nil] + NoteFormat.fonts.map { Optional($0.name) }, id: \.self) { name in
                    Button { fmt.setFont(name) } label: {
                        Text("Aa").font(Font(NoteFormat.nsFont(name, bold: false, italic: false).withSize(11)))
                            .foregroundStyle(fmt.font == name ? Palette.stroke : Color.secondary)
                            .frame(width: 24, height: 18).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(name.flatMap { n in NoteFormat.fonts.first { $0.name == n }?.label } ?? "Normal")
                }
            } else {
                ForEach(NoteFormat.Flag.allCases, id: \.self) { f in
                    Button { fmt.toggle(f) } label: { formatLabel(f) }
                        .buttonStyle(.plain)
                        .foregroundStyle(fmt.on.contains(f) ? Palette.stroke : Color.secondary)
                        .background(RoundedRectangle(cornerRadius: 3).fill(fmt.on.contains(f) ? Palette.fill.opacity(0.5) : .clear))
                        .help(["b": "Bold (⌘B)", "i": "Italic (⌘I)", "u": "Underline (⌘U)", "s": "Strikethrough (⇧⌘X)"][f.rawValue] ?? "")
                }
                Button { fmt.pick = "color" } label: {
                    Circle().fill(AngularGradient(colors: ["accent", "soft", "mauve", "plum", "deep", "accent"].map { Color(nsColor: NoteFormat.nsColor($0)) }, center: .center))
                        .overlay(Circle().fill(Color(nsColor: NoteFormat.nsColor(fmt.color))).padding(2.5).opacity(fmt.color == nil ? 0 : 1))
                        .frame(width: 10, height: 10)
                        .frame(width: 16, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Text color")
                Button { fmt.pick = "font" } label: {
                    Text("Aa").font(Font(NoteFormat.nsFont(fmt.font, bold: false, italic: false).withSize(10)))
                        .foregroundStyle(fmt.font == nil ? Color.secondary : Palette.stroke)
                        .frame(width: 18, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Font")
            }
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.stroke.opacity(0.3), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
    }
    private func formatLabel(_ f: NoteFormat.Flag) -> some View {
        let t: Text
        switch f {
        case .b: t = Text("B").bold()
        case .i: t = Text("I").italic()
        case .u: t = Text("U").underline()
        case .s: t = Text("S").strikethrough()
        }
        return t.font(.system(size: 11, weight: f == .b ? .bold : .medium))
            .frame(width: 15, height: 16).contentShape(Rectangle())
    }

    // MARK: Notes: Recently deleted (30 days)
    private var deletedList: some View {
        let gone = Array(store.recentlyDeleted.reversed())
        let full = store.notePages.count >= Store.maxNotePages
        return ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Recently Deleted").font(.system(size: 12, weight: .semibold))
                    Spacer()
                    if confirmClearDeleted {
                        Text("delete these for good?").font(.system(size: 10)).foregroundStyle(.secondary)
                        Button("yes") {
                            store.clearDeletedNotes(); confirmClearDeleted = false
                            withAnimation(.easeInOut(duration: 0.15)) { showDeleted = false }
                        }
                        .buttonStyle(.plain).font(.system(size: 10, weight: .medium)).foregroundStyle(Palette.stroke)
                        Button("no") { confirmClearDeleted = false }
                            .buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(.secondary)
                    } else {
                        Text(full ? "at the page limit, delete one to restore" : "kept for 30 days").font(.system(size: 10)).foregroundStyle(.tertiary)
                        if !gone.isEmpty {
                            Button("clear all") { confirmForget = nil; confirmClearDeleted = true }
                                .buttonStyle(.plain).font(.system(size: 10, weight: .medium)).foregroundStyle(Palette.stroke)
                        }
                    }
                }
                if gone.isEmpty {
                    Text("nothing here").font(.system(size: 12)).foregroundStyle(.tertiary)
                }
                ForEach(gone) { p in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(p.name).font(.system(size: 11, weight: .medium)).lineLimit(1)
                            Text(p.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? "")
                                .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        if confirmForget == p.id {
                            Text("for good?").font(.system(size: 10)).foregroundStyle(.secondary)
                            Button("yes") { store.forgetDeletedPage(p.id); confirmForget = nil
                                if store.recentlyDeleted.isEmpty { withAnimation(.easeInOut(duration: 0.15)) { showDeleted = false } } }
                                .buttonStyle(.plain).font(.system(size: 10, weight: .medium)).foregroundStyle(Palette.stroke)
                            Button("no") { confirmForget = nil }
                                .buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(.secondary)
                        } else {
                        Text(Self.ago(p.deletedAt)).font(.system(size: 10)).foregroundStyle(.tertiary)
                        Button("restore") {
                            if let k = store.restoreNotePage(p.id) {
                                withAnimation(.easeInOut(duration: 0.2)) { ui.notePage = k; showDeleted = false }
                            }
                        }
                        .buttonStyle(.plain).font(.system(size: 10, weight: .medium))
                        .foregroundStyle(full ? Color.secondary : Palette.stroke).disabled(full)
                        Button { confirmClearDeleted = false; confirmForget = p.id } label: {
                            Image(systemName: "xmark").font(.system(size: 8, weight: .semibold))
                                .frame(width: 12, height: 12).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Delete for good")
                        }
                    }
                }
            }
            .padding(8)
        }
        .frame(height: max(ui.laterNotesHeight, 90))
        .onChange(of: confirmClearDeleted || confirmForget != nil) { _, asking in
            clearAskWatch.forEach { NSEvent.removeMonitor($0) }
            clearAskWatch = []
            guard asking else { return }
            // after the click lands (so "yes" still works), anything that wasn't yes counts as no
            let no = { DispatchQueue.main.async { confirmClearDeleted = false; confirmForget = nil } }
            if let m = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .rightMouseDown], handler: { e in no(); return e }) {
                clearAskWatch.append(m)
            }
            if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { _ in no() }) {
                clearAskWatch.append(m)
            }
        }
        .onDisappear { confirmClearDeleted = false; confirmForget = nil }
        .background(sheet(0.18))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Palette.stroke.opacity(0.25), lineWidth: 0.5))
    }
    private static func ago(_ d: Date?) -> String {
        guard let d else { return "" }
        let s = Date().timeIntervalSince(d)
        if s < 3600 { return "\(max(1, Int(s / 60)))m ago" }
        if s < 86400 { return "\(Int(s / 3600))h ago" }
        return "\(Int(s / 86400))d ago"
    }

    /// One sticky page: solid underneath so the pages behind don't show through, tinted with the theme.
    private func sheet(_ tint: Double) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .windowBackgroundColor))
            RoundedRectangle(cornerRadius: 8).fill(Palette.fill.opacity(tint))
            RoundedRectangle(cornerRadius: 8).stroke(Palette.stroke.opacity(0.2), lineWidth: 0.5)
        }
    }

    private func finishLater(_ t: TaskItem) {
        guard ui.editingTask == t.id else { return }
        ui.editingTask = nil
        if let cur = store.backlog.first(where: { $0.id == t.id }),
           cur.text.trimmingCharacters(in: .whitespaces).isEmpty { store.removeLater(t.id) }
    }

    private func hover(_ id: UUID, _ over: Bool) {
        if over { hovered = id } else if hovered == id { hovered = nil }
    }

    /// Dated to-dos waiting for their day ("ask prof abt extra credit · Mon").
    private var upcomingSection: some View {
        let entries = store.upcoming
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text("upcoming (\(entries.count))").font(.caption).foregroundStyle(.secondary)
                Image(systemName: ui.showUpcoming ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .padding(.top, 2)
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { ui.showUpcoming.toggle() } }
            if ui.showUpcoming {
                ForEach(entries, id: \.item.id) { e in upcomingRow(e.item, fromLater: e.fromLater) }
            }
        }
    }

    /// A dated item: a Today to-do waiting for its day, or a Later item you planned.
    private func upcomingRow(_ t: TaskItem, fromLater: Bool) -> some View {
        HStack(spacing: 8) {
            Circle().fill(t.kind.color).frame(width: 5, height: 5).help(t.kind.title)
            if ui.editingTask == t.id {
                TextField("", text: Binding(get: { t.text }, set: { fromLater ? store.renameLater(t.id, $0) : store.renameTask(t.id, $0) }))
                    .textFieldStyle(.plain).font(.system(size: 12))
                    .focused($editFocused)
                    .onAppear { editFocused = true }
                    .onSubmit { fromLater ? finishLater(t) : finishEditing(t) }
                    .onChange(of: editFocused) { if !editFocused { fromLater ? finishLater(t) : finishEditing(t) } }
            } else {
                Text(t.text).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    .contentShape(Rectangle())
                    .onTapGesture { ui.editingTask = t.id }
            }
            if let d = t.planned {
                Text(PlanDay.label(d)).font(.caption2).foregroundStyle(Palette.stroke)
            }
            if fromLater {
                Text("later").font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 4)
            planMenu(t, toLater: fromLater ? nil : { store.moveTaskToLater(t.id) }) { fromLater ? store.plan(t.id, $0) : store.planTask(t.id, $0) }
                .opacity(hovered == t.id ? 1 : 0).allowsHitTesting(hovered == t.id)
            // ✕ on a Later item just un-schedules it (it stays in Later)
            Button { fromLater ? store.plan(t.id, nil) : store.removeTask(t.id) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
            }
            .buttonStyle(.plain).foregroundStyle(.tertiary)
            .help(fromLater ? "Unschedule (keeps it in Later)" : "Delete")
            .opacity(hovered == t.id ? 1 : 0).allowsHitTesting(hovered == t.id)
        }
        .padding(.horizontal, 10)
        .modifier(TracksEditFrame(ui: ui, active: ui.editingTask == t.id))
        .onHover { over in hover(t.id, over) }
    }

    /// Return while editing: close this one, then open a new item right below it (once the old box has let go of focus,
    /// so its "lost focus" doesn't close the new one too). Return on an empty item just closes it.
    private func returnInRow(_ t: TaskItem) {
        guard ui.editingTask == t.id else { return }
        let empty = (store.state.tasks.first { $0.id == t.id }?.text ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        finishEditing(t)
        guard !empty, let new = store.insertBlank(after: t.id) else { return }
        ui.pendingBlank = new
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            ui.editingTask = new
            ui.pendingBlank = nil
            ui.blankOpenedAt = Date()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { editFocused = true }
        }
    }

    private func finishEditing(_ t: TaskItem) {
        guard ui.editingTask == t.id else { return }
        ui.editingTask = nil
        if let cur = store.state.tasks.first(where: { $0.id == t.id }),
           cur.text.trimmingCharacters(in: .whitespaces).isEmpty { store.removeTask(t.id) }
    }

    private func todayRow(_ t: TaskItem, indented: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 8) {
            // plain tap target (not a Button) so a drag can start here too
            PinkRing(done: t.done, small: indented)
                .padding(.top, 1)
                .contentShape(Rectangle())
                .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { store.toggle(t.id) } }
            if ui.editingTask == t.id {
                // only an edit box while editing; clearing the text removes the item
                TextField("", text: Binding(get: { t.text }, set: { store.renameTask(t.id, $0) }), axis: .vertical)
                    .textFieldStyle(.plain)
                    .fixedSize(horizontal: false, vertical: true)   // full height, so the list can't squash it
                    .focused($editFocused)
                    .onAppear { editFocused = true }
                    // Return = done with this one and start a new item right below it (Return on an empty one just stops)
                    .onKeyPress(.return) { returnInRow(t); return .handled }
                    // Tab = tuck under the item above, Shift+Tab = back out (like Notes / Docs)
                    .onKeyPress(keys: [.tab, KeyEquivalent("\u{19}")]) { press in
                        let out = press.modifiers.contains(.shift) || press.key == KeyEquivalent("\u{19}")
                        withAnimation(.easeOut(duration: 0.12)) { store.setIndent(t.id, !out) }
                        return .handled
                    }
                    .onSubmit { returnInRow(t) }
                    .onChange(of: editFocused) {
                        guard !editFocused else { return }
                        // a just-opened line can lose focus for a beat while the old box goes away: take it back
                        if Date().timeIntervalSince(ui.blankOpenedAt) < 0.4 { editFocused = true } else { finishEditing(t) }
                    }
            } else {
                // plain text: drag it to reorder, click it to edit
                Text(t.text)
                    .strikethrough(t.done)
                    .foregroundStyle(t.done ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentShape(Rectangle())
                    .onTapGesture { ui.editingTask = t.id }
            }
            Spacer(minLength: 4)
            if t.isDaily {
                // only shows on hover, next to the calendar
                Image(systemName: "arrow.clockwise").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary).help("Repeats every day")
                    .opacity(hovered == t.id ? 1 : 0)
            }
            areaMenu(t)
                .opacity(hovered == t.id ? 1 : 0).allowsHitTesting(hovered == t.id)
            if !t.done {
                planMenu(t, hideToday: true, toLater: { store.moveTaskToLater(t.id) }, repeatDaily: { store.toggleDaily(t.id) }) { store.planTask(t.id, $0) }
                    .opacity(hovered == t.id ? 1 : 0).allowsHitTesting(hovered == t.id)
            }
            Button { store.removeTask(t.id) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
            }
            .buttonStyle(.plain).foregroundStyle(.tertiary)
            .opacity(hovered == t.id ? 1 : 0).allowsHitTesting(hovered == t.id)
        }
        .padding(.leading, indented ? 24 : 0)   // inside the drag/drop area, so indenting doesn't shift where the pointer is
        .onHover { over in hover(t.id, over) }
        .font(.system(size: 13))
        .modifier(TracksEditFrame(ui: ui, active: ui.editingTask == t.id))
        .contentShape(Rectangle())
        .modifier(DragRow(drag: todayDrag, key: .row(t.id), space: "today"))
        .simultaneousGesture(rowDrag(todayDrag, .row(t.id), order: { todayLines.map(\.id) }, carry: {
            // a main item brings its sub-items along
            let lines = todayLines
            guard !indented, let i = lines.firstIndex(where: { $0.id == .row(t.id) }) else { return 1 }
            return 1 + lines[(i + 1)...].prefix { $0.indented }.count
        }, floor: 1, indented: indented) { order, carried, indent in
            store.reorderToday(order, carried: carried)
            if let indent { store.setIndent(t.id, indent) }
        }, including: ui.editingTask == t.id ? .subviews : .all)
    }

    /// Drag a row: it follows the mouse, the others slide out of the way, and the list itself only changes when you let go.
    /// `carry` = how many rows move together, `floor` = first spot a row can land in, `indented` = sideways tucks it in or out.
    private func rowDrag(_ drag: ListDrag, _ key: DragKey, order: @escaping () -> [DragKey], carry: @escaping () -> Int = { 1 },
                         floor: Int = 0, indented: Bool? = nil,
                         drop: @escaping (_ order: [DragKey], _ carried: [DragKey], _ indent: Bool?) -> Void) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { v in
                if drag.lead != key { drag.begin(key, order: order(), carry: carry(), floor: floor, indented: indented) }
                drag.move(v.translation)
            }
            .onEnded { _ in
                guard drag.lead == key else { return }
                withAnimation(ListDrag.settle) {
                    let r = drag.finish()
                    drop(r.order, r.carried, r.indent)
                }
            }
    }

    /// Small label on hover: click to move the item to School, Growth or Life.
    private func areaMenu(_ t: TaskItem) -> some View {
        Menu {
            ForEach(Area.allCases, id: \.self) { a in
                Button(a.title) { withAnimation(.easeInOut(duration: 0.2)) { store.setArea(t.id, a) } }
            }
        } label: {
            Text(t.kind.rawValue).font(.system(size: 10))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .foregroundStyle(.tertiary)
        .help("School, Growth or Life")
    }

    static func activeTextView() -> NSTextView? {
        let windows = NSApp.windows.filter(\.isKeyWindow) + NSApp.windows
        return windows.lazy.compactMap { $0.firstResponder as? NSTextView }.first
    }

    /// Puts a line break where the cursor is in the text box you're typing in.
    @discardableResult
    static func breakLineAtCursor() -> Bool {
        // Blobby's bar is a panel that can be typed in without Blobby being the active app, so NSApp.keyWindow
        // is often nil here: look for the text box in whichever window is taking keys.
        guard let tv = Self.activeTextView() else { return false }
        tv.insertNewlineIgnoringFieldEditor(nil)
        return true
    }

    /// Today as one list, top to bottom: each section's heading, then its items.
    /// Finished main items sink to the bottom with their sub-items; a finished sub-item stays under its main item.
    private var todayLines: [TodayLine] {
        let shown = Store.doneLast(store.todayTasks)
        return Area.allCases.flatMap { area -> [TodayLine] in
            let items = shown.filter { $0.kind == area }
            guard !items.isEmpty else { return [] }
            // an indented item only shows indented when there's something above it in its section
            return [.head(area, done: items.filter(\.done).count, total: items.count, first: area == shown.first?.kind)]
                + items.enumerated().map { k, t in .task(t, indented: k > 0 && t.indent == true) }
        }
    }

    private var todaySection: some View {
        let open = store.todayTasks.filter { !$0.done }
        let done = store.todayTasks.filter { $0.done }
        let ordered = open + done
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Get Done Today").font(.system(size: 14, weight: .semibold, design: .rounded))
                if !ordered.isEmpty {
                    Text("\(done.count)/\(ordered.count) done").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if feeds.anyConnected {
                    Button { ui.showConnect.toggle() } label: { Image(systemName: "gearshape").font(.system(size: 11)) }
                        .buttonStyle(.plain).foregroundStyle(.tertiary).help("Canvas and Ed settings")
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                // School / Growth / Life, each only when it has something in it
                // (one flat list, so an item can glide from one section to another)
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(todayLines) { line in
                        switch line {
                        case .head(let area, let done, let total, let first):
                            HStack(spacing: 5) {
                                Circle().fill(area.color).frame(width: 6, height: 6)
                                Text(area.title).font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(.secondary)
                                Text("\(done)/\(total)").font(.system(size: 10)).foregroundStyle(.tertiary)
                            }
                            .padding(.top, first ? 0 : 4)
                            .modifier(DragRow(drag: todayDrag, key: line.id, space: "today"))
                        case .task(let t, let indented):
                            todayRow(t, indented: indented)
                        }
                    }
                }
                .modifier(DragList(drag: todayDrag, space: "today"))
                // stopped typing in an item however it happened (Return, clicking away, the bar folding up): empty ones go
                .onChange(of: ui.editingTask) { old, new in if old != nil { store.removeEmptyTasks(except: new ?? ui.pendingBlank) } }
                .onAppear { store.removeEmptyTasks(except: ui.editingTask) }
                HStack(spacing: 8) {
                    Image(systemName: "plus").font(.system(size: 11)).foregroundStyle(.tertiary)
                    TextField("Add something for today", text: $newTask)
                        .focused($mainField, equals: .addToday)
                        .textFieldStyle(.plain).font(.system(size: 12))
                        .onSubmit {
                            let t = newTask.trimmingCharacters(in: .whitespaces)
                            if !t.isEmpty { store.addTask(t) }
                            newTask = ""
                        }
                }
                suggestionsBlock
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Palette.fill.opacity(0.18)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.1), lineWidth: 0.5))
            if !store.upcoming.isEmpty { upcomingSection }
            VStack(alignment: .leading, spacing: 8) {
                progressFooter
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { ui.showStats.toggle() } }
                    .help("Tap for this week's stats")
                if ui.showStats { StatsCard(store: store).transition(.opacity) }
            }
            .background(GeometryReader { geo in
                Color.clear
                    .onAppear { ui.statsFrame = geo.frame(in: .global) }
                    .onChange(of: geo.frame(in: .global)) { ui.statsFrame = geo.frame(in: .global) }
            })
        }
    }
}

/// Drag this view to move the bar around (the rest of the bar stays free for row dragging).
/// A click toggles (`onTap`); a drag moves the bar. One gesture so they never fight.
/// Reports this view's frame to BarUI while it's the item being edited.
struct TracksEditFrame: ViewModifier {
    let ui: BarUI
    let active: Bool
    func body(content: Content) -> some View {
        content.background(GeometryReader { geo in
            Color.clear
                .onAppear { if active { ui.editingFrame = geo.frame(in: .global) } }
                .onChange(of: geo.frame(in: .global)) { if active { ui.editingFrame = geo.frame(in: .global) } }
                .onChange(of: active) { if active { ui.editingFrame = geo.frame(in: .global) } }
        })
    }
}

/// Invisible strip on the bottom edge of Notes: drag it down for more room, up for less.
struct NotesResizeEdge: View {
    @ObservedObject var ui: BarUI
    @State private var startHeight: CGFloat?
    var body: some View {
        Color.clear
            .frame(height: 8)
            .contentShape(Rectangle())
            .onHover { over in if over { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { v in
                        if startHeight == nil { startHeight = ui.laterNotesHeight }
                        ui.laterNotesHeight = min(400, max(52, (startHeight ?? 52) + v.translation.height))
                    }
                    .onEnded { _ in startHeight = nil }
            )
    }
}

/// Today checkbox: pink ring that fills pink with a white check, with a little pop.
struct PinkRing: View {
    @ObservedObject private var themeStore = ThemeStore.shared   // redraw when the theme flips
    var done: Bool
    var small = false   // indented sub-items get a smaller ring
    var body: some View {
        ZStack {
            Circle().fill(done ? Palette.stroke : Color.clear)
            Circle().stroke(Palette.stroke, lineWidth: small ? 1.3 : 1.6)
            if done {
                Image(systemName: "checkmark")
                    .font(.system(size: small ? 6 : 8, weight: .heavy))
                    .foregroundStyle(.white)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .frame(width: small ? 11 : 15, height: small ? 11 : 15)
        .frame(width: 15, height: 15)   // same column width, so the text lines up
        .scaleEffect(done ? 1.0 : 0.95)
        .animation(.spring(response: 0.25, dampingFraction: 0.5), value: done)
    }
}

/// The theme switch: a tiny blob in the current theme color. Tap it to switch pink ↔ lavender.
struct ThemeBuddy: View {
    var theme: Theme
    private var fill: Color { Color(hex: theme == .lavender ? 0xD9D2F7 : 0xF4C0D1) }
    private var stroke: Color { Color(hex: theme == .lavender ? 0xA99BE6 : 0xED93B1) }
    private var ink: Color { Color(hex: theme == .lavender ? 0x2E2560 : 0x4B1528) }
    var body: some View {
        ZStack {
            JellyShape().fill(fill)
            JellyShape().stroke(stroke, lineWidth: 1)
            HStack(spacing: 3) {
                Circle().fill(ink).frame(width: 2, height: 2)
                Circle().fill(ink).frame(width: 2, height: 2)
            }
            .offset(y: 1)
        }
        .frame(width: 14.2, height: 12.3)
    }
}

struct MovesWindow: ViewModifier {
    let ui: BarUI
    let onTap: () -> Void
    @State private var start: NSPoint?
    @State private var origin: NSPoint?
    @State private var moved = false
    func body(content: Content) -> some View {
        content.gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard let w = ui.window else { return }
                    let m = NSEvent.mouseLocation
                    if start == nil { start = m; origin = w.frame.origin; moved = false }
                    guard let start, let origin else { return }
                    if hypot(m.x - start.x, m.y - start.y) > 3 { moved = true }
                    if moved {
                        let r = NSRect(origin: NSPoint(x: origin.x + m.x - start.x, y: origin.y + m.y - start.y), size: w.frame.size)
                        w.setFrameOrigin(ScreenClamp.clamp(r).origin)
                    }
                }
                .onEnded { _ in
                    if !moved { onTap() }
                    start = nil; origin = nil; moved = false
                }
        )
    }
}

/// A line in Today: a section heading or an item.
enum TodayLine: Identifiable {
    case head(Area, done: Int, total: Int, first: Bool)
    case task(TaskItem, indented: Bool)
    var id: DragKey {
        switch self { case .head(let a, _, _, _): return .head(a); case .task(let t, _): return .row(t.id) }
    }
    var indented: Bool { if case .task(_, let i) = self { return i }; return false }
}

/// Finishing what you type from a list of to-dos.
enum Completion {
    /// The first one that starts with what's typed (any case) and has more to add.
    static func match(_ typed: String, in options: [String]) -> String? {
        guard !typed.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return options.lazy.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { $0.count > typed.count && $0.prefix(typed.count).lowercased() == typed.lowercased() }
    }
}

/// Holds one list's drag. Positions are measured once, when the drag starts, and nothing is reordered until it ends.
@MainActor
final class ListDrag: ObservableObject {
    static let settle = Animation.spring(response: 0.26, dampingFraction: 0.86)
    @Published private(set) var lead: DragKey?               // the row under the mouse
    @Published private(set) var carried: Set<DragKey> = []   // it, plus any sub-items coming along
    @Published private(set) var lift: CGFloat = 0            // how far they've moved with the mouse
    @Published private(set) var side: CGFloat = 0            // tucked in / out preview
    @Published private(set) var shifts: [DragKey: CGFloat] = [:]   // the other rows making room
    private(set) var height: CGFloat = 0                     // of everything carried
    var spots: [DragKey: CGRect] = [:]                       // where every row sits when nothing is dragged
    private var order: [DragKey] = [], block = 0..<0, frames: [CGRect] = [], floor = 0, steps = 0
    private var indented: Bool?, indent: Bool?

    func begin(_ key: DragKey, order all: [DragKey], carry: Int, floor: Int, indented: Bool?) {
        cancel()
        order = all.filter { spots[$0] != nil }
        guard let i = order.firstIndex(of: key) else { return }
        frames = order.map { spots[$0]! }
        block = i..<min(order.count, i + max(1, carry))
        self.floor = floor; self.indented = indented; indent = indented
        height = frames[block.upperBound - 1].maxY - frames[i].minY
        lead = key; carried = Set(order[block])
    }
    func move(_ by: CGSize) {
        guard lead != nil else { return }
        lift = by.height
        let now = DragMath.steps(frames, block: block, dy: by.height, floor: floor)
        if now != steps {
            steps = now
            let s = DragMath.shifts(frames, block: block, steps: now)
            withAnimation(Self.settle) { shifts = Dictionary(uniqueKeysWithValues: s.map { (order[$0.key], $0.value) }) }
        }
        if let was = indented {
            let want = by.width > 16 ? true : by.width < -16 ? false : was
            if want != indent {
                indent = want
                withAnimation(Self.settle) { side = want == was ? 0 : want ? 24 : -24 }
            }
        }
    }
    /// The new order (headings included), what was carried, and whether to tuck it in or out. Clears the drag.
    func finish() -> (order: [DragKey], carried: [DragKey], indent: Bool?) {
        let r = (DragMath.moved(order, block: block, steps: steps), Array(order[block]), indent == indented ? nil : indent)
        cancel()
        return r
    }
    func cancel() {
        guard lead != nil else { return }
        lead = nil; carried = []; lift = 0; side = 0; shifts = [:]; steps = 0; indent = nil
    }
}

/// Goes on the stack around draggable rows: gives them a shared ruler and collects where they sit.
struct DragList: ViewModifier {
    let drag: ListDrag
    let space: String
    func body(content: Content) -> some View {
        content
            .coordinateSpace(name: space)
            .onPreferenceChange(DragSpotsKey.self) { spots in MainActor.assumeIsolated { drag.spots = spots } }
            .onAppear { drag.cancel() }   // the bar folded up mid-drag
    }
}

/// Goes on each row: moves it with the mouse, or out of the way.
struct DragRow: ViewModifier {
    @ObservedObject var drag: ListDrag
    let key: DragKey
    let space: String
    func body(content: Content) -> some View {
        let up = drag.carried.contains(key), leads = drag.lead == key
        content
            .background(alignment: .top) {
                // same color as the list, so there's no visible card; it only hides the row being passed underneath
                Rectangle().fill(Color(nsColor: .windowBackgroundColor))
                    .overlay(Palette.fill.opacity(space == "goals" ? 0 : 0.18))   // goals sit straight on the window
                    .frame(height: leads ? drag.height : nil)
                    .opacity(leads ? 1 : 0)
            }
            .offset(x: up ? drag.side : 0, y: up ? drag.lift : drag.shifts[key] ?? 0)
            // measured outside the offset, so moving a row never changes where it's counted as sitting
            .background(GeometryReader { g in Color.clear.preference(key: DragSpotsKey.self, value: [key: g.frame(in: .named(space))]) })
            .zIndex(leads ? 1 : up ? 2 : 0)   // sub-items sit on top of the card
    }
}

struct DragSpotsKey: PreferenceKey {
    static var defaultValue: [DragKey: CGRect] = [:]
    static func reduce(value: inout [DragKey: CGRect], nextValue: () -> [DragKey: CGRect]) { value.merge(nextValue()) { $1 } }
}

final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    /// Let it go right up to (and over) the menu bar instead of macOS pushing it back down.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { ScreenClamp.clamp(frameRect) }

    /// Pink blinking cursor in every text box (the default is system blue).
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let ok = super.makeFirstResponder(responder)
        if let tv = firstResponder as? NSTextView {
            tv.insertionPointColor = MainActor.assumeIsolated { Palette.nsStroke }
        }
        return ok
    }

    /// Menu-bar apps have no Edit menu, so ⌘V/⌘C/⌘X/⌘A/⌘Z never reach text fields. Route them by hand.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods == .command || mods == [.command, .shift], let key = event.charactersIgnoringModifiers?.lowercased() {
            let action: Selector?
            switch (key, mods.contains(.shift)) {
            case ("v", false): action = #selector(NSText.paste(_:))
            case ("c", false): action = #selector(NSText.copy(_:))
            case ("x", false): action = #selector(NSText.cut(_:))
            case ("a", false): action = #selector(NSText.selectAll(_:))
            case ("z", false): action = Selector(("undo:"))
            case ("z", true):  action = Selector(("redo:"))
            default: action = nil
            }
            if let action, NSApp.sendAction(action, to: nil, from: self) { return true }
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// The always-on bar at the top of the screen.
@MainActor
final class BarController {
    let panel: KeyPanel
    let ui = BarUI()
    private let host: ClickThroughHost<GoalsBarView>
    private var bag = Set<AnyCancellable>()
    private var clickOutside: Any?
    private var clickInside: Any?

    init(store: Store, feeds: Feeds, actions: BarActions) {
        panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 496, height: 56), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = false   // only the pill/blob moves it (MovesWindow), so rows can be dragged
        panel.hidesOnDeactivate = false
        self.store = store
        host = ClickThroughHost(rootView: GoalsBarView(store: store, ui: ui, feeds: feeds, actions: actions))
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        ui.window = panel
        // Clicking inside the bar but not on the item being edited ends the edit.
        clickInside = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, event.window === self.panel else { return }
                let p = event.locationInWindow
                let pt = CGPoint(x: p.x, y: self.host.bounds.height - p.y)   // SwiftUI coords are top-down
                // the stats card stays open for clicks in the bar (theme, etc.); switching tabs or clicking outside Blobby closes it
                guard self.ui.editingGoal != nil || self.ui.editingTask != nil else { return }
                guard !self.ui.editingFrame.insetBy(dx: -2, dy: -2).contains(pt) else { return }
                let goal = self.ui.editingGoal, task = self.ui.editingTask
                self.panel.makeFirstResponder(nil)   // lets the field save and close normally
                DispatchQueue.main.async {
                    // only clear the one we were editing (the click may have opened a different one)
                    if self.ui.editingGoal == goal { self.ui.editingGoal = nil }
                    if self.ui.editingTask == task { self.ui.editingTask = nil }
                }
            }
            return event
        }
        // Clicking anywhere outside Blobby folds the bar back up.
        clickOutside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.ui.expanded else { return }
                self.ui.expanded = false
                self.ui.editingGoal = nil
                self.ui.editingTask = nil
            }
        }

        store.objectWillChange.map { _ in () }
            .merge(with: ui.objectWillChange.map { _ in () })
            .merge(with: feeds.objectWillChange.map { _ in () })
            .debounce(for: .milliseconds(10), scheduler: RunLoop.main)
            .sink { [weak self] in self?.resize() }
            .store(in: &bag)
        resize()
        placeRight()
        // slide into the edge when idle, out on hover or when it needs you
        tuckTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tuckTick() }
        }
        peek(seconds: 6)   // say hi on launch so you know it's there
    }

    // MARK: edge tuck
    static var tuckOn: Bool {
        get { UserDefaults.standard.object(forKey: "tuckBar") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "tuckBar") }
    }
    static let peekEvery: TimeInterval = 20 * 60
    private var tuckTimer: Timer?
    private var tucked = false
    private var homeRight: CGFloat = 0       // right edge before tucking
    private var homeTop: CGFloat = 0
    private var lastNeeded = Date()
    private var peekUntil = Date.distantPast
    private var hoverTicks = 0
    private var store: Store?

    /// Slide out for a few seconds, then tuck back in.
    func peek(seconds: TimeInterval) {
        peekUntil = Date().addingTimeInterval(seconds)
        lastNeeded = Date()
        if tucked { untuck(animated: true) }
    }

    private func screenFrame(for r: NSRect) -> NSRect {
        let mid = NSPoint(x: r.midX, y: r.midY)
        return (NSScreen.screens.first { NSPointInRect(mid, $0.frame) } ?? NSScreen.main ?? NSScreen.screens[0]).frame
    }

    private func tuckTick() {
        guard panel.isVisible else { return }
        let now = Date()
        let mouse = NSEvent.mouseLocation
        let f = panel.frame
        let s = store?.state.session
        let timeUp = s.map { !$0.isPaused && $0.isTimeUp } ?? false
        let dragging = NSEvent.pressedMouseButtons & 1 != 0 && f.insetBy(dx: -30, dy: -30).contains(mouse)

        if tucked {
            // the little tab (plus a hair of slack) is the hover target; a short dwell so passing by doesn't pop it
            hoverTicks = f.insetBy(dx: -6, dy: -6).contains(mouse) ? hoverTicks + 1 : 0
            if !Self.tuckOn || ui.expanded || timeUp || hoverTicks >= 2 { untuck(animated: !ui.expanded); return }
            if now.timeIntervalSince(lastNeeded) > Self.peekEvery { peek(seconds: 6) }
            return
        }
        // open but ignored: fold it back up so it can tuck (not while you're typing in it)
        if ui.expanded, Self.tuckOn, !timeUp, !dragging, ui.editingTask == nil, ui.editingGoal == nil, ui.pickingDay == nil,
           !f.insetBy(dx: -24, dy: -24).contains(mouse) {
            let away = now.timeIntervalSince(lastNeeded)
            if away > (panel.isKeyWindow ? 45 : 12) {
                withAnimation(.easeInOut(duration: 0.2)) { ui.expanded = false }
                lastNeeded = now
            }
            return
        }
        let needed = ui.expanded || timeUp || dragging || now < peekUntil || f.insetBy(dx: -24, dy: -24).contains(mouse)
        if needed || !Self.tuckOn { lastNeeded = now; return }
        if now.timeIntervalSince(lastNeeded) > 2.5 { tuck() }
    }

    private func tuck() {
        let f = panel.frame
        homeRight = f.maxX
        homeTop = f.maxY
        ui.tuckedRight = f.midX >= screenFrame(for: f).midX
        tucked = true
        hoverTicks = 0
        withAnimation(.easeInOut(duration: 0.25)) { ui.tucked = true }   // resize() slides it to the edge
    }

    private func untuck(animated: Bool) {
        guard tucked else { return }
        tucked = false
        lastNeeded = Date()
        if animated { withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { ui.tucked = false } }
        else { ui.tucked = false; resize() }
    }

    /// Docked to the right edge, just under the menu bar.
    func placeRight() {
        if tucked { tucked = false; ui.tucked = false; lastNeeded = Date() }
        let v = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let f = panel.frame
        panel.setFrameOrigin(NSPoint(x: v.maxX - f.width - 4, y: v.maxY - f.height - 4))
    }

    func resize() {
        let fit = host.fittingSize
        var f = panel.frame
        if ProcessInfo.processInfo.environment["BLOBBY_DEBUG"] != nil { NSLog("bar fit=\(fit) frame=\(f) visible=\(panel.isVisible)") }
        if tucked && ui.expanded { tucked = false; ui.tucked = false }
        guard abs(f.height - fit.height) > 0.5 || abs(f.width - fit.width) > 0.5 else { return }
        let top = f.maxY, right = f.maxX
        f.size = fit
        f.origin.y = top - fit.height
        f.origin.x = right - fit.width
        let sf = screenFrame(for: panel.frame)
        if ui.tucked {
            // flush into the top corner, right under the menu bar
            let vf = (NSScreen.screens.first { $0.frame == sf } ?? NSScreen.main)?.visibleFrame ?? sf
            f.origin.x = ui.tuckedRight ? sf.maxX - fit.width : sf.minX
            f.origin.y = vf.maxY - fit.height
        } else if homeRight > 0 {
            f.origin.y = homeTop - fit.height
            f.origin.x = ScreenClamp.clamp(NSRect(x: homeRight - fit.width, y: f.minY, width: fit.width, height: fit.height)).minX
            homeRight = 0   // back home; from here it pins to its own corner again
        }
        if panel.isVisible && hasSized {
            // grow/shrink smoothly, pinned to the top-right corner
            NSAnimationContext.runAnimationGroup { c in
                c.duration = 0.2
                c.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(f, display: true)
            }
        } else {
            panel.setFrame(f, display: true)
        }
        hasSized = true
    }
    private var hasSized = false

    func show() { panel.orderFrontRegardless() }
    func toggle() { panel.isVisible ? panel.orderOut(nil) : show() }
    func expand() { ui.expanded = true; show(); panel.makeKey() }
    /// Morning check-in: open on your first goal (without stealing your keyboard).
    func startMorning() {
        ui.morningIndex = 0
        ui.expanded = true
        show()
    }
    /// ⌃⌥B: open the bar (or close it if it's already open) with the cursor ready to type.
    func hotKeyPressed() {
        if ui.expanded && panel.isKeyWindow { ui.expanded = false; return }
        expand()
        ui.focusRequest += 1
    }
}

/// Tucked away: a little triangle in the top corner of the screen, in the theme's colors.
/// Locked in, a darker triangle inside it shrinks as time runs out.
struct EdgeTab: View {
    var session: Session?
    var right: Bool
    @ObservedObject private var themeStore = ThemeStore.shared
    private let size: CGFloat = 23

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { ctx in
            ZStack(alignment: right ? .topTrailing : .topLeading) {
                CornerTriangle(right: right)
                    .fill(LinearGradient(colors: [Palette.shine, Palette.fill],
                                         startPoint: right ? .bottomLeading : .bottomTrailing,
                                         endPoint: right ? .topTrailing : .topLeading))
                CornerTriangle(right: right).stroke(Palette.stroke.opacity(0.7), lineWidth: 0.8)
                if let s = session {
                    let left = GoalsBarView.fractionLeft(s, now: ctx.date)
                    let k = min(size - 6.75, 11.75 + 12.5 * left)
                    CornerTriangle(right: right).fill(Palette.stroke.opacity(0.85)).frame(width: k, height: k)
                }
            }
            .frame(width: size, height: size)
        }
        .help(session.map { "Locked in: \($0.goal)" } ?? "Blobby")
    }
}

/// The shrink toggle: a soft, jelly-like rounded triangle with a little shine, like the theme blob.
/// Off, it's just a pale outline.
struct GumdropTriangle: View {
    var on: Bool
    @ObservedObject private var themeStore = ThemeStore.shared
    var body: some View {
        ZStack {
            RoundedTriangle()
                .fill(on ? AnyShapeStyle(LinearGradient(colors: [Palette.shine, Palette.fill], startPoint: .top, endPoint: .bottom))
                         : AnyShapeStyle(Palette.shine.opacity(0.4)))
            RoundedTriangle().stroke(Palette.stroke.opacity(on ? 1 : 0.55), lineWidth: 1)
            if on {
                Circle().fill(.white.opacity(0.9)).frame(width: 2.2, height: 2.2).offset(x: -1.6, y: -0.5)
            }
        }
        .frame(width: 14, height: 12)
        .scaleEffect(on ? 1 : 0.88)
    }
}

/// An upward triangle with soft, rounded corners.
struct RoundedTriangle: Shape {
    func path(in r: CGRect) -> Path {
        let top = CGPoint(x: r.midX, y: r.minY), bl = CGPoint(x: r.minX, y: r.maxY), br = CGPoint(x: r.maxX, y: r.maxY)
        let rad = min(r.width, r.height) * 0.22
        var p = Path()
        p.move(to: CGPoint(x: (bl.x + br.x) / 2, y: r.maxY))
        p.addArc(tangent1End: br, tangent2End: top, radius: rad)
        p.addArc(tangent1End: top, tangent2End: bl, radius: rad)
        p.addArc(tangent1End: bl, tangent2End: br, radius: rad)
        p.closeSubpath()
        return p
    }
}

/// A right triangle tucked into a top corner.
struct CornerTriangle: Shape {
    var right: Bool
    func path(in r: CGRect) -> Path {
        let corner = right ? CGPoint(x: r.maxX, y: r.minY) : CGPoint(x: r.minX, y: r.minY)
        let a = right ? CGPoint(x: r.minX, y: r.minY) : CGPoint(x: r.maxX, y: r.minY)
        let b = right ? CGPoint(x: r.maxX, y: r.maxY) : CGPoint(x: r.minX, y: r.maxY)
        var p = Path()
        p.move(to: corner)
        p.addLine(to: a)
        p.addLine(to: b)
        p.closeSubpath()
        return p
    }
}

/// A little drawn eye in the theme's colors: open (blob stays in the corner) or closed with lashes (blob hides until needed).
struct CuteEye: View {
    var open: Bool
    @ObservedObject private var themeStore = ThemeStore.shared   // redraw when the theme flips

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            let line = StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round)
            let ink = GraphicsContext.Shading.color(Palette.stroke)
            if open {
                // almond outline
                var lid = Path()
                lid.move(to: CGPoint(x: 1, y: h * 0.55))
                lid.addQuadCurve(to: CGPoint(x: w - 1, y: h * 0.55), control: CGPoint(x: w / 2, y: -h * 0.05))
                lid.addQuadCurve(to: CGPoint(x: 1, y: h * 0.55), control: CGPoint(x: w / 2, y: h * 1.15))
                ctx.fill(lid, with: .color(Palette.fill.opacity(0.5)))
                ctx.stroke(lid, with: ink, style: line)
                // iris + sparkle
                let r = h * 0.27
                ctx.fill(Path(ellipseIn: CGRect(x: w / 2 - r, y: h * 0.55 - r, width: 2 * r, height: 2 * r)), with: ink)
                ctx.fill(Path(ellipseIn: CGRect(x: w / 2 - r * 0.15, y: h * 0.55 - r * 0.75, width: r * 0.6, height: r * 0.6)), with: .color(.white))
                // three lashes on top
                for (x, dx) in [(0.28, -1.2), (0.5, 0.0), (0.72, 1.2)] {
                    var l = Path()
                    l.move(to: CGPoint(x: w * x, y: h * 0.2))
                    l.addLine(to: CGPoint(x: w * x + dx, y: h * 0.02))
                    ctx.stroke(l, with: ink, style: line)
                }
            } else {
                // closed: a sleepy curve with lashes hanging down
                var lid = Path()
                lid.move(to: CGPoint(x: 1, y: h * 0.4))
                lid.addQuadCurve(to: CGPoint(x: w - 1, y: h * 0.4), control: CGPoint(x: w / 2, y: h * 0.95))
                ctx.stroke(lid, with: ink, style: line)
                for (x, dx) in [(0.28, -1.2), (0.5, 0.0), (0.72, 1.2)] {
                    let y = x == 0.5 ? h * 0.67 : h * 0.6
                    var l = Path()
                    l.move(to: CGPoint(x: w * x, y: y))
                    l.addLine(to: CGPoint(x: w * x + dx, y: y + h * 0.25))
                    ctx.stroke(l, with: ink, style: line)
                }
            }
        }
        .frame(width: 15, height: 11)
    }
}


/// This week at a glance: focus, drifts, water, to-dos done, and what pulls you away. Opens from the hours line.
struct StatsCard: View {
    @ObservedObject var store: Store
    @ObservedObject private var themeStore = ThemeStore.shared

    /// Everything the card shows, worked out once.
    private struct Numbers {
        var today = 0, n = 1
        var days: [DayStats] = [], last: [DayStats] = []
        var hours: [Double] = [], lastHours: [Double] = []
        var current = true   // this week (false = looking back at an older one)
    }
    private var numbers: Numbers {
        let keys = Week.keys(weeksBack: weeksBack), lastKeys = Week.keys(weeksBack: weeksBack + 1)
        var x = Numbers()
        x.current = weeksBack == 0
        x.n = x.current ? Week.daysIn() : 7; x.today = x.n - 1
        x.days = keys.map { store.stats($0) }
        if x.current { x.days[x.today].water = max(x.days[x.today].water, Self.waterNow) }   // glasses from before stats were kept
        x.last = lastKeys.map { store.stats($0) }
        let by = store.liveProgress().byDay ?? [:]   // includes the lock-in running right now
        x.hours = zip(keys, x.days).map { Week.focusSecs($0, by: by, stats: $1) / 3600 }
        x.lastHours = zip(lastKeys, x.last).map { Week.focusSecs($0, by: by, stats: $1) / 3600 }
        return x
    }

    private static let letters = ["M", "T", "W", "T", "F", "S", "S"]
    private static let dayNames = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    @State private var hoverInfo: String?   // shown up top while you hover a bar or drop
    @State private var weeksBack = 0          // 0 = this week, 1 = last week, …

    /// "this week", "last week", or the dates ("Nov 17 – 23").
    private var weekTitle: String {
        if weeksBack == 0 { return "this week" }
        if weeksBack == 1 { return "last week" }
        let keys = Week.keys(weeksBack: weeksBack)
        let f = DateFormatter(); f.dateFormat = "MMM d"
        let a = Date(timeIntervalSince1970: Double(keys[0]) ?? 0), b = Date(timeIntervalSince1970: Double(keys[6]) ?? 0)
        return "\(f.string(from: a)) – \(f.string(from: b))"
    }

    var body: some View {
        let x = numbers
        let oldest = store.oldestWeekBack()
        let hoursNow = x.hours.prefix(x.n).reduce(0, +), hoursBefore = x.lastHours.prefix(x.n).reduce(0, +)
        let drifts = x.days.map { Double($0.drifts) }
        let driftsNow = drifts.prefix(x.n).reduce(0, +)
        let driftsBefore = Double(x.last.prefix(x.n).map(\.drifts).reduce(0, +))
        let doneSum = x.days.map(\.tasksDone).reduce(0, +), totalSum = x.days.map(\.tasksTotal).reduce(0, +)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(hoverInfo ?? weekTitle).font(.caption2)
                    .foregroundStyle(hoverInfo == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Palette.stroke))
                    .lineLimit(1)
                Spacer()
                Button { withAnimation(.easeInOut(duration: 0.15)) { weeksBack += 1 } } label: {
                    Image(systemName: "chevron.left").font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(.plain).foregroundStyle(Palette.stroke).help("Week before")
                .opacity(weeksBack < oldest ? 1 : 0).disabled(weeksBack >= oldest)   // nothing recorded before this
                Button { withAnimation(.easeInOut(duration: 0.15)) { weeksBack = max(0, weeksBack - 1) } } label: {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(.plain).foregroundStyle(weeksBack == 0 ? AnyShapeStyle(.quaternary) : AnyShapeStyle(Palette.stroke))
                .disabled(weeksBack == 0).help("Next week")
            }
            Grid(alignment: .leading, horizontalSpacing: 4, verticalSpacing: 4) {
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    ForEach(0..<7, id: \.self) { i in
                        Text(Self.letters[i]).font(.system(size: 9, weight: x.current && i == x.today ? .bold : .regular))
                            .foregroundStyle(x.current && i == x.today ? AnyShapeStyle(Palette.stroke) : AnyShapeStyle(.tertiary))
                            .frame(width: 12)
                    }
                }
                row("focus", x, values: x.hours, scale: max(x.hours.max() ?? 0, 0.1), tip: { Growth.hoursText($0) + " focus" }) {
                    Text(Growth.hoursText(hoursNow))
                    arrow(now: hoursNow, before: hoursBefore, beforeText: Growth.hoursText(hoursBefore), moreIsGood: true)
                }
                row("drifts", x, values: drifts, scale: max(drifts.max() ?? 0, 1), tip: { "\(Int($0)) drifts" }) {
                    Text("\(Int(driftsNow))")
                    arrow(now: driftsNow, before: driftsBefore, beforeText: "\(Int(driftsBefore))", moreIsGood: false)
                }
                let water = x.days.map { Double($0.water) }
                row("water", x, values: water, scale: max(water.max() ?? 0, 1), tip: { "\(Int($0)) glass\(Int($0) == 1 ? "" : "es")" }, water: true) {
                    Text("\(Int(water.reduce(0, +)))")
                }
                row("done", x, values: x.days.map { $0.tasksTotal > 0 ? Double($0.tasksDone) / Double($0.tasksTotal) : 0 }, scale: 1,
                    tip: { _ in "" }, tips: x.days.map { "\($0.tasksDone) of \($0.tasksTotal) to-dos" }) {
                    Text("\(doneSum)/\(totalSum)")
                }
            }
            distractionsLine(x.days)
            let best = Self.focusWindow(x.days + x.last), worst = Self.driftWindow(x.days + x.last)
            if best != nil || worst != nil {
                HStack(spacing: 5) {
                    if let best { Text("focus best \(best)") }
                    if best != nil, worst != nil { Text("·").foregroundStyle(.tertiary) }
                    if let worst { Text("drift most \(worst)") }
                }
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if x.current { closedLine }   // tabs closed in the last day, so only on this week
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Palette.fill.opacity(0.18)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.1), lineWidth: 0.5))
    }

    /// One row: name, a pink square per day (darker = more; hover for the number), then the week's total.
    private func row<T: View>(_ name: String, _ x: Numbers, values: [Double], scale: Double,
                              tip: @escaping (Double) -> String, tips: [String]? = nil, water: Bool = false,
                              @ViewBuilder total: () -> T) -> some View {
        GridRow {
            Text(name).font(.caption).foregroundStyle(.secondary)
            ForEach(0..<7, id: \.self) { i in
                Group {
                    if water { drop(values[i] / scale, future: i > x.today) } else { bar(values[i] / scale, future: i > x.today) }
                }
                    .onHover { over in
                        let info = Self.dayNames[i] + " · " + (tips?[i] ?? tip(values[i]))
                        if over, i <= x.today { hoverInfo = info } else if hoverInfo == info { hoverInfo = nil }
                    }
            }
            HStack(spacing: 3) { total() }.font(.caption).foregroundStyle(.secondary).padding(.leading, 4).fixedSize()
        }
    }

    /// A thin column, taller for more (hover for the number).
    private func bar(_ frac: Double, future: Bool) -> some View {
        let f = min(1, max(0, frac))
        return VStack(spacing: 0) {
            Spacer(minLength: 0)
            Capsule()
                .fill(future ? AnyShapeStyle(Color.primary.opacity(0.06)) : AnyShapeStyle(Palette.stroke.opacity(f > 0 ? 0.85 : 0.2)))
                .frame(width: 5, height: future || f == 0 ? 2 : 3 + 13 * f)
        }
        .frame(width: 12, height: 16)
        .contentShape(Rectangle())
    }

    /// A tiny drop per day, fuller on days you drank more.
    private func drop(_ frac: Double, future: Bool) -> some View {
        let f = CGFloat(min(1, max(0, frac)))
        return ZStack {
            Image(systemName: "drop").foregroundStyle(Palette.stroke.opacity(future ? 0.2 : 0.55))
            Image(systemName: "drop.fill").foregroundStyle(Palette.stroke)
                .mask(VStack(spacing: 0) { Spacer(minLength: 0); Rectangle().frame(height: 12 * f) }.frame(height: 12))
        }
        .font(.system(size: 10))
        .frame(width: 12, height: 16)
        .contentShape(Rectangle())
    }

    /// ↑/↓ against the same days last week (pink = the good direction).
    @ViewBuilder private func arrow(now: Double, before: Double, beforeText: String, moreIsGood: Bool) -> some View {
        if before > 0 && now != before {
            let up = now > before
            Text(up ? "↑" : "↓").fontWeight(.bold)
                .foregroundStyle(up == moreIsGood ? AnyShapeStyle(Palette.stroke) : AnyShapeStyle(.tertiary))
                .help("\(beforeText) by this point last week")
        }
    }

    /// Tabs Blobby closed in the last day: each name opens its page; reopen all / clear.
    @ViewBuilder private var closedLine: some View {
        let items = store.recentLater
        if !items.isEmpty {
            HStack(alignment: .top, spacing: 5) {
                Text("closed").foregroundStyle(.secondary).frame(width: 40, alignment: .leading)
                // wraps onto more lines when there are a lot of tabs
                FlowLayout(spacing: 0) {
                    ForEach(Array(items.prefix(20).enumerated()), id: \.offset) { i, item in
                        Text({ () -> AttributedString in
                            var name = AttributedString(GoalsBarView.laterTitle(item))
                            name.link = URL(string: item.url)
                            name.foregroundColor = Palette.stroke
                            var dot = AttributedString(" · ")
                            dot.foregroundColor = i == min(items.count, 20) - 1 ? Color.secondary.opacity(0.5) : Palette.stroke.opacity(0.6)
                            return name + dot
                        }()).tint(Palette.stroke).lineLimit(1)
                    }
                    HStack(spacing: 0) {   // the two buttons wrap together
                        Button("reopen all") {
                            for item in items.reversed() { if let u = URL(string: item.url) { NSWorkspace.shared.open(u) } }
                            store.state.later.removeAll()
                        }
                        .foregroundStyle(.secondary)
                        Text(" · ").foregroundStyle(.tertiary)
                        Button("clear") { withAnimation(.easeInOut(duration: 0.2)) { store.state.later.removeAll() } }
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .buttonStyle(.plain)
            .font(.caption)
            .help("tabs Blobby closed in the last day")
        }
    }

    @ViewBuilder private func distractionsLine(_ days: [DayStats]) -> some View {
        let top = Self.topDistractions(days)
        if !top.isEmpty {
            HStack(spacing: 5) {
                Text("pulls").foregroundStyle(.secondary).frame(width: 40, alignment: .leading)
                Text(top.joined(separator: "  ·  ")).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
            .font(.caption)
            .help("what you drifted to most this week, and about how long")
        }
    }

    static func topDistractions(_ days: [DayStats]) -> [String] {
        var count: [String: Int] = [:], secs: [String: Double] = [:]
        for d in days {
            for (k, v) in d.distractions ?? [:] { count[k, default: 0] += v }
            for (k, v) in d.distractionSecs ?? [:] { secs[k, default: 0] += v }
        }
        let top = count.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(3)
        return top.map { "\($0.key) \($0.value)×" + minutes(secs[$0.key] ?? 0) }
    }

    private static func minutes(_ s: Double) -> String {
        let m = Int(s / 60)
        guard m >= 15 else { return "" }   // a few minutes isn't worth showing
        return m < 60 ? " ~\(m)m" : " ~\(m / 60)h\(m % 60 > 0 ? " \(m % 60)m" : "")"
    }

    /// The 2-hour stretch you drift in most, once there's enough to go on.
    static func driftWindow(_ days: [DayStats]) -> String? {
        var byHour = [Int](repeating: 0, count: 24)
        for d in days { for (h, c) in d.driftHours ?? [:] where (0..<24).contains(h) { byHour[h] += c } }
        guard byHour.reduce(0, +) >= 15 else { return nil }
        var best = 0, bestCount = -1
        for h in 0..<24 {
            let c: Int = byHour[h] + byHour[(h + 1) % 24]
            if c > bestCount { best = h; bestCount = c }
        }
        return "\(ampm(best))–\(ampm((best + 2) % 24))"
    }

    /// The 2-hour stretch you're locked in and on task the most, once there's 2h+ to go on.
    static func focusWindow(_ days: [DayStats]) -> String? {
        var byHour = [Double](repeating: 0, count: 24)
        for d in days { for (h, secs) in d.focusHours ?? [:] where (0..<24).contains(h) { byHour[h] += secs } }
        guard byHour.reduce(0, +) >= 2 * 3600 else { return nil }
        var best = 0, bestSecs = -1.0
        for h in 0..<24 {
            let c = byHour[h] + byHour[(h + 1) % 24]
            if c > bestSecs { best = h; bestSecs = c }
        }
        return "\(ampm(best))–\(ampm((best + 2) % 24))"
    }
    static func ampm(_ h: Int) -> String { let x = h % 12 == 0 ? 12 : h % 12; return "\(x)\(h < 12 ? "am" : "pm")" }

    private static var waterNow: Int {
        let d = UserDefaults.standard
        return d.double(forKey: "waterDay") == Calendar.current.startOfDay(for: Date()).timeIntervalSince1970 ? d.integer(forKey: "waterCount") : 0
    }
}

/// "Pick a day…": a small month view. Today is outlined, the chosen day fills in, and a dot marks
/// days that already have something (planned to-dos, Canvas due dates). Hover a dotted day to see what.
struct MonthPicker: View {
    var selected: Date?
    var marks: [Date: [String]]          // start of day → what's on it
    var pick: (Date) -> Void
    @State private var month = Calendar.current.date(from: Calendar.current.dateComponents([.year, .month], from: Date()))!
    @State private var hoverDay: Date?

    private static let letters = ["M", "T", "W", "T", "F", "S", "S"]
    private var cal: Calendar { var c = Calendar.current; c.firstWeekday = 2; return c }

    /// The month's days, padded with nils so the 1st lands under its weekday (Monday first).
    private var cells: [Date?] {
        let days = cal.range(of: .day, in: .month, for: month)!.count
        let lead = (cal.component(.weekday, from: month) + 5) % 7
        return Array(repeating: nil, count: lead) + (0..<days).map { cal.date(byAdding: .day, value: $0, to: month) }
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                arrow("chevron.left", -1)
                Spacer()
                Text(month.formatted(.dateTime.month(.wide).year())).font(.system(size: 12, weight: .semibold))
                Spacer()
                arrow("chevron.right", 1)
            }
            let grid = cells
            Grid(horizontalSpacing: 2, verticalSpacing: 2) {
                GridRow { ForEach(0..<7, id: \.self) { Text(Self.letters[$0]).font(.system(size: 9)).foregroundStyle(.tertiary).frame(width: 24) } }
                ForEach(0..<(grid.count + 6) / 7, id: \.self) { r in
                    GridRow {
                        ForEach(0..<7, id: \.self) { c in
                            let i = r * 7 + c
                            if i < grid.count, let d = grid[i] { cell(d) } else { Color.clear.frame(width: 24, height: 24) }
                        }
                    }
                }
            }
        }
        .padding(10)
        .frame(width: 196)
    }

    private func arrow(_ icon: String, _ step: Int) -> some View {
        Button { month = cal.date(byAdding: .month, value: step, to: month)! } label: {
            Image(systemName: icon).font(.system(size: 10, weight: .semibold)).frame(width: 18, height: 18).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(Palette.stroke)
    }

    private func cell(_ d: Date) -> some View {
        let today = Calendar.current.isDateInToday(d)
        let past = d < Calendar.current.startOfDay(for: Date()) && !today
        let chosen = selected.map { cal.isDate($0, inSameDayAs: d) } ?? false
        let marked = !(marks[d]?.isEmpty ?? true)
        return Button { pick(d) } label: {
            ZStack {
                if chosen { Circle().fill(Palette.stroke) }
                else if today { Circle().stroke(Palette.stroke, lineWidth: 1.2) }
                else if hoverDay == d { Circle().fill(Palette.fill.opacity(0.35)) }
                Text("\(cal.component(.day, from: d))")
                    .font(.system(size: 11, weight: today || chosen ? .semibold : .regular))
                    .foregroundStyle(chosen ? AnyShapeStyle(Color.white) : past ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                if marked {
                    Circle().fill(chosen ? Color.white : Palette.stroke).frame(width: 3, height: 3).offset(y: 8)
                }
            }
            .frame(width: 24, height: 24)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(past)
        .onHover { over in if over { hoverDay = d } else if hoverDay == d { hoverDay = nil } }
    }
}


/// Notes editor: links turn clickable, and text can be bold / italic / underlined / struck through,
/// colored and set in another font. Formatting is saved as runs over the plain text (see NoteStyle),
/// and the look is rebuilt from those runs so it follows the theme and never keeps pasted-in styling.
struct LinkTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var styles: [NoteStyle]
    var linkColor: NSColor

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let tv = scroll.documentView as! NSTextView
        // older text engine: the new one sometimes skips drawing lines below where the box used to end after it grows
        _ = tv.layoutManager
        tv.delegate = context.coordinator
        tv.drawsBackground = false
        tv.isRichText = true
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.font = NoteFormat.baseFont
        tv.textColor = .labelColor
        tv.textContainerInset = .zero
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        context.coordinator.textView = tv
        context.coordinator.watchScroll(scroll.contentView)
        context.coordinator.load(text, styles, into: tv)
        NoteFormat.shared.editor = context.coordinator
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? NSTextView else { return }
        if tv.string != text {
            let sel = tv.selectedRanges
            context.coordinator.load(text, styles, into: tv)
            let len = (text as NSString).length
            tv.selectedRanges = sel.map { r in
                let x = r.rangeValue
                return NSValue(range: NSRange(location: min(x.location, len), length: 0))
            }
        } else {
            context.coordinator.restyle(tv)   // theme may have changed
        }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: LinkTextView
        weak var textView: NSTextView?
        nonisolated(unsafe) private var keys: Any?
        nonisolated(unsafe) private var clicks: Any?
        private var scrolled: Any?
        private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        init(_ p: LinkTextView) {
            parent = p
            super.init()
            watchClicks()
            // Cmd+B / I / U and Cmd+Shift+X while you're typing in the notes
            keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in MainActor.assumeIsolated {
                guard let self, let tv = self.textView, tv.window?.firstResponder === tv else { return e }
                let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
                let key = e.charactersIgnoringModifiers?.lowercased()
                switch (mods, key) {
                case ([.command], "b"): self.toggle(.b)
                case ([.command], "i"): self.toggle(.i)
                case ([.command], "u"): self.toggle(.u)
                case ([.command, .shift], "x"): self.toggle(.s)
                default: return e
                }
                return nil
            } }
        }
        func stop() {
            if let k = keys { NSEvent.removeMonitor(k); keys = nil }
            if let c = clicks { NSEvent.removeMonitor(c); clicks = nil }
            if NoteFormat.shared.editor === self { NoteFormat.shared.editor = nil; NoteFormat.shared.selRect = nil; NoteFormat.shared.pick = nil }
            if let o = scrolled { NotificationCenter.default.removeObserver(o); scrolled = nil }
        }
        deinit {
            if let k = keys { NSEvent.removeMonitor(k) }
            if let c = clicks { NSEvent.removeMonitor(c) }
        }
        /// Clicking outside the notes text (and outside the format bar) lets go of the selection.
        private func watchClicks() {
            clicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in MainActor.assumeIsolated {
                guard let self, let tv = self.textView, tv.selectedRange().length > 0 else { return e }
                if e.window === tv.window, let win = tv.window {
                    let inText = tv.convert(e.locationInWindow, from: nil)
                    if tv.visibleRect.contains(inText) { return e }
                    let h = win.contentView?.bounds.height ?? win.frame.height
                    let top = CGPoint(x: e.locationInWindow.x, y: h - e.locationInWindow.y)
                    if NoteFormat.shared.barFrame.insetBy(dx: -4, dy: -4).contains(top) { return e }
                }
                tv.setSelectedRange(NSRange(location: tv.selectedRange().location, length: 0))
                return e
            } }
        }

        func watchScroll(_ clip: NSClipView) {
            clip.postsBoundsChangedNotifications = true
            scrolled = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self, NoteFormat.shared.editor === self { NoteFormat.shared.refresh(from: self) } }
            }
        }
        func textDidBeginEditing(_ n: Notification) { NoteFormat.shared.editor = self }
        func textViewDidChangeSelection(_ n: Notification) { NoteFormat.shared.refresh(from: self) }

        func textDidChange(_ n: Notification) {
            guard let tv = n.object as? NSTextView else { return }
            restyle(tv)
            parent.text = tv.string
            parent.styles = NoteFormat.runs(in: tv.textStorage)
            NoteFormat.shared.refresh(from: self)
        }

        func load(_ text: String, _ styles: [NoteStyle], into tv: NSTextView) {
            tv.string = text
            if let ts = tv.textStorage { NoteFormat.apply(styles, to: ts) }
            restyle(tv)
        }

        func restyle(_ tv: NSTextView) {
            tv.linkTextAttributes = [.foregroundColor: parent.linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue, .cursor: NSCursor.pointingHand]
            guard let ts = tv.textStorage else { return }
            ts.beginEditing()
            NoteFormat.paint(ts)
            let full = NSRange(location: 0, length: ts.length)
            Self.detector?.enumerateMatches(in: ts.string, range: full) { m, _, _ in
                if let m, let url = m.url { ts.addAttribute(.link, value: url, range: m.range) }
            }
            ts.endEditing()
            var typing = tv.typingAttributes
            for (k, v) in NoteFormat.look(of: typing) { typing[k] = v }
            typing.removeValue(forKey: .link)
            tv.typingAttributes = typing
        }

        /// Turns a style on for the selection (or for what you type next), or off if it's all on already.
        func toggle(_ k: NoteFormat.Flag) {
            guard let tv = textView else { return }
            let r = tv.selectedRange()
            if r.length == 0 {
                var t = tv.typingAttributes
                if t[k.key] as? Bool == true { t.removeValue(forKey: k.key) } else { t[k.key] = true }
                for (a, v) in NoteFormat.look(of: t) { t[a] = v }
                tv.typingAttributes = t
                NoteFormat.shared.refresh(from: self)
                return
            }
            let allOn = NoteFormat.all(tv.textStorage, r) { $0[k.key] as? Bool == true }
            change(tv, r) { ts in
                if allOn { ts.removeAttribute(k.key, range: r) } else { ts.addAttribute(k.key, value: true, range: r) }
            }
        }
        /// Sets (or clears, with nil) the color or font for the selection / what you type next.
        func set(_ key: NSAttributedString.Key, _ value: String?) {
            guard let tv = textView else { return }
            let r = tv.selectedRange()
            if r.length == 0 {
                var t = tv.typingAttributes
                if let value { t[key] = value } else { t.removeValue(forKey: key) }
                for (a, v) in NoteFormat.look(of: t) { t[a] = v }
                tv.typingAttributes = t
                NoteFormat.shared.refresh(from: self)
                return
            }
            change(tv, r) { ts in
                if let value { ts.addAttribute(key, value: value, range: r) } else { ts.removeAttribute(key, range: r) }
            }
        }
        /// Goes through the text view so it's undoable, then saves (textDidChange fires).
        private func change(_ tv: NSTextView, _ r: NSRange, _ edit: (NSTextStorage) -> Void) {
            guard let ts = tv.textStorage, tv.shouldChangeText(in: r, replacementString: nil) else { return }
            ts.beginEditing(); edit(ts); ts.endEditing()
            tv.didChangeText()
            tv.window?.makeFirstResponder(tv)
            tv.setSelectedRange(r)
        }
    }
}

/// The formatting bar talks to whichever notes page you're typing in.
@MainActor
final class NoteFormat: ObservableObject {
    static let shared = NoteFormat()
    weak var editor: LinkTextView.Coordinator? { didSet { if let e = editor { refresh(from: e) } } }
    /// What's on where the cursor is, so the bar can light up B / I / U / S.
    @Published var on: Set<Flag> = []
    @Published var color: String?
    @Published var font: String?
    /// Where the selected text sits in the notes box (top-left origin), nil when nothing's selected.
    @Published var selRect: CGRect? { didSet { if selRect == nil { pick = nil } } }
    /// "color" / "font" while picking one in the little bar; back to B I U S whenever the bar goes away.
    @Published var pick: String?
    /// The little bar's spot in the window (SwiftUI's top-left coords), so clicks on it don't count as clicking away.
    var barFrame: CGRect = .zero

    enum Flag: String, CaseIterable { case b, i, u, s
        var key: NSAttributedString.Key { NSAttributedString.Key("blobby.note." + rawValue) }
    }
    nonisolated static let colorKey = NSAttributedString.Key("blobby.note.color")
    nonisolated static let fontKey = NSAttributedString.Key("blobby.note.font")

    nonisolated static let baseSize: CGFloat = 13
    nonisolated static var baseFont: NSFont { .systemFont(ofSize: baseSize) }
    /// Height that shows exactly `lines` lines of plain notes text (plus the box's 6pt padding top and bottom).
    nonisolated static func height(lines: Int) -> CGFloat {
        let lm = NSLayoutManager()
        return (lm.defaultLineHeight(for: .systemFont(ofSize: 13)) * CGFloat(lines) + 12).rounded(.up)
    }

    /// Text colors come from the current theme (pink or lavender), so they always match.
    static let colors: [String] = ["accent", "deep", "soft", "mauve", "plum", "gray"]
    nonisolated private static var lavender: Bool {
        Thread.isMainThread ? MainActor.assumeIsolated { ThemeStore.shared.theme == .lavender } : false
    }
    nonisolated static func label(_ name: String?) -> String {
        switch name {
        case "accent": return "Theme"
        case "deep": return lavender ? "Violet" : "Berry"
        case "soft": return lavender ? "Lilac" : "Blush"
        case "mauve": return lavender ? "Orchid" : "Mauve"
        case "plum": return lavender ? "Periwinkle" : "Plum"
        case "gray": return "Gray"
        default: return "Normal"
        }
    }
    static let fonts: [(name: String, label: String)] = [
        ("rounded", "Rounded"), ("serif", "Serif"), ("mono", "Mono"),
    ]
    nonisolated static func nsColor(_ name: String?) -> NSColor {
        switch name {
        case "accent", "deep", "soft", "mauve", "plum", "gray":
            let hex: UInt32
            switch (name ?? "", lavender) {
            case ("accent", false): hex = 0xD4547D
            case ("deep", false):   hex = 0xA8336A
            case ("soft", false):   hex = 0xE58AA8
            case ("mauve", false):  hex = 0xA0628C
            case ("plum", false):   hex = 0x7A4E8F
            case ("gray", false):   hex = 0x9A8088
            case ("accent", true):  hex = 0x6B57CC
            case ("deep", true):    hex = 0x4E3AA6
            case ("soft", true):    hex = 0xA690E8
            case ("mauve", true):   hex = 0xB46FC4
            case ("plum", true):    hex = 0x6F86D9
            default:                hex = 0x8B85A3
            }
            return NSColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        default: return .labelColor
        }
    }
    nonisolated static func nsFont(_ name: String?, bold: Bool, italic: Bool) -> NSFont {
        var d = baseFont.fontDescriptor
        switch name {
        case "rounded": d = d.withDesign(.rounded) ?? d
        case "serif": d = d.withDesign(.serif) ?? d
        case "mono": d = d.withDesign(.monospaced) ?? d
        default: break
        }
        var traits: NSFontDescriptor.SymbolicTraits = []
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
        if !traits.isEmpty { d = d.withSymbolicTraits(traits) }
        return NSFont(descriptor: d, size: baseSize) ?? baseFont
    }

    /// The visible attributes that go with a set of formatting keys.
    nonisolated static func look(of a: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
        let on = { (f: Flag) in a[f.key] as? Bool == true }
        var out: [NSAttributedString.Key: Any] = [
            .font: nsFont(a[fontKey] as? String, bold: on(.b), italic: on(.i)),
            .foregroundColor: nsColor(a[colorKey] as? String),
        ]
        out[.underlineStyle] = on(.u) ? NSUnderlineStyle.single.rawValue : 0
        out[.strikethroughStyle] = on(.s) ? NSUnderlineStyle.single.rawValue : 0
        return out
    }
    /// Rebuilds the look of the whole note from its formatting keys (drops anything pasted in).
    nonisolated static func paint(_ ts: NSTextStorage) {
        let full = NSRange(location: 0, length: ts.length)
        var parts: [(NSRange, [NSAttributedString.Key: Any])] = []
        ts.enumerateAttributes(in: full) { a, r, _ in
            var keep: [NSAttributedString.Key: Any] = [:]
            for f in Flag.allCases where a[f.key] as? Bool == true { keep[f.key] = true }
            if let c = a[colorKey] { keep[colorKey] = c }
            if let f = a[fontKey] { keep[fontKey] = f }
            parts.append((r, keep.merging(look(of: keep)) { x, _ in x }))
        }
        for (r, a) in parts { ts.setAttributes(a, range: r) }
    }
    nonisolated static func apply(_ styles: [NoteStyle], to ts: NSTextStorage) {
        let n = ts.length
        for st in styles {
            let loc = max(0, min(st.loc, n)), len = max(0, min(st.len, n - loc))
            guard len > 0 else { continue }
            let r = NSRange(location: loc, length: len)
            if st.b == true { ts.addAttribute(Flag.b.key, value: true, range: r) }
            if st.i == true { ts.addAttribute(Flag.i.key, value: true, range: r) }
            if st.u == true { ts.addAttribute(Flag.u.key, value: true, range: r) }
            if st.s == true { ts.addAttribute(Flag.s.key, value: true, range: r) }
            if let c = st.color { ts.addAttribute(colorKey, value: c, range: r) }
            if let f = st.font { ts.addAttribute(fontKey, value: f, range: r) }
        }
    }
    /// The formatting in a note as saveable runs (adjacent identical runs merged).
    nonisolated static func runs(in ts: NSTextStorage?) -> [NoteStyle] {
        guard let ts else { return [] }
        var out: [NoteStyle] = []
        ts.enumerateAttributes(in: NSRange(location: 0, length: ts.length)) { a, r, _ in
            let on = { (f: Flag) in a[f.key] as? Bool == true ? true : nil }
            let st = NoteStyle(loc: r.location, len: r.length, b: on(.b), i: on(.i), u: on(.u), s: on(.s),
                               color: a[colorKey] as? String, font: a[fontKey] as? String)
            guard st.b != nil || st.i != nil || st.u != nil || st.s != nil || st.color != nil || st.font != nil else { return }
            if var last = out.last, last.loc + last.len == st.loc,
               last.b == st.b, last.i == st.i, last.u == st.u, last.s == st.s, last.color == st.color, last.font == st.font {
                last.len += st.len
                out[out.count - 1] = last
            } else {
                out.append(st)
            }
        }
        return out
    }
    nonisolated static func all(_ ts: NSTextStorage?, _ r: NSRange, _ test: ([NSAttributedString.Key: Any]) -> Bool) -> Bool {
        guard let ts, r.length > 0 else { return false }
        var ok = true
        ts.enumerateAttributes(in: r) { a, _, stop in if !test(a) { ok = false; stop.pointee = true } }
        return ok
    }

    func refresh(from e: LinkTextView.Coordinator) {
        guard let tv = e.textView else { return }
        let r = tv.selectedRange()
        let a: [NSAttributedString.Key: Any]
        if r.length > 0, let ts = tv.textStorage, r.location < ts.length {
            a = ts.attributes(at: r.location, effectiveRange: nil)
        } else {
            a = tv.typingAttributes
        }
        let rect = Self.rect(of: r, in: tv)
        if rect != selRect { selRect = rect }
        on = Set(Flag.allCases.filter { a[$0.key] as? Bool == true })
        color = a[Self.colorKey] as? String
        font = a[Self.fontKey] as? String
    }
    /// The selection's box in the visible part of the notes (nil if nothing's selected or it's scrolled away).
    private static func rect(of r: NSRange, in tv: NSTextView) -> CGRect? {
        guard r.length > 0, let lm = tv.layoutManager, let tc = tv.textContainer,
              let clip = tv.enclosingScrollView?.contentView else { return nil }
        let glyphs = lm.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
        var box = lm.boundingRect(forGlyphRange: glyphs, in: tc)
        // only the first line of a long selection, so the bar sits by where it starts
        let first = lm.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        if box.height > first.height + 1 { box = CGRect(x: min(box.minX, first.maxX), y: first.minY, width: first.maxX - first.minX, height: first.height)
            box.origin.x = lm.location(forGlyphAt: glyphs.location).x }
        box = box.offsetBy(dx: tv.textContainerOrigin.x, dy: tv.textContainerOrigin.y)
        let inClip = tv.convert(box, to: clip)
        let visible = inClip.offsetBy(dx: -clip.bounds.minX, dy: -clip.bounds.minY)
        guard visible.maxY > 0, visible.minY < clip.bounds.height else { return nil }
        return visible
    }
    func toggle(_ f: Flag) { editor?.toggle(f) }
    func setColor(_ c: String?) { editor?.set(Self.colorKey, c) }
    func setFont(_ f: String?) { editor?.set(Self.fontKey, f) }
}
