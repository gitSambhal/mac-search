import SwiftUI
import AppKit
import Carbon.HIToolbox
import Combine

@main
struct SeekApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        Window(AppInfo.fullName, id: "main") {
            ThemedRoot { ContentView() }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 820, height: 600)
        .commands { SeekCommands() }

        Settings { ThemedRoot { SettingsWindow() } }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    static var shared: AppDelegate?
    private var hotKey: EventHotKeyRef?
    private var handlerInstalled = false
    private var monitor: Any?
    private var bag = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        let s = AppSettings.shared
        NSApp.appearance = s.theme.appearance
        applyDockPolicy()
        MainActor.assumeIsolated { StatusItemController.shared.install() }
        registerHotKey()
        s.$showInDock.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.applyDockPolicy() } }.store(in: &bag)
        s.$hotkeyCode.dropFirst().combineLatest(s.$hotkeyMods.dropFirst())
            .debounce(for: .milliseconds(50), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.registerHotKey() }.store(in: &bag)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { ev in
            MainActor.assumeIsolated { AppDelegate.handleKey(ev) }
        }
        MainActor.assumeIsolated { if AppModel.shared.onboarded { AppModel.shared.start() } }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    @MainActor func showWindow() {
        NSApp.activate(ignoringOtherApps: true)
        AppModel.shared.window?.makeKeyAndOrderFront(nil)
        AppModel.shared.focusSearch()
    }

    @MainActor func toggle() {
        if AppSettings.shared.hotkeyOpensQuickSearch { Launcher.shared.toggle(); return }
        if NSApp.isActive, let w = AppModel.shared.window, w.isVisible { NSApp.hide(nil) } else { showWindow() }
    }

    /// Without a Dock icon Seek lives in the menu bar only.
    func applyDockPolicy() {
        NSApp.setActivationPolicy(AppSettings.shared.showInDock ? .regular : .accessory)
        if AppSettings.shared.showInDock { NSApp.activate(ignoringOtherApps: true) }
    }

    /// Register the global shortcut from the settings. Runs again when the user records a new one.
    func registerHotKey() {
        if !handlerInstalled {
            handlerInstalled = true
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { AppDelegate.shared?.toggle() } }
                return noErr
            }, 1, &spec, nil, nil)
        }
        if let h = hotKey { UnregisterEventHotKey(h); hotKey = nil }
        let s = AppSettings.shared
        let id = EventHotKeyID(signature: OSType(0x5345454B), id: 1)
        RegisterEventHotKey(UInt32(s.hotkeyCode), UInt32(s.hotkeyMods), id, GetApplicationEventTarget(), 0, &hotKey)
    }

    // MARK: Shortcut recording

    static func carbonMods(_ m: NSEvent.ModifierFlags) -> Int {
        var r = 0
        if m.contains(.command) { r |= cmdKey }
        if m.contains(.shift) { r |= shiftKey }
        if m.contains(.option) { r |= optionKey }
        if m.contains(.control) { r |= controlKey }
        return r
    }

    static func label(code: UInt16, chars: String?, mods: NSEvent.ModifierFlags) -> String {
        var out = ""
        if mods.contains(.control) { out += "⌃" }
        if mods.contains(.option) { out += "⌥" }
        if mods.contains(.shift) { out += "⇧" }
        if mods.contains(.command) { out += "⌘" }
        let names: [UInt16: String] = [49: "Space", 36: "Return", 48: "Tab", 51: "Delete", 123: "←", 124: "→", 125: "↓", 126: "↑",
                                       122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
                                       101: "F9", 109: "F10", 103: "F11", 111: "F12"]
        return out + (names[code] ?? (chars ?? "?").uppercased())
    }

    @MainActor static func handleKey(_ ev: NSEvent) -> NSEvent? {
        let s = AppSettings.shared
        if s.recordingHotkey {
            let m = ev.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if ev.keyCode == 53 { s.recordingHotkey = false; return nil }   // Esc cancels
            if m.intersection([.command, .control, .option]).isEmpty { NSSound.beep(); return nil }
            s.hotkeyCode = Int(ev.keyCode)
            s.hotkeyMods = carbonMods(m)
            s.hotkeyLabel = label(code: ev.keyCode, chars: ev.charactersIgnoringModifiers, mods: m)
            s.recordingHotkey = false
            return nil
        }
        return handleMainKey(ev)
    }

    @MainActor static func handleMainKey(_ ev: NSEvent) -> NSEvent? {
        let model = AppModel.shared
        guard let w = model.window, NSApp.keyWindow === w else { return ev }
        let m = ev.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if model.listOwnsKeys(in: w) && m.intersection([.command, .control, .option]).isEmpty {
            switch ev.keyCode {
            case 49: QuickLook.shared.toggle(); return nil               // Space
            case 125: model.move(1); return nil                          // down
            case 126: model.move(-1); return nil                         // up
            case 36: model.open(); return nil                            // return
            case 53: if QuickLook.shared.isVisible { QuickLook.shared.close() } else { model.returnToField() }; return nil
            case 123, 124, 48: return ev                                 // left, right, tab
            default:
                model.returnToField()                                    // any other key types into the search field
                return ev
            }
        }
        guard m.contains(.command) else { return ev }
        if ev.keyCode == UInt16(kVK_Return), m == [.command] {
            model.reveal()
            return nil
        }
        if ev.charactersIgnoringModifiers == "c" {
            if m == [.command, .shift] { model.copyPath(); return nil }
            if m == [.command], let tv = w.firstResponder as? NSTextView, tv.selectedRange().length == 0 {
                model.copyFile()
                return nil
            }
        }
        return ev
    }
}
