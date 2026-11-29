import SwiftUI

/// The blob's emoji, swapped for drawn icons in the theme's color (pink or lavender).
enum Icons {
    /// emoji in a message → SF Symbol drawn in its place
    static let map: [String: String] = [
        "🙅": "hand.raised.fill",          // blocked
        "👋": "hand.wave.fill",            // closed it
        "👀": "eyes",                      // watching
        "📭": "envelope.fill",             // email
        "✋": "hand.raised.fill",          // jobs can wait
        "😤": "flame.fill",                // strikes / too many pauses
        "😵‍💫": "tornado",                  // tab hopping
        "🎵": "music.note", "🎶": "music.note",
        "🎧": "headphones",                // music budget
        "💪": "bolt.heart.fill",           // keep going
        "⏸": "pause.circle.fill", "⏸️": "pause.circle.fill",
        "📞": "video.fill",                // on a call
        "🎉": "party.popper.fill",         // halfway / time's up
        "💗": "heart.fill",                // sweet stuff
        "🫡": "hand.thumbsup.fill",        // ok this time
        "🌙": "moon.stars.fill",           // night
        "😴": "zzz",                       // bedtime
        "✨": "sparkles",                  // locked in
        "🫧": "bubbles.and.sparkles.fill", // deep breath
        "😌": "leaf.fill",                 // flex later
        "💧": "drop.fill",                 // water
        "🎀": "gift.fill", "🌸": "camera.macro", "🎓": "graduationcap.fill", "👑": "crown.fill",   // the blob's looks
    ]

    /// A deeper shade of the theme color, so icons read well on the white bubble.
    @MainActor static var deep: Color {
        ThemeStore.shared.theme == .lavender ? Color(red: 0.42, green: 0.34, blue: 0.80) : Color(red: 0.83, green: 0.33, blue: 0.49)
    }

    /// The message as Text, with each emoji drawn as its themed icon.
    @MainActor static func text(_ s: String) -> Text {
        var out = Text("")
        var run = ""
        for ch in s {
            if let name = map[String(ch)] {
                if !run.isEmpty { out = out + Text(run); run = "" }
                out = out + Text(Image(systemName: name)).foregroundColor(deep)
            } else {
                run.append(ch)
            }
        }
        if !run.isEmpty { out = out + Text(run) }
        return out
    }

    /// One of the blob's looks (hours locked in), drawn as an icon in the theme color.
    @MainActor static func look(_ accessory: String, size: CGFloat) -> some View {
        Group {
            if let name = map[accessory] {
                Image(systemName: name)
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(LinearGradient(colors: [Palette.stroke, deep], startPoint: .top, endPoint: .bottom))
            } else {
                Text(accessory).font(.system(size: size))
            }
        }
    }
}
