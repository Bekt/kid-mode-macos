import SwiftUI
import UniformTypeIdentifiers

// Pick a game; Kid Mode opens it and swallows exit shortcuts until it quits.
// Parent escape: hold Esc for 3 seconds.

// Esc, F3, F4, F11, Mission Control, Launchpad, Spotlight, Dictation, Focus
let blockedKeys: Set<Int64> = [53, 99, 118, 103, 160, 131, 177, 176, 178]
let systemDefined: UInt32 = 14
// Arrows, paging and F-keys carry the Fn flag even when Fn isn't held.
let fnFlagKeys: Set<Int64> = [123, 124, 125, 126, 115, 116, 117, 119, 121,
                              122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]

// Turns off "Swipe between full-screen applications", remembering the old
// values on disk so they can be restored even after a crash or forced shutdown.
enum Swipes {
    private static let savedKey = "savedSwipes"
    private static var settings: [(domain: CFString, key: CFString, host: CFString)] {
        var list: [(domain: CFString, key: CFString, host: CFString)] = []
        for fingers in ["Three", "Four"] {
            let key = "Trackpad\(fingers)FingerHorizSwipeGesture" as CFString
            for domain in ["com.apple.AppleMultitouchTrackpad",
                           "com.apple.driver.AppleBluetoothMultitouch.trackpad"] {
                list.append((domain as CFString, key, kCFPreferencesAnyHost))
            }
            list.append((kCFPreferencesAnyApplication,
                         "com.apple.trackpad.\(fingers.lowercased())FingerHorizSwipeGesture" as CFString,
                         kCFPreferencesCurrentHost))
        }
        return list
    }

    static func disable() {
        // Never overwrite saved originals with our own zeros.
        if UserDefaults.standard.array(forKey: savedKey) == nil {
            let old = settings.map {
                CFPreferencesCopyValue($0.key, $0.domain, kCFPreferencesCurrentUser, $0.host) as? Int ?? -1
            }
            UserDefaults.standard.set(old, forKey: savedKey)
            UserDefaults.standard.synchronize()
        }
        write(settings.map { _ in 0 })
    }

    static func restore() {
        guard let old = UserDefaults.standard.array(forKey: savedKey) as? [Int] else { return }
        write(old)
        UserDefaults.standard.removeObject(forKey: savedKey)
    }

    // -1 means the setting did not exist before.
    private static func write(_ values: [Int]) {
        for (setting, value) in zip(settings, values) {
            CFPreferencesSetValue(setting.key, value < 0 ? nil : value as CFNumber,
                                  setting.domain, kCFPreferencesCurrentUser, setting.host)
            CFPreferencesSynchronize(setting.domain, kCFPreferencesCurrentUser, setting.host)
        }
        // Asks macOS to reload input settings without logging out.
        let reload = URL(fileURLWithPath: "/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings")
        // Don't wait for it: waiting runs the event loop in the middle of stop().
        _ = try? Process.run(reload, arguments: ["-u"])
    }
}

final class KidMode: ObservableObject {
    static let shared = KidMode()

    @Published var games: [String]
    // The app whose trash button was clicked once and awaits a second click.
    @Published var confirming: String?
    // The app of the current session, whose play button becomes a quit button.
    @Published private(set) var running: String?
    @Published var allowed = AXIsProcessTrusted()
    var window: NSWindow!
    private var tap: CFMachPort?
    private var game: NSRunningApplication?
    private(set) var active = false
    private var launching = false
    private var escHold: DispatchWorkItem?
    private var openedByUs = false
    private let countdown = Countdown()

    private init() {
        if let saved = UserDefaults.standard.stringArray(forKey: "games") {
            games = saved
        } else {
            let tiny = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "net.tinyfingers.app")
            games = tiny.map { [$0.path] } ?? []
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [unowned self] note in
            let closed = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if active && closed?.processIdentifier == game?.processIdentifier { stop() }
        }
    }

    // Notices when access is granted or removed in System Settings.
    func watchPermission() {
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [unowned self] _ in
            let now = AXIsProcessTrusted()
            if now != allowed { allowed = now }
        }
    }

    private func save() { UserDefaults.standard.set(games, forKey: "games") }

    func add() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !games.contains(url.path) { games.append(url.path) }
        save()
    }

    func remove(_ path: String) {
        games.removeAll { $0 == path }
        save()
    }

    func start(_ path: String) {
        // A second launch would mistake the first one's game for an already open one.
        guard !active, !launching, AXIsProcessTrusted() else { return }
        guard block() else { return fail("Could not block the keyboard. Check the Accessibility permission.") }
        launching = true
        running = path
        confirming = nil

        // A game that was already open is left running afterwards.
        let id = Bundle(path: path)?.bundleIdentifier ?? ""
        let wasRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty

        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path),
                                           configuration: NSWorkspace.OpenConfiguration()) { app, error in
            DispatchQueue.main.async {
                self.launching = false
                // The session was ended while the game was still launching.
                guard self.active else {
                    if !wasRunning { app?.terminate() }
                    return
                }
                guard let app, !app.isTerminated else {
                    self.stop()
                    return self.fail(error?.localizedDescription ?? "The game closed right away.")
                }
                self.game = app
                self.openedByUs = !wasRunning
                self.makeFullScreen(app)
            }
        }
    }

    // Waits for the game's window, then asks it to go full screen.
    private func makeFullScreen(_ app: NSRunningApplication, attempts: Int = 20) {
        guard active, attempts > 0, game?.processIdentifier == app.processIdentifier else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            let element = AXUIElementCreateApplication(app.processIdentifier)
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXMainWindowAttribute as CFString, &value) == .success,
               let value,
               AXUIElementSetAttributeValue(value as! AXUIElement, "AXFullScreen" as CFString,
                                            kCFBooleanTrue) == .success {
                return
            }
            self.makeFullScreen(app, attempts: attempts - 1)
        }
    }

    // The quit button closes the game even if it was open before the session.
    func quit() {
        openedByUs = true
        stop()
    }

    // A short Esc does nothing; holding it leaves full screen and ends Kid Mode.
    func escape(down: Bool) {
        if !down {
            escHold?.cancel()
            escHold = nil
            countdown.hide()
            NSApp.setActivationPolicy(.regular)
        } else if escHold == nil {
            let hold = DispatchWorkItem { [unowned self] in
                if let game { leaveFullScreen(game) }
                stop()
            }
            escHold = hold
            // Lets the countdown appear over a full screen game.
            NSApp.setActivationPolicy(.accessory)
            countdown.show(seconds: 3)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: hold)
        }
    }

    private func leaveFullScreen(_ app: NSRunningApplication) {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXMainWindowAttribute as CFString, &value) == .success,
           let value {
            AXUIElementSetAttributeValue(value as! AXUIElement, "AXFullScreen" as CFString, kCFBooleanFalse)
        }
    }

    func stop() {
        escHold?.cancel()
        escHold = nil
        countdown.hide()
        active = false
        running = nil
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if openedByUs { game?.terminate() }  // a normal quit request
        openedByUs = false
        game = nil
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        Swipes.restore()
    }

    // macOS switches a slow tap off; switch it back on.
    func resume() {
        if active, let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    private func block() -> Bool {
        if tap == nil {
            let types: [UInt32] = [CGEventType.keyDown, .keyUp, .leftMouseDown, .leftMouseUp,
                                   .rightMouseDown, .rightMouseUp,
                                   .mouseMoved, .leftMouseDragged, .rightMouseDragged].map { $0.rawValue } + [systemDefined]
            let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1) }
            tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                    options: .defaultTap, eventsOfInterest: mask,
                                    callback: callback, userInfo: nil)
            guard let tap else { return false }
            CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        }
        active = true
        Swipes.disable()
        resume()
        return true
    }

    private func fail(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Kid Mode did not start"
        alert.informativeText = message
        alert.runModal()
    }
}

// Pushes the pointer back before it reaches a hot corner.
func keepOutOfCorners(_ event: CGEvent) {
    var point = event.location
    var display = CGDirectDisplayID()
    var count: UInt32 = 0
    CGGetDisplaysWithPoint(point, 1, &display, &count)
    if count == 0 { return }

    let screen = CGDisplayBounds(display)
    let margin: CGFloat = 8
    let nearX = point.x < screen.minX + margin || point.x > screen.maxX - margin
    let nearY = point.y < screen.minY + margin || point.y > screen.maxY - margin
    if !(nearX && nearY) { return }

    point.x = min(max(point.x, screen.minX + margin), screen.maxX - margin)
    point.y = min(max(point.y, screen.minY + margin), screen.maxY - margin)
    event.location = point
    CGWarpMouseCursorPosition(point)
    CGAssociateMouseAndMouseCursorPosition(1)
}

// Buttons whose press was swallowed, so their release is swallowed too.
var swallowedButtons: Set<Int64> = []

let callback: CGEventTapCallBack = { _, type, event, _ in
    let pass = Unmanaged.passUnretained(event)

    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        KidMode.shared.resume()
        return pass
    }
    if !KidMode.shared.active { return pass }

    switch type {
    case .keyDown, .keyUp:
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags
        if key == 53 {
            KidMode.shared.escape(down: type == .keyDown)
            return nil
        }
        let fnShortcut = flags.contains(.maskSecondaryFn) && !fnFlagKeys.contains(key)
        if fnShortcut || flags.contains(.maskCommand) || flags.contains(.maskControl) || blockedKeys.contains(key) {
            return nil
        }
    case .mouseMoved, .leftMouseDragged, .rightMouseDragged:
        keepOutOfCorners(event)
    case .leftMouseDown, .rightMouseDown:
        // No clicks in the top strip: menu bar and window buttons.
        let button = event.getIntegerValueField(.mouseEventButtonNumber)
        var display = CGDirectDisplayID()
        var count: UInt32 = 0
        CGGetDisplaysWithPoint(event.location, 1, &display, &count)
        if count > 0 && event.location.y - CGDisplayBounds(display).minY < 40 {
            swallowedButtons.insert(button)
            return nil
        }
        swallowedButtons.remove(button)
    case .leftMouseUp, .rightMouseUp:
        // A drag that started lower down must still be released up here.
        if swallowedButtons.remove(event.getIntegerValueField(.mouseEventButtonNumber)) != nil {
            return nil
        }
    default:
        // Media keys (brightness, volume, playback).
        if type.rawValue == systemDefined && NSEvent(cgEvent: event)?.subtype.rawValue == 8 {
            return nil
        }
    }
    return pass
}

// "Keep holding" panel that floats above the game without taking focus.
final class Countdown {
    private var panel: NSPanel?
    private var timer: Timer?

    func show(seconds: Int) {
        hide()
        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 28, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        label.frame = NSRect(x: 0, y: 22, width: 420, height: 36)

        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 80),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = NSColor.black.withAlphaComponent(0.8)
        panel.isOpaque = false
        panel.ignoresMouseEvents = true
        panel.contentView?.addSubview(label)
        panel.center()

        var left = seconds
        let update = {
            label.stringValue = "Keep holding Esc to exit: \(left)"
            NSAccessibility.post(element: label, notification: .valueChanged)
        }
        update()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            left = max(left - 1, 1)
            update()
        }
        panel.orderFrontRegardless()
        self.panel = panel
    }

    func hide() {
        timer?.invalidate()
        timer = nil
        panel?.close()
        panel = nil
    }
}

struct Picker: View {
    @ObservedObject var model = KidMode.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 96, height: 96)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Kid Mode: reduce accidental exits by launching your kid apps from here.")
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Add app…") { model.add() }
                        .disabled(model.running != nil)
                    Text("To leave Kid Mode: hold Esc for 3 seconds")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
            if !model.allowed {
                HStack {
                    Label("Kid Mode needs Accessibility access", systemImage: "exclamationmark.triangle.fill")
                    Spacer()
                    Button("Open Settings…") {
                        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
                    }
                }
            }
            List(model.games, id: \.self) { path in
                HStack {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                    Text(FileManager.default.displayName(atPath: path))
                    Spacer()
                    if model.running == path {
                        Button { model.quit() } label: { Image(systemName: "stop.fill") }
                            .help("Quit")
                            .accessibilityLabel("Quit \(FileManager.default.displayName(atPath: path))")
                    } else {
                        Button { model.start(path) } label: { Image(systemName: "play.fill") }
                            .help("Start")
                            .accessibilityLabel("Start \(FileManager.default.displayName(atPath: path))")
                            .disabled(!model.allowed || model.running != nil)
                    }
                    if model.confirming == path {
                        Button {
                            model.confirming = nil
                            model.remove(path)
                        } label: {
                            // Wiggles to ask for the second click.
                            Image(systemName: "trash").foregroundStyle(.white)
                                .symbolEffect(.wiggle, options: .repeat(.periodic(delay: 0.6)))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .help("Click again to remove")
                        .disabled(model.running != nil)
                        .accessibilityLabel("Confirm removing \(FileManager.default.displayName(atPath: path))")
                    } else {
                        Button { model.confirming = path } label: { Image(systemName: "trash") }
                            .help("Remove from this list")
                            .disabled(model.running != nil)
                            .accessibilityLabel("Remove \(FileManager.default.displayName(atPath: path))")
                    }
                }
            }
        }
        .padding()
        .frame(width: 420)
        .frame(minHeight: 300, maxHeight: .infinity)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        KidMode.shared.watchPermission()
        Swipes.restore()  // in case the last session never ended cleanly

        // A minimal menu so Command + Q quits Kid Mode itself.
        let menu = NSMenu()
        let item = NSMenuItem()
        item.submenu = NSMenu()
        item.submenu?.addItem(withTitle: "Quit Kid Mode",
                              action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(item)
        NSApp.mainMenu = menu

        let content = NSHostingController(rootView: Picker())
        // Only limit the size, so SwiftUI doesn't override the height the user chose.
        content.sizingOptions = [.minSize, .maxSize]
        let window = NSWindow(contentViewController: content)
        window.title = "Kid Mode"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 420, height: 360))
        window.isReleasedWhenClosed = false
        window.center()
        window.setFrameAutosaveName("launcher")  // restores the last size and position
        KidMode.shared.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // Quitting Kid Mode mid-session also closes the game it opened.
    func applicationWillTerminate(_ notification: Notification) {
        if KidMode.shared.active { KidMode.shared.stop() }
    }

    // Clicking the Dock icon brings back a launcher closed during a game.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        KidMode.shared.window.makeKeyAndOrderFront(nil)
        return true
    }

    // Keep running if the picker is closed during a game.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !KidMode.shared.active
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
