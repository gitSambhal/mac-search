import SwiftUI
import AppKit

/// A borderless panel that takes keyboard input without making the app the front app.
final class LauncherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// The text field does not report ⌘Return, so the panel handles it: show the selected file in Finder.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 36 && event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            MainActor.assumeIsolated { MenuSearchModel.shared.reveal() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// The quick search panel. It opens in the upper middle of the screen, like Raycast or Spotlight.
@MainActor
final class Launcher: NSObject, NSWindowDelegate {
    static let shared = Launcher()
    static let width: CGFloat = 640
    /// The card behind the search. It must follow light and dark mode. The HUD material is always dark,
    /// so dark text on it cannot be read in light mode.
    static let material: NSVisualEffectView.Material = .popover

    private var panel: LauncherPanel?
    private var contentHeight: CGFloat = 120

    var isVisible: Bool { panel?.isVisible ?? false }

    func toggle() { isVisible ? hide() : show() }

    func show() {
        let p = panel ?? makePanel()
        panel = p
        MenuSearchModel.shared.reset()
        UsageStore.shared.newSearch()
        place(p)
        p.makeKeyAndOrderFront(nil)
        p.invalidateShadow()
        MenuSearchModel.shared.focusField()
    }

    func hide() { panel?.orderOut(nil) }

    /// The search view reports its height. The top edge stays where it is, so the panel grows downward.
    func setContentHeight(_ h: CGFloat) {
        guard abs(h - contentHeight) > 0.5 else { return }
        contentHeight = h
        guard let p = panel, p.isVisible else { return }
        var f = p.frame
        let top = f.maxY
        f.size.height = h
        f.origin.y = top - h
        p.setFrame(f, display: true)
        p.invalidateShadow()
    }

    private func makePanel() -> LauncherPanel {
        let p = LauncherPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: contentHeight),
                              styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                              backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.delegate = self
        let host = NSHostingView(rootView: ThemedRoot { LauncherView() })
        host.sizingOptions = []
        p.contentView = host
        return p
    }

    /// Upper middle of the screen that holds the mouse.
    private func place(_ p: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let v = screen.visibleFrame
        let top = v.maxY - v.height * 0.22
        let h = contentHeight
        p.setFrame(NSRect(x: v.midX - Self.width / 2, y: top - h, width: Self.width, height: h), display: true)
    }

    // A click on another window or app closes the panel.
    nonisolated func windowDidResignKey(_ notification: Notification) {
        MainActor.assumeIsolated { hide() }
    }
}

/// The search box and result list, drawn on a rounded frosted card.
struct LauncherView: View {
    var body: some View {
        MenuBarSearchView(width: Launcher.width)
            .background {
                ZStack {
                    VisualEffect(material: Launcher.material)
                    ThemeBackdrop()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.primary.opacity(0.14), lineWidth: 1))
            .fixedSize(horizontal: false, vertical: true)
            .background(GeometryReader { g in
                Color.clear.preference(key: LauncherHeightKey.self, value: g.size.height)
            })
            .onPreferenceChange(LauncherHeightKey.self) { Launcher.shared.setContentHeight($0) }
            .frame(width: Launcher.width, alignment: .top)
            .frame(maxHeight: .infinity, alignment: .top)
    }
}

private struct LauncherHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// The icon in the menu bar. A click opens the quick search. A right click shows the menu.
@MainActor
final class StatusItemController: NSObject {
    static let shared = StatusItemController()
    private var item: NSStatusItem?

    /// The app icon as one color, for the menu bar: the glass with the match cut out of the lens.
    static func menuBarImage() -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set()
            let handle = NSBezierPath()
            handle.move(to: NSPoint(x: 11.2, y: 6.8))
            handle.line(to: NSPoint(x: 15.6, y: 2.4))
            handle.lineWidth = 2.6
            handle.lineCapStyle = .round
            handle.stroke()
            let lens = NSBezierPath(ovalIn: NSRect(x: 1, y: 4, width: 13, height: 13))
            lens.append(NSBezierPath(roundedRect: NSRect(x: 3.5, y: 9, width: 8, height: 3), xRadius: 1.5, yRadius: 1.5))
            lens.windingRule = .evenOdd
            lens.fill()
            return true
        }
        img.isTemplate = true   // the system colors it for a light or dark menu bar
        img.accessibilityDescription = AppInfo.fullName
        return img
    }

    func install() {
        guard item == nil else { return }
        let i = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        i.button?.image = Self.menuBarImage()
        i.button?.toolTip = AppInfo.fullName
        i.button?.target = self
        i.button?.action = #selector(clicked(_:))
        i.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item = i
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true {
            item?.menu = makeMenu()
            sender.performClick(nil)
            item?.menu = nil          // a menu set for good would swallow the next left click
        } else {
            Launcher.shared.toggle()
        }
    }

    private func makeMenu() -> NSMenu {
        let m = NSMenu()
        func add(_ title: String, _ key: String = "", _ action: Selector) {
            let mi = NSMenuItem(title: title, action: action, keyEquivalent: key)
            mi.target = self
            m.addItem(mi)
        }
        add("Quick Search", "", #selector(quick))
        add("Open \(AppInfo.shortName) Window", "", #selector(openWindow))
        m.addItem(.separator())
        add("About \(AppInfo.shortName)", "", #selector(about))
        add("Settings…", ",", #selector(settings))
        add("Usage…", "", #selector(usage))
        add("Rebuild Index", "", #selector(rebuild))
        m.addItem(.separator())
        add("Quit \(AppInfo.shortName)", "q", #selector(quit))
        return m
    }

    @objc private func quick() { Launcher.shared.show() }
    @objc private func usage() { UsageWindow.shared.show() }
    @objc private func openWindow() { AppDelegate.shared?.showWindow() }
    @objc private func about() { AppInfo.showAbout() }
    @objc private func settings() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
    }
    @objc private func rebuild() { AppModel.shared.reindex(quiet: false, force: true) }
    @objc private func quit() { NSApp.terminate(nil) }
}
