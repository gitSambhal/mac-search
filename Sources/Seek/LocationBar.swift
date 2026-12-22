import SwiftUI
import AppKit

/// One folder in the location trail.
struct Crumb: Equatable, Identifiable {
    let name: String
    let path: String
    var id: String { path }
}

enum Trail {
    /// The folders that lead to a file, from the top down. The home folder is one step called "Home".
    static func folders(of file: String, home: String = NSHomeDirectory()) -> [Crumb] {
        let parent = (file as NSString).deletingLastPathComponent
        var out: [Crumb]
        var rest: Substring
        if parent == home || parent.hasPrefix(home + "/") {
            out = [Crumb(name: "Home", path: home)]
            rest = parent.dropFirst(home.count)
        } else {
            out = [Crumb(name: "Mac", path: "/")]
            rest = parent[...]
        }
        var path = out[0].path
        for part in rest.split(separator: "/") {
            path = (path as NSString).appendingPathComponent(String(part))
            out.append(Crumb(name: String(part), path: path))
        }
        return out
    }

    /// A long trail keeps its top folder and its last three folders. nil marks the folders left out.
    static func short(_ crumbs: [Crumb]) -> [Crumb?] {
        if crumbs.count <= 5 { return crumbs }
        return [crumbs[0], nil] + crumbs.suffix(3)
    }
}

/// Where the selected file is. A click on a folder opens it in Finder.
struct LocationTrail: View {
    let file: String
    var onOpen: () -> Void = {}
    var onSearchIn: ((String) -> Void)? = nil

    var body: some View {
        let all = Trail.folders(of: file)
        ViewThatFits(in: .horizontal) {
            row(Trail.short(all)).fixedSize()
            row([nil] + all.suffix(2)).fixedSize()
            row(all.suffix(1).map { $0 })          // the last resort can cut the name
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help((file as NSString).deletingLastPathComponent)
    }

    private func row(_ crumbs: [Crumb?]) -> some View {
        HStack(spacing: 2) {
            ForEach(Array(crumbs.enumerated()), id: \.offset) { i, c in
                if i > 0 {
                    Image(systemName: "chevron.compact.right").font(.system(size: 11)).foregroundStyle(Color.faint)
                }
                if let c { CrumbButton(crumb: c, onOpen: onOpen, onSearchIn: onSearchIn) }
                else { Text("…").font(.system(size: 12)).foregroundStyle(Color.soft) }
            }
        }
    }
}

private struct CrumbButton: View {
    let crumb: Crumb
    let onOpen: () -> Void
    let onSearchIn: ((String) -> Void)?
    @State private var hover = false

    var body: some View {
        Button {
            NSWorkspace.shared.open(URL(fileURLWithPath: crumb.path))
            onOpen()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "folder").font(.system(size: 10))
                Text(crumb.name).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
            }
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(hover ? 0.1 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("Open \(crumb.path) in Finder")
        .contextMenu {
            if let onSearchIn { Button("Search in This Folder") { onSearchIn(crumb.path) } }
            Button("Copy Folder Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(crumb.path, forType: .string)
            }
        }
    }
}

/// An action with its keyboard shortcut drawn as a key.
struct KeyAction: View {
    let title: String
    let key: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title).font(.system(size: 11.5))
                Text(key).font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(0.09)))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
    }
}

/// A file name with the typed words marked.
enum Highlight {
    static func name(_ name: String, terms: [String], size: CGFloat, fill: Color) -> AttributedString {
        var a = AttributedString(name)
        for t in terms where !t.isEmpty {
            var from = name.startIndex
            while from < name.endIndex,
                  let r = name.range(of: t, options: [.caseInsensitive, .diacriticInsensitive], range: from..<name.endIndex) {
                if let lo = AttributedString.Index(r.lowerBound, within: a), let hi = AttributedString.Index(r.upperBound, within: a) {
                    a[lo..<hi].font = .system(size: size, weight: .bold)
                    a[lo..<hi].backgroundColor = fill
                }
                from = r.upperBound
            }
        }
        return a
    }
}
