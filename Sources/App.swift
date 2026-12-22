import AppKit
import SwiftUI
import Combine
import Carbon.HIToolbox

@main
enum FocusLogApp {
    @MainActor static func main() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {   // developer aid, see Snapshot.swift
            Snapshot.run(prefix: args[i + 1])
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)   // menu-bar only, no Dock icon
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let store: Store
    let notion = NotionSync()
    let updater = Updater()
    private var statusItem: NSStatusItem!
    private var panel: NSPanel!
    private var historyWindow: NSWindow?
    private var statsWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var syncTimer: Timer?
    private var updateTimer: Timer?
    private var hotKey: HotKey?
    private var bag = Set<AnyCancellable>()

    override init() { store = Store(); super.init() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()

        // Menu-bar item: shows the timer, click toggles the panel
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusItemClicked)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])   // right-click → menu
        store.objectWillChange.receive(on: RunLoop.main)
            .sink { [weak self] in self?.refreshTitle() }.store(in: &bag)
        refreshTitle()

        // Floating panel hosting the SwiftUI view; resizes to fit its content
        let host = NSHostingController(rootView: ContentView(s: store, notion: notion, updater: updater))
        host.sizingOptions = .preferredContentSize
        panel = NSPanel(contentViewController: host)
        panel.title = "FocusLog"
        panel.styleMask = [.titled, .closable, .utilityWindow]
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false

        // Interval over, target reached or break over → bring the panel up
        store.onAlert = { [weak self] in self?.showPanel() }
        store.onShowHistory = { [weak self] in self?.showHistory() }
        store.onShowStats = { [weak self] in self?.showStats() }
        store.onShowSettings = { [weak self] in self?.showSettings() }
        store.onHidePanel = { [weak self] in self?.hidePanel() }
        store.onNotionCheck = { [weak self] in
            guard let self else { return }
            Task { await self.notion.pushChecks(self.store) }
        }

        // Notion: sync at launch, at each check-in, whenever a session ends, and every 30 minutes
        store.$phase.removeDuplicates().dropFirst().filter { $0 == .idle || $0 == .checkIn }
            .sink { [weak self] _ in self?.syncNotion() }.store(in: &bag)
        syncTimer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.syncNotion() }
        }
        syncNotion()

        // Updates: look for a newer build at launch and every 6 hours (if on); installing is always a click
        updateTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.autoCheckUpdate() }
        }
        autoCheckUpdate()

        // ⌃⌥T from any app → panel with the "new task" field focused
        hotKey = HotKey(keyCode: kVK_ANSI_T, modifiers: controlKey | optionKey) { [weak self] in
            Task { @MainActor in
                self?.showPanel()
                self?.store.quickAdd = true
                self?.store.focusRequest += 1
            }
        }
    }

    private func refreshTitle() {
        switch store.phase {
        case .idle:    statusItem.button?.title = "◯"
        case .running: statusItem.button?.title = "● \(store.clock)"
        case .paused:  statusItem.button?.title = "❚❚ \(store.breakClock)"   // break timer
        case .checkIn: statusItem.button?.title = "✎ \(fmtMS(store.answerElapsed))"   // answering time
        }
    }

    /// A menu-bar-only app shows no menus, but text fields still need one: ⌘C/⌘V/⌘X/⌘A/⌘Z reach them
    /// through the Edit menu's key equivalents. The menu stays invisible; only its shortcuts are used.
    private func installMainMenu() {
        let app = NSMenu()
        app.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        app.addItem(withTitle: "Quit FocusLog", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")   // ⇧⌘Z
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let main = NSMenu()
        for menu in [app, edit] {
            let item = NSMenuItem()
            item.submenu = menu
            main.addItem(item)
        }
        NSApp.mainMenu = main
    }

    /// Logs a review that is still open, so its time isn't lost on quit.
    /// Quitting mid-session ends it properly (so history gets its end and worked time), then logs an open review.
    func applicationWillTerminate(_ notification: Notification) {
        if store.phase != .idle { store.end() }
        store.finishReview()
    }

    private func autoCheckUpdate() {
        guard updater.autoCheck else { return }
        Task { await updater.check() }
    }

    private func syncNotion() {
        Task { await notion.sync(store) }
    }

    private func showPanel() {
        store.quickAdd = false
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    /// Closes the panel and, unless History or Settings is open, hands the keyboard back to the previous app.
    private func hidePanel() {
        panel.orderOut(nil)
        let others = [historyWindow, statsWindow, settingsWindow]
        if !others.contains(where: { $0?.isVisible == true }) { NSApp.hide(nil) }
    }

    /// Opens a fresh history window (re-reads the log each time) and hides the floating panel.
    private func showHistory() {
        historyWindow?.close()
        let w = NSWindow(contentViewController: NSHostingController(rootView: HistoryView(url: store.eventsURL, store: store)))
        w.title = "FocusLog History"
        w.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        w.setContentSize(NSSize(width: 460, height: 520))
        w.isReleasedWhenClosed = false
        w.center()
        historyWindow = w
        panel.orderOut(nil)
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    /// Opens a fresh stats window (re-reads the log) and hides the floating panel.
    private func showStats() {
        statsWindow?.close()
        let w = NSWindow(contentViewController: NSHostingController(rootView: StatsView(url: store.eventsURL, store: store)))
        w.title = "FocusLog Stats"
        w.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        w.setContentSize(NSSize(width: 500, height: 680))
        w.isReleasedWhenClosed = false
        w.center()
        statsWindow = w
        panel.orderOut(nil)
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    private func showSettings() {
        settingsWindow?.close()
        let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(sync: notion, store: store, updater: updater)))
        w.title = "FocusLog Settings"
        w.styleMask = [.titled, .closable]
        w.isReleasedWhenClosed = false
        w.center()
        settingsWindow = w
        panel.orderOut(nil)
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    @objc private func togglePanel() {
        panel.isVisible ? panel.orderOut(nil) : showPanel()
    }

    /// Left click toggles the panel; right-click or control-click shows a menu that works however big the panel is.
    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        guard event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true else { return togglePanel() }
        let menu = NSMenu()
        menu.addItem(withTitle: "Open FocusLog", action: #selector(menuOpen), keyEquivalent: "").target = self
        menu.addItem(withTitle: "History", action: #selector(menuHistory), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Stats", action: #selector(menuStats), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Settings", action: #selector(menuSettings), keyEquivalent: "").target = self
        if updater.available != nil && store.phase == .idle {
            menu.addItem(withTitle: "Install Update…", action: #selector(menuUpdate), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit FocusLog", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu                 // attach only for this click, so left clicks keep toggling
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuOpen() { showPanel() }
    @objc private func menuHistory() { showHistory() }
    @objc private func menuStats() { showStats() }
    @objc private func menuSettings() { showSettings() }
    @objc private func menuUpdate() { Task { await updater.install() } }
}

/// System-wide hotkey via Carbon. Needs no Accessibility permission.
final class HotKey {
    private var ref: EventHotKeyRef?
    private let action: () -> Void

    init(keyCode: Int, modifiers: Int, action: @escaping () -> Void) {
        self.action = action
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        // C callback can't capture, so `self` is passed through the context pointer
        InstallEventHandler(GetApplicationEventTarget(), { _, _, ctx in
            Unmanaged<HotKey>.fromOpaque(ctx!).takeUnretainedValue().action()
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), nil)
        RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers),
                            EventHotKeyID(signature: 0x464C4F47, id: 1),   // 'FLOG'
                            GetApplicationEventTarget(), 0, &ref)
    }
}
