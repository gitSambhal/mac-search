import SwiftUI
import AppKit
import Charts

// MARK: - Chart colours

/// Bars need a contrast of 3:1 against the window. The accents were made for white text on top,
/// so some are too close to their own background. Those are moved toward white or black.
enum ChartColor {
    static func luminance(_ c: NSColor) -> Double {
        guard let s = c.usingColorSpace(.sRGB) else { return 0 }
        func lin(_ v: CGFloat) -> Double { v <= 0.04045 ? Double(v) / 12.92 : pow((Double(v) + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(s.redComponent) + 0.7152 * lin(s.greenComponent) + 0.0722 * lin(s.blueComponent)
    }

    static func contrast(_ a: NSColor, _ b: NSColor) -> Double {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    static func readable(_ accent: NSColor, on background: NSColor) -> NSColor {
        let toward: NSColor = luminance(background) < 0.2 ? .white : .black
        var c = accent.usingColorSpace(.sRGB) ?? accent
        var step = 0
        while contrast(c, background) < 3 && step < 20 {
            step += 1
            c = c.blended(withFraction: 0.1, of: toward) ?? toward
        }
        return c
    }

    static func bars(for theme: AppTheme) -> Color {
        guard let w = theme.wash else { return theme.accent }
        return Color(nsColor: readable(NSColor(theme.accent), on: NSColor(w.0)))
    }
}

// MARK: - Window

/// The Usage window. AppKit hosts it, so every menu and button can open it.
@MainActor
final class UsageWindow {
    static let shared = UsageWindow()
    private var window: NSWindow?
    private var closing: NSObjectProtocol?
    var isLoaded: Bool { window != nil }

    /// The window and its charts are built when they are needed and released when the window closes,
    /// so they cost nothing the rest of the time.
    private func release() {
        if let closing { NotificationCenter.default.removeObserver(closing) }
        closing = nil
        window?.contentView = nil
        window = nil
    }

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 820),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            w.title = "Usage"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: ThemedRoot { UsageView(store: UsageStore.shared) })
            w.contentMinSize = NSSize(width: 560, height: 480)
            w.center()
            window = w
            closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.release() }
            }
        }
        UsageStore.shared.flush()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

// MARK: - View

struct UsageView: View {
    let store: UsageStore
    @Environment(\.appTheme) private var theme
    @State var range: UsageRange = .month
    @State private var picked: Date?
    @State private var confirmReset = false

    var body: some View {
        let _ = store.dayTick
        let all = store.allTime
        let t = store.totals(of: range)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                tiles(all)
                if all.searches == 0 && all.opens + all.reveals + all.previews + all.copies == 0 {
                    empty
                } else {
                    Picker("Period", selection: $range) {
                        ForEach(UsageRange.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    searchesChart(t)
                    HStack(alignment: .top, spacing: 14) {
                        hoursChart(t)
                        typesChart(t)
                    }
                    actions(t)
                }
                footer
            }
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.wash.map { $0.0 } ?? Color(nsColor: .windowBackgroundColor))
        .onChange(of: range) { _, _ in picked = nil }
    }

    // MARK: parts

    private func tiles(_ all: UsageTotals) -> some View {
        HStack(alignment: .top, spacing: 14) {
            tile("Today", store.today.searches)
            tile("Last 7 days", store.lastSevenDays.searches)
            tile("This month", store.thisMonth.searches)
            tile("All time", all.searches,
                 note: store.since.map { "Since \($0.formatted(date: .abbreviated, time: .omitted))" })
        }
    }

    private func tile(_ title: String, _ value: Int, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12)).foregroundStyle(Color.soft)
            Text(value.formatted()).font(.system(size: 30, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.5)
            Text(note ?? (value == 1 ? "search" : "searches")).font(.system(size: 11)).foregroundStyle(Color.soft).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .accessibilityElement(children: .combine)
    }

    private var empty: some View {
        VStack(spacing: 6) {
            Image(systemName: "chart.bar").font(.system(size: 34, weight: .light)).foregroundStyle(Color.faint)
            Text("No searches counted yet").font(.system(size: 15, weight: .semibold))
            Text("Search for a file, and the charts appear here.").font(.system(size: 12)).foregroundStyle(Color.soft)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 60).card()
    }

    private func barDate(_ d: Date) -> String {
        range.monthly ? d.formatted(.dateTime.month(.wide).year()) : d.formatted(.dateTime.weekday(.abbreviated).day().month())
    }

    /// Every bar gets a label, except in the 30 day view, which labels each seventh day back from today.
    private func labelDates(_ bars: [UsageBar], _ unit: Calendar.Component) -> [Date] {
        let step = range == .month ? 7 : 1
        return bars.reversed().enumerated().filter { $0.offset % step == 0 }.map { item in
            let start = item.element.date
            let end = store.calendar.date(byAdding: unit, value: 1, to: start) ?? start
            return start.addingTimeInterval(end.timeIntervalSince(start) / 2)
        }
    }

    private func searchesChart(_ t: UsageTotals) -> some View {
        let bars = store.bars(range)
        let unit: Calendar.Component = range.monthly ? .month : .day
        let hit = picked.flatMap { p in bars.first { store.calendar.isDate($0.date, equalTo: p, toGranularity: unit) } }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Searches").font(.system(size: 14, weight: .semibold))
                Spacer()
                Text(hit.map { "\(barDate($0.date)): \($0.searches.formatted())" } ?? "\(t.searches.formatted()) in \(range.title)")
                    .font(.system(size: 12).monospacedDigit()).foregroundStyle(Color.soft)
            }
            Chart(bars) { b in
                BarMark(x: .value("Date", b.date, unit: unit), y: .value("Searches", b.searches))
                    .foregroundStyle(ChartColor.bars(for: theme))
                    .opacity(hit == nil || hit == b ? 1 : 0.45)
                    .cornerRadius(3)
                    .accessibilityLabel(barDate(b.date))
                    .accessibilityValue("\(b.searches) searches")
            }
            .chartXSelection(value: $picked)
            .chartXAxis {
                // A tick in the middle of a bar, so that each label sits under its own bar.
                AxisMarks(values: labelDates(bars, unit)) { _ in
                    AxisValueLabel(format: range.monthly ? .dateTime.month(.abbreviated)
                                   : (range == .week ? .dateTime.weekday(.abbreviated) : .dateTime.day().month(.abbreviated)),
                                   anchor: .top, collisionResolution: .disabled)
                        .foregroundStyle(Color.soft)
                }
            }
            .countAxis(max: bars.map(\.searches).max() ?? 0)
            .frame(height: 165)
        }
        .card()
    }

    private func hoursChart(_ t: UsageTotals) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Time of day").font(.system(size: 14, weight: .semibold))
            Chart(Array(t.hours.enumerated()), id: \.offset) { h, n in
                BarMark(x: .value("Hour", h), y: .value("Searches", n), width: .fixed(7))
                    .foregroundStyle(ChartColor.bars(for: theme))
                    .cornerRadius(2)
                    .accessibilityLabel("\(h):00")
                    .accessibilityValue("\(n) searches")
            }
            .chartXScale(domain: -2.5...24)
            .chartXAxis {
                AxisMarks(values: [0, 6, 12, 18]) { v in
                    AxisValueLabel(anchor: .top, collisionResolution: .disabled) { if let h = v.as(Int.self) { Text("\(h):00").foregroundStyle(Color.soft) } }
                }
            }
            .countAxis(max: t.hours.max() ?? 0)
            .frame(height: 130)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func typesChart(_ t: UsageTotals) -> some View {
        let all = Category.allCases.map { (name: $0 == .all ? "Any type" : $0.title, n: t.categories[$0.rawValue] ?? 0) }
            .filter { $0.n > 0 }.sorted { $0.n > $1.n }
        // Five bars fit. The rest are added up, so that no search is lost.
        let rows = all.count <= 5 ? all : all.prefix(4) + [(name: "Other", n: all.dropFirst(4).reduce(0) { $0 + $1.n })]
        return VStack(alignment: .leading, spacing: 10) {
            Text("Search type").font(.system(size: 14, weight: .semibold))
            if rows.isEmpty {
                Text("No searches in this period.").font(.system(size: 12)).foregroundStyle(Color.soft)
                    .frame(maxWidth: .infinity, minHeight: 130)
            } else {
                Chart(rows, id: \.name) { r in
                    BarMark(x: .value("Searches", r.n), y: .value("Type", r.name), height: .fixed(14))
                        .foregroundStyle(ChartColor.bars(for: theme))
                        .cornerRadius(3)
                        .annotation(position: .trailing, spacing: 6) {
                            Text(r.n.formatted()).font(.system(size: 11).monospacedDigit()).foregroundStyle(Color.soft)
                        }
                }
                .chartXScale(domain: 0...Double(rows.map(\.n).max() ?? 1) * 1.2)
                .chartXAxis(.hidden)
                .chartYAxis {
                    AxisMarks(preset: .extended, position: .leading) { _ in
                        AxisValueLabel().foregroundStyle(Color.primary)
                    }
                }
                .frame(height: min(130, CGFloat(rows.count) * 26))
                .frame(height: 130, alignment: .top)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func actions(_ t: UsageTotals) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What you did with the results").font(.system(size: 14, weight: .semibold))
            HStack {
                stat("Opened", t.opens)
                stat("Shown in Finder", t.reveals)
                stat("Previewed", t.previews)
                stat("Copied", t.copies)
            }
        }
        .card()
    }

    private func stat(_ title: String, _ n: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(n.formatted()).font(.system(size: 20, weight: .semibold))
            Text(title).font(.system(size: 11)).foregroundStyle(Color.soft)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var footer: some View {
        HStack {
            Text("Counts stay on this Mac. Search text is not saved.").font(.system(size: 11)).foregroundStyle(Color.soft)
            Spacer()
            Button("Reset Usage…") { confirmReset = true }
                .controlSize(.small)
                .disabled(store.days.isEmpty)
                .confirmationDialog("Remove all usage counts?", isPresented: $confirmReset) {
                    Button("Remove Counts", role: .destructive) { store.reset() }
                } message: {
                    Text("This removes every count from this Mac. You cannot undo it.")
                }
        }
    }
}

private extension View {
    func card() -> some View {
        padding(14)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    /// A count axis with whole numbers and quiet grid lines.
    func countAxis(max: Int) -> some View {
        chartYScale(domain: 0...Swift.max(4, max))
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                    AxisGridLine().foregroundStyle(Color.primary.opacity(0.1))
                    AxisValueLabel().foregroundStyle(Color.soft)
                }
            }
    }
}
