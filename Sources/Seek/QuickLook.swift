import AppKit
import Quartz

/// Space bar preview, the same panel Finder uses.
final class QuickLook: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLook()

    var isVisible: Bool { QLPreviewPanel.sharedPreviewPanelExists() && (QLPreviewPanel.shared()?.isVisible ?? false) }

    @MainActor func toggle() {
        if isVisible { close() } else { show() }
    }

    @MainActor func show() {
        guard AppModel.shared.current != nil, let panel = QLPreviewPanel.shared() else { NSSound.beep(); return }
        UsageStore.shared.noteAction(.preview)
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    @MainActor func close() {
        if isVisible { QLPreviewPanel.shared()?.orderOut(nil) }
    }

    /// Call when the selected file changes.
    @MainActor func refresh() {
        guard isVisible, let panel = QLPreviewPanel.shared() else { return }
        if AppModel.shared.current == nil { close(); return }
        panel.reloadData()
    }

    // MARK: QLPreviewPanelDataSource

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { AppModel.shared.current == nil ? 0 : 1 }
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        MainActor.assumeIsolated {
            guard let h = AppModel.shared.current else { return nil }
            return URL(fileURLWithPath: h.path) as NSURL
        }
    }

    // MARK: QLPreviewPanelDelegate

    /// Arrow keys move through results while the panel is open. Space and Esc close it.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown else { return false }
        return MainActor.assumeIsolated {
            switch event.keyCode {
            case 125: AppModel.shared.move(1); return true
            case 126: AppModel.shared.move(-1); return true
            case 49, 53: close(); AppModel.shared.window?.makeKeyAndOrderFront(nil); return true
            case 36: close(); AppModel.shared.open(); return true
            default: return false
            }
        }
    }
}
