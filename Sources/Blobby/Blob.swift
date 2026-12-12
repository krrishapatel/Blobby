import AppKit
import SwiftUI

enum Mood { case calm, curious, mad, grumpy, happy, tapping, sleepy }

enum Theme: String, CaseIterable {
    case pink, lavender
    var title: String { self == .pink ? "Pink" : "Lavender" }
}

/// Remembers the theme and tells every view to redraw when it changes.
@MainActor
final class ThemeStore: ObservableObject {
    static let shared = ThemeStore()
    @Published var theme: Theme {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: "theme") }
    }
    private init() { theme = Theme(rawValue: UserDefaults.standard.string(forKey: "theme") ?? "") ?? .pink }
    func toggle() { theme = theme == .pink ? .lavender : .pink }
}

/// Every blob/bar color, in pink or lavender.
enum Palette {
    private static var lav: Bool { MainActor.assumeIsolated { ThemeStore.shared.theme == .lavender } }
    static var fill: Color   { Color(hex: lav ? 0xD9D2F7 : 0xF4C0D1) }
    static var angry: Color  { Color(hex: lav ? 0xC6BBF1 : 0xF5A9BE) }
    static var stroke: Color { Color(hex: lav ? 0xA99BE6 : 0xED93B1) }
    static var shine: Color  { Color(hex: lav ? 0xF1EEFD : 0xFBEAF0) }
    /// Only for drawing the app icon: a lighter body so the blob stands out on a deeper tile.
    nonisolated(unsafe) static var iconBody: Color?
    nonisolated(unsafe) static var iconStroke: Color?
    static var ink: Color    { Color(hex: lav ? 0x2E2560 : 0x4B1528) }
    static var nsStroke: NSColor {
        lav ? NSColor(red: 0xA9 / 255, green: 0x9B / 255, blue: 0xE6 / 255, alpha: 1)
            : NSColor(red: 0xED / 255, green: 0x93 / 255, blue: 0xB1 / 255, alpha: 1)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

@MainActor
final class BlobModel: ObservableObject {
    @Published var accessory: String?
    @Published var visible = false   // wobble animation only runs while the blob is on screen
    @Published var mood: Mood = .calm
    @Published var bubble: String?
    @Published var walking = false
    @Published var tabLabel: String?
    @Published var tossing = false
}

/// The jelly silhouette, drawn in a 100×88 box.
struct JellyShape: Shape {
    func path(in r: CGRect) -> Path {
        let sx = r.width / 100, sy = r.height / 88
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * sx, y: r.minY + y * sy) }
        var path = Path()
        path.move(to: p(50, 8))
        path.addCurve(to: p(92, 58), control1: p(78, 8), control2: p(92, 34))
        path.addCurve(to: p(50, 84), control1: p(92, 78), control2: p(74, 84))
        path.addCurve(to: p(8, 58), control1: p(26, 84), control2: p(8, 78))
        path.addCurve(to: p(50, 8), control1: p(8, 34), control2: p(22, 8))
        path.closeSubpath()
        return path
    }
}

struct JellyFace: View {
    @ObservedObject private var themeStore = ThemeStore.shared   // redraw when the theme flips
    var mood: Mood
    var body: some View {
        Canvas { ctx, size in
            let sx = size.width / 100, sy = size.height / 88
            func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * sx, y: y * sy) }
            func oval(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: (x - rx) * sx, y: (y - ry) * sy, width: 2 * rx * sx, height: 2 * ry * sy))
            }
            let ink = GraphicsContext.Shading.color(Palette.ink)
            func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) { ctx.fill(oval(x, y, r, r), with: ink) }
            func line(_ a: CGPoint, _ b: CGPoint, _ w: CGFloat = 2.5) {
                var p = Path(); p.move(to: a); p.addLine(to: b)
                ctx.stroke(p, with: ink, style: StrokeStyle(lineWidth: w, lineCap: .round))
            }
            func curve(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint, _ w: CGFloat = 2.5) {
                var p = Path(); p.move(to: a); p.addQuadCurve(to: b, control: c)
                ctx.stroke(p, with: ink, style: StrokeStyle(lineWidth: w, lineCap: .round))
            }
            func cheeks() {
                ctx.fill(oval(28, 61, 4.5, 3.5), with: .color(Palette.iconStroke ?? Palette.stroke))
                ctx.fill(oval(72, 61, 4.5, 3.5), with: .color(Palette.iconStroke ?? Palette.stroke))
            }

            let body = JellyShape().path(in: CGRect(origin: .zero, size: size))
            ctx.fill(body, with: .color(mood == .grumpy ? Palette.angry : (Palette.iconBody ?? Palette.fill)))
            ctx.stroke(body, with: .color(Palette.iconStroke ?? Palette.stroke), lineWidth: 2)
            ctx.fill(oval(34, 26, 8, 5), with: .color(Palette.shine))

            switch mood {
            case .calm:
                dot(38, 50, 4); dot(62, 50, 4)
                curve(P(44, 60), P(50, 66), P(56, 60)); cheeks()
            case .curious: // side-eye
                dot(42, 50, 4.5); dot(66, 50, 4.5)
                line(P(35, 41), P(46, 39)); line(P(58, 39), P(69, 42))
                line(P(46, 63), P(55, 62))
            case .mad:
                line(P(32, 45), P(44, 50), 3); line(P(68, 45), P(56, 50), 3)
                dot(39, 55, 3); dot(61, 55, 3)
                line(P(43, 66), P(57, 66))
            case .grumpy:
                line(P(31, 44), P(44, 50), 3.5); line(P(69, 44), P(56, 50), 3.5)
                dot(39, 55, 3); dot(61, 55, 3)
                curve(P(42, 69), P(50, 62), P(58, 69))
            case .happy:
                curve(P(32, 52), P(38, 43), P(44, 52)); curve(P(56, 52), P(62, 43), P(68, 52))
                var m = Path(); m.move(to: P(42, 60)); m.addQuadCurve(to: P(58, 60), control: P(50, 74)); m.closeSubpath()
                ctx.fill(m, with: ink); cheeks()
            case .sleepy:
                curve(P(32, 50), P(38, 55), P(44, 50)); curve(P(56, 50), P(62, 55), P(68, 50))
                line(P(47, 64), P(53, 64)); cheeks()
            case .tapping:
                ctx.stroke(oval(38, 48, 6, 6), with: ink, lineWidth: 2); ctx.stroke(oval(62, 48, 6, 6), with: ink, lineWidth: 2)
                dot(38, 49, 2.5); dot(62, 49, 2.5)
                ctx.stroke(oval(50, 65, 3.5, 4), with: ink, lineWidth: 2.2)
            }
        }
    }
}

/// The jelly plus whatever it's earned (a bow, flower, cap or crown icon), perched on its head.
struct BlobArt: View {
    var mood: Mood
    var accessory: String?
    @ObservedObject private var themeStore = ThemeStore.shared   // redraw when the theme flips
    var body: some View {
        GeometryReader { g in
            JellyFace(mood: mood)
                .overlay(alignment: .top) {
                    if let accessory {
                        Icons.look(accessory, size: g.size.height * 0.36)
                            .animation(nil, value: themeStore.theme)   // switch colors with the body, not 0.35s behind it
                            .rotationEffect(.degrees(14))
                            .offset(x: g.size.width * 0.16, y: -g.size.height * 0.26)
                    }
                }
        }
    }
}

struct TabChip: View {
    @ObservedObject private var themeStore = ThemeStore.shared   // redraw when the theme flips
    var label: String
    var body: some View {
        HStack(spacing: 4) {
            Text(label).lineLimit(1)
            Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
        }
        .font(.system(size: 10, weight: .medium, design: .rounded))
        .foregroundColor(Palette.ink)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.stroke, lineWidth: 1))
        .frame(maxWidth: 140)
    }
}

struct BlobView: View {
    @ObservedObject var model: BlobModel
    @ObservedObject private var themeStore = ThemeStore.shared
    var onTap: () -> Void
    var onDrag: (Bool) -> Void = { _ in }   // true while dragging, false when let go

    var body: some View {
        // crossfade the old and new colors when the theme flips
        ZStack {
            themed.id(themeStore.theme).transition(.opacity)
        }
        .animation(.easeInOut(duration: 0.35), value: themeStore.theme)
    }

    private var themed: some View {
        VStack(spacing: 1) {
            Spacer(minLength: 0)
            if let b = model.bubble {
                Icons.text(b)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundColor(Palette.ink)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 11).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.white))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Palette.stroke, lineWidth: 1.5))
                    .frame(maxWidth: 210)
                    .transition(.scale(scale: 0.6, anchor: .bottom).combined(with: .opacity))
            }
            ZStack(alignment: .top) {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !model.visible)) { tl in
                    let t = tl.date.timeIntervalSinceReferenceDate
                    let speed: Double = model.walking ? 13 : (model.mood == .tapping ? 9 : 3)
                    let amp: Double = model.walking ? 0.09 : (model.mood == .tapping ? 0.07 : 0.04)
                    let s = sin(t * speed)
                    BlobArt(mood: model.mood, accessory: model.accessory)
                        .frame(width: 40, height: 35)
                        .scaleEffect(x: 1 + amp * s, y: 1 - amp * s, anchor: .bottom)
                        .offset(y: model.walking ? -abs(s) * 4 : 0)
                }
                if let label = model.tabLabel {
                    TabChip(label: label)
                        .offset(x: model.tossing ? 150 : 0, y: model.tossing ? -140 : -14)
                        .rotationEffect(.degrees(model.tossing ? 70 : -6))
                        .opacity(model.tossing ? 0 : 1)
                }
            }
            .frame(height: 40, alignment: .bottom)
        }
        .frame(width: BlobController.size.width, height: BlobController.size.height, alignment: .bottom)
        .contentShape(Rectangle())
        .onTapGesture { onTap() }
        .gesture(DragGesture(minimumDistance: 3).onChanged { _ in onDrag(true) }.onEnded { _ in onDrag(false) })
        .animation(.spring(response: 0.35, dampingFraction: 0.6), value: model.bubble)
        .animation(.spring(response: 0.3, dampingFraction: 0.5), value: model.tabLabel)
    }
}

/// A panel macOS doesn't push away from the menu bar or screen edges.
final class FreePanel: NSPanel {
    /// Only the blob itself (bottom-middle of this window) has to stay on screen. The rest of the window is
    /// empty room for speech bubbles, so it's allowed to hang off the edge.
    override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect {
        let blob = NSPoint(x: r.midX, y: r.minY + 25)
        guard let f = (NSScreen.screens.first { NSPointInRect(blob, $0.frame) } ?? NSScreen.main)?.frame else { return r }
        var o = r.origin
        o.x = min(max(o.x, f.minX - r.width / 2 + 26), f.maxX - r.width / 2 - 26)
        o.y = min(max(o.y, f.minY), f.maxY - 50)
        return NSRect(origin: o, size: r.size)
    }
}

/// Keeps a window fully on its screen (menu bar area included, but never off the edge).
enum ScreenClamp {
    static func clamp(_ r: NSRect) -> NSRect {
        let mid = NSPoint(x: r.midX, y: r.midY)
        guard let f = (NSScreen.screens.first { NSPointInRect(mid, $0.frame) } ?? NSScreen.main)?.frame else { return r }
        var o = r.origin
        o.x = min(max(o.x, f.minX), f.maxX - r.width)
        o.y = min(max(o.y, f.minY), f.maxY - r.height)
        return NSRect(origin: o, size: r.size)
    }
}

final class ClickThroughHost<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Owns the floating, transparent window the blob lives in, and moves it around the screen.
@MainActor
final class BlobController {
    enum Mode { case hidden, home, peeking, talking, busy }
    static let size = NSSize(width: 240, height: 210)

    let model = BlobModel()
    var onTap: (() -> Void)?
    /// You clicked somewhere else while a skippable bubble was up (you saw it, you're busy).
    var onClickAway: (() -> Void)?
    /// Set by whoever shows a bubble that's fine to wave away (water, nudges, chatter). Warnings leave it off.
    var dismissOnClickAway = false
    private var shownAt = Date()
    private var clickAwayMonitor: Any?
    private(set) var mode: Mode = .hidden
    private let panel: NSPanel
    private var gen = 0
    private var size: NSSize { Self.size }

    init() {
        panel = FreePanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        let host = ClickThroughHost(rootView: BlobView(model: model, onTap: { [weak self] in self?.onTap?() },
                                                       onDrag: { [weak self] active in self?.dragged(active) }))
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: Self.size)
        panel.contentView = host
        startHoverWatch()
        // clicks in other apps only (clicks on the blob itself are ours, so they don't count)
        clickAwayMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.dismissOnClickAway, self.mode == .peeking || self.mode == .talking,
                      Date().timeIntervalSince(self.shownAt) > 2 else { return }
                self.dismissOnClickAway = false
                self.onClickAway?()
            }
        }
    }

    var isPeeking: Bool { mode == .peeking }

    private var screen: NSScreen {
        let m = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(m, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
    }
    private var defaultHome: NSPoint { let v = screen.visibleFrame; return NSPoint(x: v.maxX - size.width + 70, y: v.minY + 4) }
    /// Where you dragged it (remembered), or the bottom-right corner.
    private var home: NSPoint { customHome ?? defaultHome }
    private var peekSpot: NSPoint {
        if let c = customHome { return c }
        let v = screen.visibleFrame; return NSPoint(x: v.maxX - size.width + 10, y: v.minY + 2)
    }
    /// Where you dragged it. Resets when Blobby restarts (back to the corner).
    private var dragHome: NSPoint?
    private var customHome: NSPoint? {
        guard let p = dragHome else { return nil }
        let blobPoint = NSPoint(x: p.x + size.width / 2, y: p.y + 20)
        return NSScreen.screens.contains { NSPointInRect(blobPoint, $0.frame) } ? p : nil
    }

    // MARK: dragging the blob around
    private var dragStart: (mouse: NSPoint, origin: NSPoint)?
    private var hoverTimer: Timer?

    private func dragged(_ active: Bool) {
        guard mode == .home || mode == .hidden || dragStart != nil else { return }
        let m = NSEvent.mouseLocation
        if active {
            if dragStart == nil { dragStart = (m, panel.frame.origin); model.walking = true }
            if let s = dragStart {
                // keep the blob itself on screen (its window has empty space above it for speech bubbles)
                var o = NSPoint(x: s.origin.x + m.x - s.mouse.x, y: s.origin.y + m.y - s.mouse.y)
                if let f = (NSScreen.screens.first { NSPointInRect(NSEvent.mouseLocation, $0.frame) } ?? NSScreen.main)?.frame {
                    o.x = min(max(o.x, f.minX - size.width / 2 + 26), f.maxX - size.width / 2 - 26)
                    o.y = min(max(o.y, f.minY), f.maxY - 50)
                }
                panel.setFrameOrigin(o)
            }
        } else {
            dragStart = nil
            model.walking = false
            dragHome = panel.frame.origin
        }
    }

    /// While it's just sitting there, only the blob itself takes clicks; the rest of its window lets clicks through.
    private func startHoverWatch() {
        hoverTimer?.invalidate()
        hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.mode == .home else { return }
                if self.dragStart != nil { self.panel.ignoresMouseEvents = false; return }
                let f = self.panel.frame
                let blobRect = NSRect(x: f.midX - 26, y: f.minY, width: 52, height: 50)
                self.panel.ignoresMouseEvents = !blobRect.contains(NSEvent.mouseLocation)
            }
        }
    }
    private var center: NSPoint { let v = screen.visibleFrame; return NSPoint(x: v.midX - size.width / 2, y: v.midY - size.height / 2) }
    private var topCenter: NSPoint { let v = screen.visibleFrame; return NSPoint(x: v.midX - size.width / 2, y: v.maxY - size.height - 60) }

    private func ensureVisible() {
        model.visible = true
        if !panel.isVisible {
            panel.setFrameOrigin(NSPoint(x: home.x, y: home.y - 100))
            panel.orderFrontRegardless()
        }
    }

    private func after(_ secs: Double, _ block: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + secs) { MainActor.assumeIsolated { block() } }
    }

    private func move(to p: NSPoint, done: (@MainActor () -> Void)? = nil) {
        let cur = panel.frame.origin
        let dist = hypot(p.x - cur.x, p.y - cur.y)
        guard dist > 2 else { done?(); return }
        model.walking = true
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = max(0.35, min(1.8, Double(dist) / 650))
            c.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(NSRect(origin: p, size: size), display: true)
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                self?.model.walking = false
                done?()
            }
        })
    }

    private func set(_ mood: Mood, _ bubble: String?, clickable: Bool, mode: Mode) {
        gen += 1
        ensureVisible()
        dismissOnClickAway = false
        shownAt = Date()
        self.mode = mode
        model.mood = mood
        model.bubble = bubble
        model.tabLabel = nil
        model.tossing = false
        panel.ignoresMouseEvents = !clickable
    }

    /// Off (default): during a lock-in the blob stays out of sight and only pops up when it has something to say.
    /// On: it sits in the corner the whole time. Toggle from the menu bar icon.
    static var staysInCorner: Bool {
        get { UserDefaults.standard.bool(forKey: "blobStaysInCorner") }
        set { UserDefaults.standard.set(newValue, forKey: "blobStaysInCorner") }
    }

    func showHome() {
        ensureVisible()
        if mode == .hidden { mode = .home }   // goHome() skips a hidden blob, which left it stuck below the screen
        if Self.staysInCorner { goHome() } else { say(.happy, "locked in 💪 I'll pop up if you drift", for: 2.5) }
    }

    func hide() { gen += 1; mode = .hidden; model.visible = false; panel.orderOut(nil) }

    func goHome() {
        guard mode != .hidden else { return }
        if !Self.staysInCorner { tuckAway(); return }
        set(.calm, nil, clickable: false, mode: .home)
        move(to: home)
    }

    /// Slides down out of sight from its corner, then hides.
    private func tuckAway() {
        set(.calm, nil, clickable: false, mode: .home)
        let g = gen
        move(to: NSPoint(x: home.x, y: home.y - size.height - 40)) { [weak self] in
            guard let self, self.gen == g else { return }
            self.hide()
        }
    }

    /// Pops up from the corner with a question/warning.
    func peek(_ mood: Mood, _ text: String, clickable: Bool) {
        set(mood, text, clickable: clickable, mode: .peeking)
        move(to: peekSpot)
    }

    /// Says something for a bit, then goes back to its corner.
    func say(_ mood: Mood, _ text: String, for secs: Double) {
        set(mood, text, clickable: false, mode: .talking)
        dismissOnClickAway = true
        let g = gen
        move(to: peekSpot)
        after(secs) { if self.gen == g { self.goHome() } }
    }

    func sitCenter(_ mood: Mood, _ text: String, for secs: Double) {
        set(mood, text, clickable: false, mode: .talking)
        dismissOnClickAway = true
        let g = gen
        move(to: center)
        after(secs) { if self.gen == g { self.goHome() } }
    }

    /// Not locked in, but been scrolling a while: pops up, tappable, then leaves on its own.
    func nudge(_ text: String, for secs: Double = 15) {
        set(.curious, text, clickable: true, mode: .peeking)
        dismissOnClickAway = true
        let g = gen
        move(to: peekSpot)
        after(secs) { if self.gen == g { self.hide() } }
    }

    /// Idle check: walks to the middle and taps on the glass until you move.
    func tapGlass(_ text: String) {
        set(.tapping, text, clickable: false, mode: .talking)
        move(to: center)
    }

    /// Happy bounce near the top of the screen. Tappable (e.g. to open the bar).
    func cheer(_ text: String, hold: Double?, then: (@MainActor () -> Void)? = nil) {
        set(.happy, text, clickable: true, mode: .talking)
        dismissOnClickAway = true
        let g = gen
        move(to: topCenter)
        if let hold { after(hold) { if self.gen == g { if let then { then() } else { self.goHome() } } } }
    }

    /// Walks to `target` (top of the offending window), grabs the tab, tosses it.
    func grab(at target: NSPoint?, label: String, perform: @escaping @MainActor () -> Void, done: @escaping @MainActor () -> Void) {
        set(.mad, nil, clickable: false, mode: .busy)
        var dest = target.map { NSPoint(x: $0.x - size.width / 2, y: $0.y - 100) } ?? center
        let f = (NSScreen.screens.first { NSPointInRect(target ?? .zero, $0.frame) } ?? screen).frame
        dest.x = min(max(dest.x, f.minX), f.maxX - size.width)
        dest.y = min(max(dest.y, f.minY), f.maxY - size.height)
        move(to: dest) {
            self.model.tabLabel = label
            self.after(0.5) {
                perform()
                self.model.mood = .happy
                withAnimation(.easeIn(duration: 0.55)) { self.model.tossing = true }
                self.after(0.75) {
                    self.model.tabLabel = nil
                    self.model.tossing = false
                    done()
                }
            }
        }
    }
}
