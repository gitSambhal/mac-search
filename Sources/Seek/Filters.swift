import SwiftUI
import AppKit

/// The values of the filter form. It turns into query text (`render`) and back (`split`),
/// so the form and the search field always show the same filters.
struct FilterSpec: Equatable {
    enum Kind: String, CaseIterable, Identifiable {
        case any, files, folders
        var id: String { rawValue }
        var title: String { ["any": "Anything", "files": "Files", "folders": "Folders"][rawValue]! }
    }
    enum SizeMode: String, CaseIterable, Identifiable {
        case any, larger, smaller, between
        var id: String { rawValue }
        var title: String { ["any": "Any size", "larger": "Larger than", "smaller": "Smaller than", "between": "Between"][rawValue]! }
    }
    enum Unit: String, CaseIterable, Identifiable {
        case kb, mb, gb
        var id: String { rawValue }
        var title: String { rawValue.uppercased() }
    }
    enum When: String, CaseIterable, Identifiable {
        case any, today, yesterday, last7days, last30days, thismonth, thisyear
        var id: String { rawValue }
        var title: String {
            ["any": "Any time", "today": "Today", "yesterday": "Yesterday", "last7days": "Last 7 days",
             "last30days": "Last 30 days", "thismonth": "This month", "thisyear": "This year"][rawValue]!
        }
    }

    var words = ""          // name words and any query text the form does not own
    var exclude = ""        // words the name must not contain
    var kind: Kind = .any
    var types = ""          // file types, for example "pdf, png"
    var sizeMode: SizeMode = .any
    var sizeA = ""
    var unitA: Unit = .mb
    var sizeB = ""
    var unitB: Unit = .mb
    var when: When = .any
    var folder = ""
    var matchCase = false
    var wholeWord = false

    /// How many filters are set. Name words do not count.
    var activeCount: Int {
        var n = 0
        if !exclude.trimmingCharacters(in: .whitespaces).isEmpty { n += 1 }
        if kind != .any { n += 1 }
        if !cleanTypes.isEmpty { n += 1 }
        if sizeToken != nil { n += 1 }
        if when != .any { n += 1 }
        if !folder.isEmpty { n += 1 }
        if matchCase { n += 1 }
        if wholeWord { n += 1 }
        return n
    }

    // MARK: form to query text

    private static func quote(_ token: String) -> String { token.contains(" ") ? "\"\(token)\"" : token }

    private static func number(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard let v = Double(t), v >= 0, v.isFinite else { return nil }
        return v == v.rounded() && v < 1e12 ? String(Int64(v)) : String(v)
    }

    private var cleanTypes: [String] {
        types.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == " " })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".* ")).lowercased() }
            .filter { !$0.isEmpty && !$0.contains(":") && !$0.contains("/") }
    }

    private var sizeToken: String? {
        guard let a = Self.number(sizeA) else { return nil }
        switch sizeMode {
        case .any: return nil
        case .larger: return "size:>\(a)\(unitA.rawValue)"
        case .smaller: return "size:<\(a)\(unitA.rawValue)"
        case .between:
            guard let b = Self.number(sizeB) else { return nil }
            return "size:\(a)\(unitA.rawValue)..\(b)\(unitB.rawValue)"
        }
    }

    /// The full query text for the search field.
    func render() -> String {
        var out: [String] = []
        let w = words.trimmingCharacters(in: .whitespaces)
        if !w.isEmpty { out.append(w) }
        for t in Query.tokens(exclude) { out.append("-" + Self.quote(t)) }
        switch kind {
        case .any: break
        case .files: out.append("kind:file")
        case .folders: out.append("kind:folder")
        }
        if !cleanTypes.isEmpty { out.append("ext:" + cleanTypes.joined(separator: ",")) }
        if let s = sizeToken { out.append(s) }
        if when != .any { out.append("dm:" + when.rawValue) }
        if !folder.isEmpty {
            var p = folder
            let home = NSHomeDirectory()
            if p == home { p = "~" } else if p.hasPrefix(home + "/") { p = "~" + p.dropFirst(home.count) }
            out.append(Self.quote("in:" + p))
        }
        if matchCase { out.append("case:") }
        if wholeWord { out.append("word:") }
        return out.joined(separator: " ")
    }

    // MARK: query text to form

    /// Takes the filters out of a query. Text the form cannot show stays in `words`.
    static func split(_ query: String) -> FilterSpec {
        var f = FilterSpec()
        var rest: [String] = []
        var exts: [String] = []
        var excl: [String] = []

        func sizePart(_ s: String) -> (String, Unit)? {
            let units = Unit.allCases.map(\.rawValue)
            for u in units where s.hasSuffix(u) {
                let n = String(s.dropLast(u.count))
                if number(n) != nil { return (n, Unit(rawValue: u)!) }
            }
            return nil
        }

        for tok in Query.tokens(query) {
            let low = Query.norm(tok)
            if low.hasPrefix("ext:") { exts += String(low.dropFirst(4)).split(whereSeparator: { $0 == "," || $0 == ";" }).map(String.init); continue }
            if low.hasPrefix("*.") && !low.dropFirst(2).contains("*") && !low.dropFirst(2).contains("?") { exts.append(String(low.dropFirst(2))); continue }
            if low == "kind:folder" || low == "kind:dir" { f.kind = .folders; continue }
            if low == "kind:file" { f.kind = .files; continue }
            if low == "case:" { f.matchCase = true; continue }
            if low == "word:" { f.wholeWord = true; continue }
            if low.hasPrefix("size:") && f.sizeMode == .any {
                let v = String(low.dropFirst(5))
                if let r = v.range(of: "..") {
                    if let a = sizePart(String(v[..<r.lowerBound])), let b = sizePart(String(v[r.upperBound...])) {
                        f.sizeMode = .between; f.sizeA = a.0; f.unitA = a.1; f.sizeB = b.0; f.unitB = b.1; continue
                    }
                } else if v.hasPrefix(">") || v.hasPrefix("<"), !v.hasPrefix(">="), !v.hasPrefix("<="),
                          let a = sizePart(String(v.dropFirst())) {
                    f.sizeMode = v.hasPrefix(">") ? .larger : .smaller; f.sizeA = a.0; f.unitA = a.1; continue
                }
            }
            if (low.hasPrefix("dm:") || low.hasPrefix("datemodified:")) && f.when == .any,
               let i = low.firstIndex(of: ":"), let w = When(rawValue: String(low[low.index(after: i)...])), w != .any {
                f.when = w; continue
            }
            if low.hasPrefix("in:") && f.folder.isEmpty {
                var p = String(tok.dropFirst(3))
                if p.hasPrefix("~") { p = NSHomeDirectory() + p.dropFirst() }
                if !p.isEmpty { f.folder = p; continue }
            }
            if tok.hasPrefix("-") && tok.count > 1 {
                let body = String(tok.dropFirst())
                let l = Query.norm(body)
                let isOperator = ["ext:", "kind:", "in:", "size:", "dm:", "regex:", "content:", "path:", "case:", "word:"].contains { l.hasPrefix($0) }
                if !isOperator && !body.contains("/") { excl.append(quote(body)); continue }
            }
            rest.append(quote(tok))
        }
        f.words = rest.joined(separator: " ")
        f.exclude = excl.joined(separator: " ")
        f.types = exts.joined(separator: ", ")
        return f
    }
}

// MARK: - Form

struct FilterButton: View {
    let model = AppModel.shared
    @State private var shown = false
    @State private var spec = FilterSpec()

    var body: some View {
        let n = FilterSpec.split(model.query).activeCount
        Button {
            spec = FilterSpec.split(model.query)
            shown.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "line.3.horizontal.decrease.circle" + (n > 0 ? ".fill" : ""))
                Text(n > 0 ? "Filters \(n)" : "Filters")
            }
            .font(.system(size: 12))
            .foregroundStyle(Color.primary.opacity(n > 0 ? 1 : 0.8))
            .fontWeight(n > 0 ? .semibold : .regular)
        }
        .buttonStyle(.plain)
        .keyboardShortcut("f", modifiers: [.command, .option])
        .help("Build a search with a form (⌥⌘F)")
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            FilterForm(spec: $spec) { shown = false }
        }
    }
}

struct FilterForm: View {
    @Binding var spec: FilterSpec
    let close: () -> Void
    let model = AppModel.shared

    private func apply() { model.setQuery(spec.render()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Search filters").font(.headline)

            row("Name has") {
                TextField("words in the name", text: $spec.words).textFieldStyle(.roundedBorder)
            }
            row("Name has not") {
                TextField("words to leave out", text: $spec.exclude).textFieldStyle(.roundedBorder)
            }
            row("Show") {
                Picker("", selection: $spec.kind) {
                    ForEach(FilterSpec.Kind.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            row("File types") {
                HStack(spacing: 6) {
                    TextField("pdf, png, docx", text: $spec.types).textFieldStyle(.roundedBorder)
                    Menu {
                        ForEach(Category.allCases.filter { !$0.exts.isEmpty && $0 != .apps }) { c in
                            Button(c.title) { spec.types = c.exts.joined(separator: ", ") }
                        }
                        Divider()
                        Button("Clear") { spec.types = "" }
                    } label: { Image(systemName: "list.bullet") }
                    .menuStyle(.borderlessButton).fixedSize()
                }
            }
            row("Size") {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("", selection: $spec.sizeMode) {
                        ForEach(FilterSpec.SizeMode.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                    if spec.sizeMode != .any {
                        HStack(spacing: 6) {
                            TextField("0", text: $spec.sizeA).textFieldStyle(.roundedBorder).frame(width: 64)
                            unitPicker($spec.unitA)
                            if spec.sizeMode == .between {
                                Text("and")
                                TextField("0", text: $spec.sizeB).textFieldStyle(.roundedBorder).frame(width: 64)
                                unitPicker($spec.unitB)
                            }
                        }
                    }
                }
            }
            row("Modified") {
                Picker("", selection: $spec.when) {
                    ForEach(FilterSpec.When.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            row("Folder") {
                HStack(spacing: 6) {
                    Text(spec.folder.isEmpty ? "Everywhere" : (spec.folder as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(spec.folder.isEmpty ? Color.soft : Color.primary)
                    Spacer(minLength: 4)
                    Menu("Choose") {
                        ForEach(["Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music"], id: \.self) { n in
                            Button(n) { spec.folder = NSHomeDirectory() + "/" + n }
                        }
                        Button("Other…") { chooseFolder() }
                        if !spec.folder.isEmpty { Divider(); Button("Everywhere") { spec.folder = "" } }
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                }
            }
            HStack(spacing: 16) {
                Toggle("Match case", isOn: $spec.matchCase)
                Toggle("Whole word", isOn: $spec.wholeWord)
            }
            .toggleStyle(.checkbox)
            .padding(.leading, 92)

            Divider()
            HStack {
                Button("Reset") { spec = FilterSpec(); }
                Spacer()
                Text("Results update as you type").font(.caption).foregroundStyle(Color.soft)
                Button("Done") { close(); model.focusSearch() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 400)
        .onChange(of: spec) { _, _ in apply() }
    }

    private func unitPicker(_ b: Binding<FilterSpec.Unit>) -> some View {
        Picker("", selection: b) { ForEach(FilterSpec.Unit.allCases) { Text($0.title).tag($0) } }
            .labelsHidden().fixedSize()
    }

    private func row<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).foregroundStyle(Color.soft).frame(width: 84, alignment: .trailing)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 12))
    }

    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = false
        p.prompt = "Choose"
        if p.runModal() == .OK, let u = p.url { spec.folder = u.path }
    }
}
