import AppKit
import CoreGraphics
import ServiceManagement

// CGSConfigureDisplayEnabled is a private CoreGraphics function that enables or disables a display
// inside a configuration transaction. It's looked up at launch rather than linked: a macOS release
// without it leaves this nil, and Clamaster leaves the displays alone instead of refusing to launch.
// RTLD_DEFAULT searches every loaded image, and SkyLight, where the symbol lives, comes in with AppKit.
// The cast gives it the C calling convention, which `@_silgen_name` never promised.
let CGSConfigureDisplayEnabled = dlsym(UnsafeMutableRawPointer(bitPattern: -2) /* RTLD_DEFAULT */, "CGSConfigureDisplayEnabled").map {
    unsafeBitCast($0, to: (@convention(c) (CGDisplayConfigRef?, CGDirectDisplayID, Bool) -> CGError).self)
}

// Clamaster turns the built-in display off while an external display is connected and back on when
// it isn't, standing in for clamshell mode on a Mac whose lid sensor no longer works.
// The menu bar switch pauses it, which also turns the built-in display back on.
// It runs on the main actor. The display callback, the wake observer, and the signal handlers
// aren't isolated, so each hops to the main queue before calling in.
@MainActor
final class Clamaster: NSObject, NSMenuDelegate {
    private let defaults = UserDefaults.standard
    private var item: NSStatusItem!
    private var pending: Task<Void, Never>?
    private var signalSources: [DispatchSourceSignal] = []

    // The menu items that change. menuNeedsUpdate fills them in each time the menu opens.
    private let toggleItem = NSMenuItem(title: "Disable built-in display with external", action: #selector(toggleActive), keyEquivalent: "")
    private let displayItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")

    // active is the menu bar switch. It defaults to true, registered in start().
    private var active: Bool {
        get { defaults.bool(forKey: "active") }
        set { defaults.set(newValue, forKey: "active") }
    }

    // builtinID is the built-in display's ID. Once disabled, the display leaves both the active and
    // the online display lists, so the ID is saved while it's visible and used to turn it back on.
    private var builtinID: CGDirectDisplayID? {
        get { defaults.object(forKey: "builtinID") as? CGDirectDisplayID }
        set { defaults.set(newValue, forKey: "builtinID") }
    }

    // start puts Clamaster in the menu bar and starts watching for display changes, wake, and
    // termination signals, then applies the rule once for the displays connected at launch.
    func start() {
        defaults.register(defaults: ["active": true])
        rememberBuiltin()

        // Build the menu once. Its states are set as it opens, by menuNeedsUpdate.
        let menu = NSMenu()
        menu.delegate = self
        toggleItem.target = self
        loginItem.target = self
        menu.items = [
            toggleItem,
            displayItem,
            .separator(),
            loginItem,
            NSMenuItem(title: "Quit (turns built-in display on)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"),
        ]
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = clamIcon()
        item.menu = menu

        let context = Unmanaged.passUnretained(self).toOpaque()
        CGDisplayRegisterReconfigurationCallback({ _, flags, context in
            // Skip the "about to change" half; act once the change has happened.
            guard !flags.contains(.beginConfigurationFlag), let context else { return }
            let clamaster = Unmanaged<Clamaster>.fromOpaque(context).takeUnretainedValue()
            // This callback isn't main-actor code, so hop to main before calling in.
            DispatchQueue.main.async { MainActor.assumeIsolated { clamaster.scheduleUpdate() } }
        }, context)

        // Displays can come and go while asleep, so check again on wake.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { self.scheduleUpdate() } }

        // Always leave the built-in display on when we stop, however we stop.
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
            source.resume()
            signalSources.append(source)
        }

        update()
    }

    func stop() {
        setBuiltin(true)
    }

    // scheduleUpdate batches the burst of callbacks a single plug or unplug produces.
    // Each call cancels the pending update and restarts the wait, so update runs once, a second
    // after the last change.
    private func scheduleUpdate() {
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { update() }
        }
    }

    // update applies the rule: built-in off only while active and an external display is connected.
    private func update() {
        rememberBuiltin()
        setBuiltin(!(active && externalConnected()))
        // Dim the clam while paused.
        item.button?.appearsDisabled = !active
    }

    private func activeDisplays() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        return Array(ids.prefix(Int(count)))
    }

    private func rememberBuiltin() {
        if let id = activeDisplays().first(where: { CGDisplayIsBuiltin($0) != 0 }) {
            builtinID = id
        }
    }

    // externalConnected reports whether a real external display is active.
    // When the last real display goes away, macOS adds a virtual 1920x1080 placeholder so there's
    // always somewhere to draw. It isn't a screen anyone can see, so it doesn't count.
    private func externalConnected() -> Bool {
        activeDisplays().contains { CGDisplayIsBuiltin($0) == 0 && !isPlaceholder($0) }
    }

    // isPlaceholder spots the placeholder by its vendor and model codes, the four-character codes
    // "unkn" and "virt".
    private func isPlaceholder(_ id: CGDirectDisplayID) -> Bool {
        CGDisplayVendorNumber(id) == 0x756E_6B6E && CGDisplayModelNumber(id) == 0x7669_7274
    }

    private func builtinIsOn() -> Bool {
        activeDisplays().contains { CGDisplayIsBuiltin($0) != 0 }
    }

    // setBuiltin is the only place that turns the built-in display on or off.
    // It does nothing when the display is already that way, when turning it off would leave no
    // screen to see, or when CGSConfigureDisplayEnabled is missing. Every failure is logged, since
    // `log stream` is the only way to see why the display didn't change.
    private func setBuiltin(_ on: Bool) {
        guard let id = builtinID, builtinIsOn() != on else { return }
        // Never turn off the last working screen.
        if !on && !externalConnected() { return }
        guard let CGSConfigureDisplayEnabled else {
            NSLog("clamaster: CGSConfigureDisplayEnabled not found; leaving the built-in display alone")
            return
        }
        let state = on ? "on" : "off"
        var config: CGDisplayConfigRef?
        var err = CGBeginDisplayConfiguration(&config)
        guard err == .success else {
            NSLog("clamaster: turning built-in display \(state): CGBeginDisplayConfiguration: error \(err.rawValue)")
            return
        }
        err = CGSConfigureDisplayEnabled(config, id, on)
        guard err == .success else {
            // The change didn't take, so cancel rather than commit a half-made configuration.
            CGCancelDisplayConfiguration(config)
            NSLog("clamaster: turning built-in display \(state): CGSConfigureDisplayEnabled: error \(err.rawValue)")
            return
        }
        // forSession: a logout or restart brings the built-in display back no matter what.
        err = CGCompleteDisplayConfiguration(config, .forSession)
        if err != .success {
            NSLog("clamaster: turning built-in display \(state): CGCompleteDisplayConfiguration: error \(err.rawValue)")
        }
    }

    // menuNeedsUpdate sets the menu's states each time it opens, so they're never stale.
    // Open at Login can change in System Settings while Clamaster runs, and nothing tells us.
    func menuNeedsUpdate(_ menu: NSMenu) {
        toggleItem.state = active ? .on : .off
        displayItem.title = builtinIsOn() ? "Built-in display: on" : "Built-in display: off"
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc private func toggleActive() {
        active.toggle()
        update()
    }

    // toggleLogin turns Open at Login on or off.
    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled:
                try service.unregister()
            case .requiresApproval:
                // Already registered, but only the user can approve it, in System Settings.
                SMAppService.openSystemSettingsLoginItems()
            default:
                try service.register()
            }
        } catch {
            NSLog("clamaster: login item: \(error)")
        }
    }
}

// clamIcon loads the menu bar icon that `make app` renders from assets/MenuBarIcon.svg.
// It's a template image, so macOS tints it to match the menu bar in light and dark mode.
// Returns nil when running outside the app bundle, where there's no icon to load.
func clamIcon() -> NSImage? {
    guard let image = Bundle.main.image(forResource: "MenuBarIcon") else { return nil }
    image.isTemplate = true
    image.accessibilityDescription = "Clamaster"
    return image
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let clamaster = Clamaster()
    func applicationDidFinishLaunching(_ notification: Notification) { clamaster.start() }
    func applicationWillTerminate(_ notification: Notification) { clamaster.stop() }
}

let app = NSApplication.shared
// `make app` builds in the Swift 5 language mode, where top-level code runs on the main thread
// but isn't main-actor isolated.
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.run()
