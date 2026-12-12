import AppKit
import SwiftUI
import Combine
import Carbon.HIToolbox

@main
enum FocusLogApp {
    @MainActor static func main() {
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
    private var statusItem: NSStatusItem!
    private var panel: NSPanel!
    private var historyWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var syncTimer: Timer?
    private var hotKey: HotKey?
    private var bag = Set<AnyCancellable>()

    override init() { store = Store(); super.init() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu-bar item: shows the timer, click toggles the panel
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePanel)
        store.objectWillChange.receive(on: RunLoop.main)
            .sink { [weak self] in self?.refreshTitle() }.store(in: &bag)
        refreshTitle()

        // Floating panel hosting the SwiftUI view; resizes to fit its content
        let host = NSHostingController(rootView: ContentView(s: store, notion: notion))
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
        store.onShowSettings = { [weak self] in self?.showSettings() }

        // Notion (read-only): sync at launch, whenever a session ends, and every 30 minutes
        store.$phase.removeDuplicates().dropFirst().filter { $0 == .idle }
            .sink { [weak self] _ in self?.syncNotion() }.store(in: &bag)
        syncTimer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.syncNotion() }
        }
        syncNotion()

        // ⌃⌥T from any app → panel with the "new task" field focused
        hotKey = HotKey(keyCode: kVK_ANSI_T, modifiers: controlKey | optionKey) { [weak self] in
            Task { @MainActor in
                self?.showPanel()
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

    /// Logs a review that is still open, so its time isn't lost on quit.
    func applicationWillTerminate(_ notification: Notification) { store.finishReview() }

    private func syncNotion() {
        Task { await notion.sync(store) }
    }

    private func showPanel() {
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    /// Opens a fresh history window (re-reads the log each time) and hides the floating panel.
    private func showHistory() {
        historyWindow?.close()
        let w = NSWindow(contentViewController: NSHostingController(rootView: HistoryView(url: store.eventsURL)))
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

    private func showSettings() {
        settingsWindow?.close()
        let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(sync: notion, store: store)))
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
