import Foundation
import AppKit

/// The names and the branding the app shows. The bundle ID and the executable keep the old name,
/// so the saved settings, the saved index and the access grants stay valid.
enum AppInfo {
    static let fullName = "Suhail Akhtar's Mac Search"
    static let shortName = "Mac Search"
    static let author = "Suhail Akhtar"
    static let tagline = "Find any file on your Mac in milliseconds."
    static let copyright = "© 2026 Suhail Akhtar. MIT License."

    /// The text under the version number in the About window.
    static func credits() -> NSAttributedString {
        let center = NSMutableParagraphStyle()
        center.alignment = .center
        center.paragraphSpacing = 6
        func part(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSAttributedString {
            NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: size, weight: weight),
                .foregroundColor: color, .paragraphStyle: center])
        }
        let out = NSMutableAttributedString()
        out.append(part(tagline + "\n", size: 12))
        out.append(part("Designed and built by ", size: 11, color: .secondaryLabelColor))
        out.append(part(author + "\n", size: 11, weight: .semibold))
        out.append(part("Search by name, type, size, date and folder.\nPress ⌃⌥Space from any app to open it.", size: 11, color: .secondaryLabelColor))
        return out
    }

    @MainActor static func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: fullName,
            .credits: credits(),
            NSApplication.AboutPanelOptionKey(rawValue: "Copyright"): copyright,
        ])
    }
}
