import SwiftUI
import AppKit

extension Color {
    /// 0xRRGGBB
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: 1)
    }
}

/// A look for the whole app: the macOS appearance (light or dark), an accent colour,
/// and a colour wash over the window background.
enum AppTheme: String, CaseIterable, Identifiable {
    case system
    // light
    case light, paper, rose, mint, lavender, sky, solarized
    // dark
    case midnight, graphite, aurora, sunset, forest, ocean, nord, dracula, mocha, cherry, obsidian
    var id: String { rawValue }

    static let lightThemes: [AppTheme] = [.light, .paper, .rose, .mint, .lavender, .sky, .solarized]
    static let darkThemes: [AppTheme] = [.midnight, .graphite, .aurora, .sunset, .forest, .ocean, .nord, .dracula, .mocha, .cherry, .obsidian]

    var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .paper: "Paper"
        case .rose: "Rose"
        case .mint: "Mint"
        case .lavender: "Lavender"
        case .sky: "Sky"
        case .solarized: "Solarized"
        case .midnight: "Midnight"
        case .graphite: "Graphite"
        case .aurora: "Aurora"
        case .sunset: "Sunset"
        case .forest: "Forest"
        case .ocean: "Ocean"
        case .nord: "Nord"
        case .dracula: "Dracula"
        case .mocha: "Mocha"
        case .cherry: "Cherry"
        case .obsidian: "Obsidian"
        }
    }

    /// nil means the theme follows the macOS setting.
    var isDark: Bool? {
        if self == .system { return nil }
        return AppTheme.darkThemes.contains(self)
    }

    var appearance: NSAppearance? {
        guard let d = isDark else { return nil }
        return NSAppearance(named: d ? .darkAqua : .aqua)
    }

    /// Colour of the selected row, the active chip and the highlights. White text sits on it.
    var accent: Color {
        switch self {
        case .system: Color(hex: 0x62666F)   // neutral, like the app icon
        case .light: Color(hex: 0x2A67FF)
        case .paper: Color(hex: 0xB45309)
        case .rose: Color(hex: 0xE11D48)
        case .mint: Color(hex: 0x04855D)
        case .lavender: Color(hex: 0x7C3AED)
        case .sky: Color(hex: 0x0369A1)
        case .solarized: Color(hex: 0x217AB8)
        case .midnight: Color(hex: 0x5E61F1)
        case .graphite: Color(hex: 0x62666F)
        case .aurora: Color(hex: 0x0B8177)
        case .sunset: Color(hex: 0xCA4C0A)
        case .forest: Color(hex: 0x15803D)
        case .ocean: Color(hex: 0x027AB8)
        case .nord: Color(hex: 0x5477A2)
        case .dracula: Color(hex: 0x7C5CE0)
        case .mocha: Color(hex: 0xAA6337)
        case .cherry: Color(hex: 0xD6336C)
        case .obsidian: Color(hex: 0x2563EB)
        }
    }

    /// Top and bottom colour of the window wash. nil leaves the plain macOS material.
    var wash: (Color, Color)? {
        func w(_ a: UInt32, _ b: UInt32) -> (Color, Color) { (Color(hex: a), Color(hex: b)) }
        switch self {
        case .system: return nil
        case .light: return w(0xFFFFFF, 0xE8EEFF)
        case .paper: return w(0xFBF7F0, 0xF0E6D2)
        case .rose: return w(0xFFF1F2, 0xFFD6DD)
        case .mint: return w(0xF0FDF4, 0xCFF5E0)
        case .lavender: return w(0xF7F5FF, 0xE2D9FF)
        case .sky: return w(0xF2FAFF, 0xD2EBFF)
        case .solarized: return w(0xFDF6E3, 0xEEE8D5)
        case .midnight: return w(0x0B1026, 0x241B5E)
        case .graphite: return w(0x1C1C1E, 0x2E2F33)
        case .aurora: return w(0x042F2E, 0x3B1275)
        case .sunset: return w(0x3B0A1F, 0x8A3410)
        case .forest: return w(0x052E16, 0x1D5E34)
        case .ocean: return w(0x03121F, 0x0B4A70)
        case .nord: return w(0x2E3440, 0x434C5E)
        case .dracula: return w(0x1E1F29, 0x3A3552)
        case .mocha: return w(0x1F1612, 0x45301F)
        case .cherry: return w(0x1A0509, 0x56112A)
        case .obsidian: return w(0x000000, 0x14161C)
        }
    }

    /// How strong the wash is. Light themes need more of it to show over the white material.
    func washOpacity(frosted: Bool) -> Double {
        if !frosted { return 1 }
        return isDark == false ? 0.75 : (self == .obsidian ? 0.9 : 0.62)
    }
}

extension Color {
    /// Secondary text. It stays readable on every theme, light or dark.
    static var soft: Color { Color.primary.opacity(0.78) }
    /// Hints and icons that carry no text.
    static var faint: Color { Color.primary.opacity(0.55) }
}

private struct ThemeKey: EnvironmentKey { static let defaultValue = AppTheme.system }
extension EnvironmentValues {
    var appTheme: AppTheme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}

/// The colour wash behind the window content.
struct ThemeBackdrop: View {
    @Environment(\.appTheme) private var theme
    @ObservedObject private var settings = AppSettings.shared
    var body: some View {
        if let w = theme.wash {
            LinearGradient(colors: [w.0, w.1], startPoint: .topLeading, endPoint: .bottomTrailing)
                .opacity(theme.washOpacity(frosted: settings.frosted))
                .allowsHitTesting(false)
                .ignoresSafeArea()
        } else if !settings.frosted {
            Color(nsColor: .windowBackgroundColor).allowsHitTesting(false).ignoresSafeArea()
        }
    }
}

/// Puts the chosen theme on a window: the appearance, the tint of controls, and the environment value.
struct ThemedRoot<Content: View>: View {
    @ObservedObject private var settings = AppSettings.shared
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .environment(\.appTheme, settings.theme)
            .tint(settings.theme.accent)
            .onAppear { NSApp.appearance = settings.theme.appearance }
            .onChange(of: settings.theme) { _, t in NSApp.appearance = t.appearance }
    }
}

// MARK: - Settings picker

/// A small drawing of the window in a theme: wash, search line, chip, a selected row and two plain rows.
struct ThemePreview: View {
    let theme: AppTheme
    var body: some View {
        let dark = theme.isDark ?? (NSApplication.shared.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        let ink = dark ? Color.white : Color.black
        ZStack {
            if let w = theme.wash {
                LinearGradient(colors: [w.0, w.1], startPoint: .topLeading, endPoint: .bottomTrailing)
            } else {
                Color(white: dark ? 0.16 : 0.96)
            }
            VStack(alignment: .leading, spacing: 4) {
                RoundedRectangle(cornerRadius: 2).fill(ink.opacity(0.55)).frame(width: 34, height: 4)
                HStack(spacing: 3) {
                    Capsule().fill(theme.accent).frame(width: 16, height: 6)
                    Capsule().fill(ink.opacity(0.14)).frame(width: 16, height: 6)
                    Capsule().fill(ink.opacity(0.14)).frame(width: 16, height: 6)
                }
                RoundedRectangle(cornerRadius: 3).fill(theme.accent).frame(height: 9)
                    .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 1).fill(.white.opacity(0.9)).frame(width: 30, height: 2.5).padding(.leading, 4) }
                RoundedRectangle(cornerRadius: 1).fill(ink.opacity(0.30)).frame(width: 40, height: 2.5).padding(.leading, 4)
                RoundedRectangle(cornerRadius: 1).fill(ink.opacity(0.30)).frame(width: 26, height: 2.5).padding(.leading, 4)
            }
            .padding(7)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(height: 58)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

struct ThemePicker: View {
    @ObservedObject var s = AppSettings.shared
    private let cols = [GridItem(.adaptive(minimum: 92, maximum: 120), spacing: 12, alignment: .top)]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            group("Automatic", [.system])
            group("Light", AppTheme.lightThemes)
            group("Dark", AppTheme.darkThemes)
            Toggle("Frosted glass", isOn: $s.frosted)
            Text("Turn this off for a solid window. Your Mac wallpaper no longer shows through.")
                .font(.caption).foregroundStyle(Color.soft)
        }
        .padding(.vertical, 4)
    }

    private func badge(_ t: AppTheme) -> (String, Color)? {
        s.theme == t ? ("checkmark.circle.fill", t.accent) : nil
    }

    private func group(_ title: String, _ themes: [AppTheme]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.soft)
            LazyVGrid(columns: cols, alignment: .leading, spacing: 12) {
                ForEach(themes) { t in
                    let mark = badge(t)
                    let on = mark != nil
                    Button { s.theme = t } label: {
                        VStack(spacing: 5) {
                            ThemePreview(theme: t)
                                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .stroke(on ? (mark?.1 ?? t.accent) : Color.primary.opacity(0.15), lineWidth: on ? 2.5 : 1))
                                .overlay(alignment: .topTrailing) {
                                    if let mark {
                                        Image(systemName: mark.0)
                                            .foregroundStyle(.white, mark.1).font(.system(size: 14)).padding(4)
                                    }
                                }
                            Text(t.title).font(.system(size: 11, weight: on ? .semibold : .regular))
                                .foregroundStyle(on ? Color.primary : Color.soft)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(t.title)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
    }
}

/// The Theme menu in the menu bar. It also steps through the themes with one shortcut.
struct ThemeMenuItems: View {
    @ObservedObject var s = AppSettings.shared
    var body: some View {
        ForEach([AppTheme.system] + AppTheme.lightThemes, id: \.id) { item($0) }
        Divider()
        ForEach(AppTheme.darkThemes) { item($0) }
        Divider()
        Button("Next Theme") { step(1) }.keyboardShortcut("t", modifiers: [.option, .command])
        Button("Previous Theme") { step(-1) }.keyboardShortcut("t", modifiers: [.option, .command, .shift])
        Toggle("Frosted Glass", isOn: $s.frosted)
    }
    private func item(_ t: AppTheme) -> some View {
        Button { s.theme = t } label: {
            if s.theme == t { Label(t.title, systemImage: "checkmark") } else { Text(t.title) }
        }
    }
    private func step(_ d: Int) {
        let all = AppTheme.allCases
        let i = all.firstIndex(of: s.theme) ?? 0
        s.theme = all[(i + d + all.count) % all.count]
    }
}
