import AppKit
import SwiftUI
import Combine
import UniformTypeIdentifiers

struct BarActions {
    var start: (String, Date?) -> Void
    var end: () -> Void
    var extend: (Int) -> Void
}

@MainActor
final class BarUI: ObservableObject {
    weak var window: NSWindow?
    @Published var expanded = false
    @Published var notesExpanded = false
    @Published var confirmingEnd = false
    @Published var showLater = false
    @Published var showConnect = false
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
    var body: some View {
        JellyFace(mood: .calm).frame(width: 24, height: 21)
    }
}

struct GoalsBarView: View {
    @ObservedObject var store: Store
    @ObservedObject var ui: BarUI
    @ObservedObject var feeds: Feeds
    let actions: BarActions
    @State private var canvasURLField = ""
    @State private var canvasTokenField = ""
    @State private var edTokenField = ""

    @State private var goalText = ""
    @State private var minutes = 60
    @State private var newKeyword = ""
    @State private var phrase = ""
    @State private var phraseError = false
    @State private var newTask = ""
    @State private var dragging: UUID?
    @State private var editingID: UUID?
    @FocusState private var editFocused: Bool

    static let quitPhrase = "i am choosing to stop"

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if ui.expanded {
                pill
                card
            } else {
                blobButton
            }
        }
        .padding(8)
        .frame(width: ui.expanded ? 450 : nil)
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
                JellyFace(mood: s == nil ? .sleepy : (s!.isTimeUp ? .happy : .calm))
                    .frame(width: s == nil ? 38 : 28, height: s == nil ? 34 : 25)
            }
            .frame(width: 46, height: 46)
            if let s {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text(Self.clock(s, now: ctx.date))
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(s.isTimeUp ? Color.pink : Color.secondary)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { ui.expanded = true }
        .modifier(MovesWindow(ui: ui))
        .help(s.map { "Locked in: \($0.goal)" } ?? "Click to lock in")
    }

    static func fractionLeft(_ s: Session, now: Date) -> CGFloat {
        guard let end = s.end else { return 1 }
        let total = end.timeIntervalSince(s.start)
        guard total > 0 else { return 0 }
        return CGFloat(max(0, min(1, end.timeIntervalSince(now) / total)))
    }

    // MARK: collapsed pill
    private var pill: some View {
        HStack(spacing: 10) {
            MiniBlob()
            Text(store.state.session.map { "Locked in: \($0.goal)" } ?? "Not locked in · click to start")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .lineLimit(1)
            Spacer(minLength: 8)
            if let s = store.state.session {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Label(Self.clock(s, now: ctx.date), systemImage: "clock")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(s.end.map { ctx.date >= $0 } == true ? Color.pink : Color.secondary)
                }
            }
            Image(systemName: ui.expanded ? "chevron.up" : "chevron.down")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Button { NSApp.terminate(nil) } label: {
                Image(systemName: "power").font(.system(size: 9, weight: .semibold))
            }
            .buttonStyle(.plain).foregroundStyle(.tertiary).help("Quit Blobby")
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Capsule().fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(Capsule().stroke(Color.primary.opacity(0.12), lineWidth: 0.5))
        .contentShape(Capsule())
        .onTapGesture { ui.expanded.toggle() }
        .modifier(MovesWindow(ui: ui))
    }

    static func clock(_ s: Session, now: Date) -> String {
        func fmt(_ t: TimeInterval) -> String {
            let t = Int(t), h = t / 3600, m = (t % 3600) / 60, sec = t % 60
            return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%02d:%02d", m, sec)
        }
        if let end = s.end {
            let left = end.timeIntervalSince(now)
            return left <= 0 ? "time's up" : fmt(left)
        }
        return "+" + fmt(now.timeIntervalSince(s.start))
    }

    // MARK: expanded card
    private var card: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let hint = store.automationHint {
                Label(hint, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let s = store.state.session {
                // re-render every second so "Time's up! Keep going?" shows the moment the timer hits zero
                TimelineView(.periodic(from: .now, by: 1)) { _ in sessionSection(s) }
            } else {
                startSection
            }
            Divider()
            todaySection
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.12), lineWidth: 0.5))
    }

    private var startSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What are you locking in on?").font(.system(size: 14, weight: .semibold, design: .rounded))
            HStack {
                TextField("exam, homework, interview prep…", text: $goalText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(startFromField)
                Picker("", selection: $minutes) {
                    ForEach(Array(stride(from: 10, through: 120, by: 10)), id: \.self) { m in
                        Text("\(m) min").tag(m)
                    }
                    Text("No timer").tag(0)
                }
                .labelsHidden().frame(width: 96)
                Button("Lock in", action: startFromField)
                    .disabled(goalText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            let kws = Keywords.extract(goalText)
            if !kws.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Text("Allows tabs, emails and files mentioning").font(.caption).foregroundStyle(.secondary)
                    FlowLayout { ForEach(kws, id: \.self) { Chip(text: $0) } }
                }
            }
        }
    }

    private func startFromField() {
        let g = goalText.trimmingCharacters(in: .whitespaces)
        guard !g.isEmpty else { return }
        if let typed = Commands.parseLockIn("lock in on " + g), typed.end != nil {
            actions.start(typed.goal, typed.end)   // "essay for 90m" / "essay until 6pm"
        } else {
            actions.start(g, minutes > 0 ? Date().addingTimeInterval(Double(minutes) * 60) : nil)
        }
        goalText = ""
    }

    private func isEarly(_ s: Session) -> Bool {
        if let end = s.end { return Date() < end }
        return Date().timeIntervalSince(s.start) < 25 * 60
    }

    private func sessionSection(_ s: Session) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if s.isTimeUp {
                HStack {
                    Text("Time's up! Keep going?").font(.system(size: 14, weight: .semibold, design: .rounded))
                    Spacer()
                    Button("+15 min") { actions.extend(15) }
                    Button("+30 min") { actions.extend(30) }
                    Button("I'm done") { actions.end() }.buttonStyle(.borderedProminent).tint(.pink)
                }
            }
            Text("Allowed when the tab, email or file mentions").font(.caption).foregroundStyle(.secondary)
            FlowLayout {
                ForEach(s.keywords, id: \.self) { k in Chip(text: k, onRemove: { store.removeKeyword(k) }) }
                TextField("+ add word", text: $newKeyword)
                    .textFieldStyle(.plain).font(.caption).frame(width: 80)
                    .onSubmit { store.addKeyword(newKeyword); newKeyword = "" }
            }
            if !s.approvedHosts.isEmpty {
                Text("You okayed: " + s.approvedHosts.joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text("Blob stepped in \(s.stats.interventions)×").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if ui.confirmingEnd {
                    TextField("type “\(Self.quitPhrase)”", text: $phrase)
                        .textFieldStyle(.roundedBorder).frame(width: 190)
                        .onSubmit(tryEnd)
                        .onChange(of: phrase) { phraseError = false }
                    Button("Cancel") { ui.confirmingEnd = false; phrase = "" }
                } else if !s.isTimeUp {
                    Button("End session") {
                        if isEarly(s) { ui.confirmingEnd = true } else { actions.end() }
                    }
                }
            }
            if !store.state.later.isEmpty { laterSection }
            if ui.confirmingEnd {
                Text(phraseError ? "Type it exactly to quit early." : "Ending early? Type the phrase so it's on purpose.")
                    .font(.caption).foregroundStyle(phraseError ? Color.red : Color.secondary)
            }
        }
    }

    private func tryEnd() {
        if phrase.lowercased().trimmingCharacters(in: .whitespaces) == Self.quitPhrase {
            ui.confirmingEnd = false; phrase = ""; actions.end()
        } else { phraseError = true }
    }

    private var laterSection: some View {
        DisclosureGroup("Closed for later (\(store.state.later.count)) · clears when you're done", isExpanded: $ui.showLater) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(store.state.later.prefix(12)) { item in
                    Button(item.title) { if let u = URL(string: item.url) { NSWorkspace.shared.open(u) } }
                        .buttonStyle(.link).lineLimit(1).font(.caption)
                }
            }
            .padding(.top, 4)
        }
        .font(.caption)
    }

    // MARK: Canvas + Ed suggestions (light rows under Today)
    private func open(_ s: Suggestion) { if let u = s.url { NSWorkspace.shared.open(u) } }

    static func dueLabel(_ s: Suggestion, now: Date = Date()) -> String {
        guard let d = s.date else { return "" }
        if s.overdue || d < now { return "overdue" }
        let cal = Calendar.current
        let time = d.formatted(date: .omitted, time: .shortened)
        if cal.isDateInToday(d) { return "due today \(time)" }
        if cal.isDateInTomorrow(d) { return "due tomorrow" }
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: d)).day ?? 0
        return days < 7 ? "due \(d.formatted(.dateTime.weekday(.abbreviated)))" : "due in \(days)d"
    }

    @ViewBuilder private var suggestionsBlock: some View {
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

    /// A suggested assignment, in light text. ＋ adds it, 🕒 hides it until the day before it's due.
    private func ghostRow(_ s: Suggestion) -> some View {
        HStack(spacing: 8) {
            Button { store.addTask(s.todayText) } label: { Image(systemName: "plus.circle").font(.system(size: 13)) }
                .buttonStyle(.plain).foregroundStyle(.tertiary).help("Add to Today")
            Text(s.todayText).lineLimit(1).foregroundStyle(.tertiary)
                .onTapGesture { store.addTask(s.todayText) }
            Text(Self.dueLabel(s)).font(.caption2)
                .foregroundStyle(s.overdue ? AnyShapeStyle(Color.red.opacity(0.6)) : AnyShapeStyle(.tertiary))
            Spacer(minLength: 4)
            Button { feeds.snooze(s) } label: { Image(systemName: "clock").font(.system(size: 10)) }
                .buttonStyle(.plain).foregroundStyle(.tertiary).help(Feeds.snoozeHelp(s))
            Button { open(s) } label: { Image(systemName: "arrow.up.right").font(.system(size: 10)) }
                .buttonStyle(.plain).foregroundStyle(.tertiary).help("Open in \(s.source)")
            Button { feeds.dismiss(s) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) }
                .buttonStyle(.plain).foregroundStyle(.tertiary).help("Don't suggest this")
        }
        .font(.system(size: 13))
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
            Text("Get what's due from Canvas and new announcements from Ed. Tokens are saved in your Mac's Keychain.")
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

    /// A drop outside the list never calls performDrop, so watch for the mouse coming up and un-fade the row.
    private func clearDragWhenMouseUp() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            if NSEvent.pressedMouseButtons == 0 { dragging = nil } else { clearDragWhenMouseUp() }
        }
    }

    private func finishEditing(_ t: TaskItem) {
        guard editingID == t.id else { return }
        editingID = nil
        if let cur = store.state.tasks.first(where: { $0.id == t.id }),
           cur.text.trimmingCharacters(in: .whitespaces).isEmpty { store.removeTask(t.id) }
    }

    private var todaySection: some View {
        let open = store.state.tasks.filter { !$0.done }
        let done = store.state.tasks.filter { $0.done }
        let ordered = open + done                       // finished stuff sinks to the bottom
        let limit = 5
        let shown = ui.notesExpanded ? ordered : Array(ordered.prefix(limit))
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Today").font(.system(size: 14, weight: .semibold, design: .rounded))
                if !ordered.isEmpty {
                    Text("\(done.count)/\(ordered.count) done").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if !done.isEmpty {
                    Button("Clear done") { store.clearDone() }.buttonStyle(.link).font(.caption)
                }
                if feeds.anyConnected {
                    Button { ui.showConnect.toggle() } label: { Image(systemName: "gearshape").font(.system(size: 11)) }
                        .buttonStyle(.plain).foregroundStyle(.tertiary).help("Canvas and Ed settings")
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                ForEach(shown) { t in
                    HStack(alignment: .top, spacing: 8) {
                        // plain tap target (not a Button) so a drag can start here too
                        Image(systemName: t.done ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 14))
                            .foregroundStyle(t.done ? Palette.stroke : Color.secondary)
                            .contentShape(Rectangle())
                            .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { store.toggle(t.id) } }
                        if editingID == t.id && !t.done {
                            // only an edit box while editing; clearing the text removes the item
                            TextField("", text: Binding(get: { t.text }, set: { store.renameTask(t.id, $0) }), axis: .vertical)
                                .textFieldStyle(.plain)
                                .focused($editFocused)
                                .onAppear { editFocused = true }
                                .onSubmit { finishEditing(t) }
                                .onChange(of: editFocused) { if !editFocused { finishEditing(t) } }
                        } else {
                            // plain text: drag it to reorder, click it to edit
                            Text(t.text)
                                .strikethrough(t.done)
                                .foregroundStyle(t.done ? .secondary : .primary)
                                .fixedSize(horizontal: false, vertical: true)
                                .contentShape(Rectangle())
                                .onTapGesture { if !t.done { editingID = t.id } }
                        }
                        Spacer(minLength: 4)
                        Button { store.removeTask(t.id) } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                        }
                        .buttonStyle(.plain).foregroundStyle(.tertiary)
                    }
                    .font(.system(size: 13))
                    .contentShape(Rectangle())
                    // drag the row itself to reorder
                    .onDrag {
                        dragging = t.id
                        clearDragWhenMouseUp()
                        return NSItemProvider(object: t.id.uuidString as NSString)
                    }
                    .opacity(dragging == t.id ? 0.4 : 1)
                    .onDrop(of: [UTType.text], delegate: TaskDropDelegate(target: t.id, store: store, dragging: $dragging))
                }
                if ordered.count > limit {
                    Button(ui.notesExpanded ? "Show less" : "+\(ordered.count - limit) more") { ui.notesExpanded.toggle() }
                        .buttonStyle(.link).font(.caption)
                }
                HStack(spacing: 8) {
                    Image(systemName: "plus").font(.system(size: 12)).foregroundStyle(.tertiary)
                    TextField("Add something for today", text: $newTask)
                        .textFieldStyle(.plain).font(.system(size: 13))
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
        }
    }
}

/// Drag this view to move the bar around (the rest of the bar stays free for row dragging).
struct MovesWindow: ViewModifier {
    let ui: BarUI
    @State private var start: NSPoint?
    @State private var origin: NSPoint?
    func body(content: Content) -> some View {
        content.simultaneousGesture(
            DragGesture(minimumDistance: 3)
                .onChanged { _ in
                    guard let w = ui.window else { return }
                    let m = NSEvent.mouseLocation
                    if start == nil { start = m; origin = w.frame.origin }
                    guard let start, let origin else { return }
                    w.setFrameOrigin(NSPoint(x: origin.x + m.x - start.x, y: origin.y + m.y - start.y))
                }
                .onEnded { _ in start = nil; origin = nil }
        )
    }
}

/// Live reorder while dragging a Today item over another one.
struct TaskDropDelegate: DropDelegate {
    let target: UUID
    let store: Store
    @Binding var dragging: UUID?

    func dropEntered(info: DropInfo) {
        guard let d = dragging, d != target else { return }
        MainActor.assumeIsolated {
            withAnimation(.easeInOut(duration: 0.15)) { store.moveTask(d, onto: target) }
        }
    }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { dragging = nil; return true }
    func dropExited(info: DropInfo) {}
}

final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }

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

    init(store: Store, feeds: Feeds, actions: BarActions) {
        panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 496, height: 56), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = false   // only the pill/blob moves it (MovesWindow), so rows can be dragged
        panel.hidesOnDeactivate = false
        host = ClickThroughHost(rootView: GoalsBarView(store: store, ui: ui, feeds: feeds, actions: actions))
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        ui.window = panel

        store.objectWillChange.map { _ in () }
            .merge(with: ui.objectWillChange.map { _ in () })
            .merge(with: feeds.objectWillChange.map { _ in () })
            .debounce(for: .milliseconds(40), scheduler: RunLoop.main)
            .sink { [weak self] in self?.resize() }
            .store(in: &bag)
        resize()
        placeRight()
    }

    /// Docked to the right edge, just under the menu bar.
    func placeRight() {
        let v = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let f = panel.frame
        panel.setFrameOrigin(NSPoint(x: v.maxX - f.width - 4, y: v.maxY - f.height - 4))
    }

    func resize() {
        let fit = host.fittingSize
        var f = panel.frame
        if ProcessInfo.processInfo.environment["BLOBBY_DEBUG"] != nil { NSLog("bar fit=\(fit) frame=\(f) visible=\(panel.isVisible)") }
        guard abs(f.height - fit.height) > 0.5 || abs(f.width - fit.width) > 0.5 else { return }
        let top = f.maxY, right = f.maxX
        f.size = fit
        f.origin.y = top - fit.height
        f.origin.x = right - fit.width
        panel.setFrame(f, display: true)
        host.frame = NSRect(origin: .zero, size: fit)
    }

    func show() { panel.orderFrontRegardless() }
    func toggle() { panel.isVisible ? panel.orderOut(nil) : show() }
    func expand() { ui.expanded = true; show(); panel.makeKey() }
}
