import AppKit
import Carbon
import ServiceManagement
import CoreAudio

/// "On a call?" = the microphone is being used by something (FaceTime, Discord, Zoom, Meet…).
enum CallDetect {
    static func micInUse() -> Bool {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device) == noErr else { return false }
        var running: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        addr.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &running) == noErr else { return false }
        return running != 0
    }

    /// Video-call apps. Mic on + one of these open = in a meeting (Discord etc. don't count).
    static let callApps = ["com.apple.FaceTime", "us.zoom.xos", "com.microsoft.teams2", "com.microsoft.teams",
                           "Cisco-Systems.Spark", "com.webex.meetingmanager", "com.cisco.webexmeetingsapp"]
    static func callAppOpen() -> Bool {
        NSWorkspace.shared.runningApplications.contains { callApps.contains($0.bundleIdentifier ?? "") }
    }
}

/// Start Blobby when you log in.
enum LoginItem {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("Blobby login item: \(error.localizedDescription)")
        }
    }

    /// Turn it on the first time Blobby runs; after that, respect whatever you chose in the menu.
    static func enableOnFirstRun() {
        let key = "didSetUpLoginItem"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        set(true)
    }
}

/// A system-wide shortcut (⌃⌥B). Carbon hot keys don't need Accessibility permission.
final class HotKey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private static var action: (() -> Void)?

    init(keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) {
        HotKey.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { HotKey.action?() }
            return noErr
        }, 1, &spec, nil, &handler)
        let id = EventHotKeyID(signature: OSType(0x424C_4259), id: 1) // "BLBY"
        RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &ref)
    }

    static func controlOptionB(_ action: @escaping () -> Void) -> HotKey {
        HotKey(keyCode: UInt32(kVK_ANSI_B), modifiers: UInt32(controlKey | optionKey), action: action)
    }
}

/// Turns a Focus mode on/off by running two Shortcuts you make once in the Shortcuts app.
/// If the Focus is set to "Share Across Devices", your iPhone goes quiet too.
enum FocusSync {
    static let onName = "Blobby Focus On"
    static let offName = "Blobby Focus Off"

    private static func run(_ args: [String], done: ((String) -> Void)? = nil) {
        DispatchQueue.global(qos: .utility).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            p.arguments = args
            let out = Pipe()
            p.standardOutput = out
            p.standardError = Pipe()
            do { try p.run() } catch { return }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let text = String(data: data, encoding: .utf8) ?? ""
            if let done { DispatchQueue.main.async { done(text) } }
        }
    }

    /// True if a Focus (like Do Not Disturb) is on right now: Control Center shows its icon in the menu bar.
    static func isOn() -> Bool {
        guard AXIsProcessTrusted(),
              let cc = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first else { return false }
        let app = AXUIElementCreateApplication(cc.processIdentifier)
        var bar: CFTypeRef?
        AXUIElementCopyAttributeValue(app, "AXExtrasMenuBar" as CFString, &bar)
        guard let bar else { return false }
        var kids: CFTypeRef?
        AXUIElementCopyAttributeValue(bar as! AXUIElement, kAXChildrenAttribute as CFString, &kids)
        return ((kids as? [AXUIElement]) ?? []).contains { k in
            var i: CFTypeRef?
            AXUIElementCopyAttributeValue(k, kAXIdentifierAttribute as CFString, &i)
            return (i as? String) == "com.apple.menuextra.focusmode"
        }
    }

    /// Blobby only turns Focus off if Blobby was the one that turned it on.
    private static var turnedOnByBlobby: Bool {
        get { UserDefaults.standard.bool(forKey: "focusByBlobby") }
        set { UserDefaults.standard.set(newValue, forKey: "focusByBlobby") }
    }

    /// Set after a coding assessment: Focus stays on until you turn it off yourself.
    nonisolated(unsafe) static var keepOn = false
    static func turnOn() {
        if !turnedOnByBlobby && isOn() { return }   // you already had it on: leave it yours
        turnedOnByBlobby = true
        run(["run", onName])
    }
    static func turnOff() {
        guard !keepOn, turnedOnByBlobby else { return }
        turnedOnByBlobby = false
        run(["run", offName])
    }

    /// Calls back with true if both shortcuts exist.
    static func checkInstalled(_ done: @escaping (Bool) -> Void) {
        run(["list"]) { list in
            let names = Set(list.components(separatedBy: .newlines))
            done(names.contains(onName) && names.contains(offName))
        }
    }
}
