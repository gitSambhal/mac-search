import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// A column of the result list.
enum ResultColumn: String, CaseIterable, Identifiable {
    case name, path, kind, size, modified, created
    var id: String { rawValue }

    var title: String {
        switch self {
        case .name: "Name"
        case .path: "Path"
        case .kind: "Type"
        case .size: "Size"
        case .modified: "Date Modified"
        case .created: "Date Created"
        }
    }

    /// The sort that a click on the header starts. Type and Date Created are not in the index, so they cannot sort.
    var sort: SortMode? {
        switch self {
        case .name: .name
        case .path: .path
        case .size: .size
        case .modified: .modified
        case .kind: .kind
        case .created: .created
        }
    }

    /// nil means the column shares the free width.
    var width: CGFloat? {
        switch self {
        case .name, .path: nil
        case .kind: 96
        case .size: 78
        case .modified, .created: 104
        }
    }

    static let defaults: Set<ResultColumn> = [.name, .path, .size, .modified]

    /// Saved as a comma list. A bad or empty value gives the default columns.
    static func decode(_ s: String?) -> Set<ResultColumn> {
        let set = Set((s ?? "").split(separator: ",").compactMap { ResultColumn(rawValue: String($0)) })
        return set.isEmpty ? defaults : set
    }
    static func encode(_ set: Set<ResultColumn>) -> String {
        allCases.filter { set.contains($0) }.map(\.rawValue).joined(separator: ",")
    }
}

/// The text of the Type column, for example "PDF document" or "Folder".
enum KindName {
    private static var cache: [String: String] = [:]
    private static let lock = NSLock()      // the search sorts by type on background threads

    static func of(_ h: Hit) -> String { of(name: h.name, isDir: h.isDir) }

    static func of(name: String, isDir: Bool) -> String {
        if isDir { return name.lowercased().hasSuffix(".app") ? "Application" : "Folder" }
        return label(ext: (name as NSString).pathExtension.lowercased())
    }

    static func label(ext: String) -> String {
        if ext.isEmpty { return "Document" }
        lock.lock(); defer { lock.unlock() }
        if let c = cache[ext] { return c }
        let label = UTType(filenameExtension: ext)?.localizedDescription ?? "\(ext.uppercased()) file"
        let text = label.prefix(1).uppercased() + label.dropFirst()
        cache[ext] = text
        return text
    }
}

/// The menu that shows and hides columns. It serves the header, the toolbar and the menu bar.
struct ColumnMenuItems: View {
    let model = AppModel.shared
    var body: some View {
        ForEach(ResultColumn.allCases) { c in
            let on = model.columns.contains(c)
            let hidden = on && model.listWidth > 0 && !ResultColumn.fitting(model.columns, width: model.listWidth).contains(c)
            Toggle(hidden ? "\(c.title) (widen the window)" : c.title, isOn: Binding(get: { on }, set: { _ in model.toggleColumn(c) }))
                .disabled(on && model.columns.count == 1)      // one column must stay
        }
        Divider()
        Button("Reset Columns") { model.setColumns(ResultColumn.defaults) }
    }
}

extension ResultColumn {
    /// The columns to draw in a list of this width. A narrow window leaves some out, so the name stays readable.
    /// The path goes first, because the location bar shows it for the selected file. The choice is not changed.
    static func fitting(_ chosen: Set<ResultColumn>, width: CGFloat) -> [ResultColumn] {
        var out = allCases.filter { chosen.contains($0) }
        func need() -> CGFloat {
            // 70 is the icon and the outer padding, 10 is the gap before each column.
            70 + out.reduce(0) { $0 + ($1.width ?? ($1 == .name ? 200 : 120)) + 10 }
        }
        for c in [ResultColumn.path, .kind, .created, .modified] where need() > width && out.count > 1 {
            out.removeAll { $0 == c }
        }
        return out
    }
}
