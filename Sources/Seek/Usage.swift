import Foundation
import Observation

/// Counts for one local day. It holds numbers only: no search text, file names or paths.
struct DayUsage: Codable, Equatable {
    var searches = 0
    var hours = Array(repeating: 0, count: 24)
    var categories: [String: Int] = [:]
    var opens = 0
    var reveals = 0
    var previews = 0
    var copies = 0
}

enum UsageAction { case open, reveal, preview, copy }

/// The numbers for a set of days.
struct UsageTotals: Equatable {
    var searches = 0, opens = 0, reveals = 0, previews = 0, copies = 0
    var hours = Array(repeating: 0, count: 24)
    var categories: [String: Int] = [:]

    mutating func add(_ d: DayUsage) {
        searches += d.searches; opens += d.opens; reveals += d.reveals; previews += d.previews; copies += d.copies
        for (i, n) in d.hours.prefix(24).enumerated() { hours[i] += n }
        for (k, n) in d.categories { categories[k, default: 0] += n }
    }
}

enum UsageRange: String, CaseIterable, Identifiable {
    case week, month, year
    var id: String { rawValue }
    var title: String { ["week": "7 days", "month": "30 days", "year": "12 months"][rawValue]! }
    /// One bar is a day, or a month in the year view.
    var monthly: Bool { self == .year }
    var bars: Int { self == .week ? 7 : (self == .month ? 30 : 12) }
}

struct UsageBar: Identifiable, Equatable {
    let date: Date
    let searches: Int
    var id: Date { date }
}

/// Counts searches and what happens after them, and keeps the counts in a small file on this Mac.
///
/// A search is counted when the typed text stays the same for a short time, or at once when the
/// user acts on a result. More or fewer letters of the same words are still the same search.
@MainActor @Observable
final class UsageStore {
    static let shared = UsageStore(file: UsageStore.defaultFile)

    /// nil under tests, so that a test run never changes the real counts.
    static var defaultFile: URL? {
        if NSClassFromString("XCTestCase") != nil { return nil }
        return Persistence.url.deletingLastPathComponent().appendingPathComponent("usage.json")
    }

    private(set) var days: [String: DayUsage] = [:]
    /// Goes up when the calendar day changes, so an open window draws again.
    var dayTick = 0

    @ObservationIgnored private let file: URL?
    @ObservationIgnored let calendar: Calendar
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let settle: TimeInterval
    @ObservationIgnored private var pending: (text: String, category: String)?
    @ObservationIgnored private var counted: String?
    @ObservationIgnored private var countedAt: (day: String, category: String)?    // where the count went
    @ObservationIgnored private var countTimer: Task<Void, Never>?
    @ObservationIgnored private var saveTimer: Task<Void, Never>?

    init(file: URL?, calendar: Calendar = .current, settle: TimeInterval = 1.0, now: @escaping () -> Date = Date.init) {
        self.file = file
        self.calendar = calendar
        self.settle = settle
        self.now = now
        if let file, let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode([String: DayUsage].self, from: data) {
            days = saved
        }
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dayTick += 1 }
        }
    }

    // MARK: recording

    func noteQuery(_ text: String, category: Category) {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        countTimer?.cancel()
        if t.isEmpty { pending = nil; counted = nil; countedAt = nil; return }
        pending = (t, category.rawValue)
        countTimer = Task { [weak self, settle] in
            try? await Task.sleep(nanoseconds: UInt64(settle * 1e9))
            if !Task.isCancelled { self?.flush() }
        }
    }

    /// The box is new, for example the quick search panel opened again.
    func newSearch() {
        flush()
        counted = nil
        countedAt = nil
    }

    /// The user picked another type for the text in the box. It is the same search.
    func noteCategory(_ category: Category) {
        if pending != nil { pending?.category = category.rawValue } else { move(to: category.rawValue) }
    }

    private func move(to category: String) {
        guard let at = countedAt, at.category != category, var d = days[at.day] else { return }
        d.categories[at.category, default: 0] -= 1
        if d.categories[at.category] == 0 { d.categories[at.category] = nil }
        d.categories[category, default: 0] += 1
        days[at.day] = d
        countedAt = (at.day, category)
        scheduleSave()
    }

    /// Counts the text that waits, if it is a new search.
    func flush() {
        countTimer?.cancel()
        guard let p = pending else { return }
        pending = nil
        if let c = counted, c.hasPrefix(p.text) || p.text.hasPrefix(c) {
            // Fewer letters keep the longer text, so that other words after it count as a new search.
            if p.text.hasPrefix(c) { counted = p.text }
            move(to: p.category)
            return
        }
        counted = p.text
        countedAt = (key(now()), p.category)
        let hour = calendar.component(.hour, from: now())
        change { d in
            d.searches += 1
            if d.hours.indices.contains(hour) { d.hours[hour] += 1 }
            d.categories[p.category, default: 0] += 1
        }
    }

    func noteAction(_ a: UsageAction) {
        flush()
        change { d in
            switch a {
            case .open: d.opens += 1
            case .reveal: d.reveals += 1
            case .preview: d.previews += 1
            case .copy: d.copies += 1
            }
        }
    }

    func reset() {
        countTimer?.cancel()
        pending = nil
        counted = nil
        countedAt = nil
        days = [:]
        save()
    }

    private func change(_ body: (inout DayUsage) -> Void) {
        var d = days[key(now())] ?? DayUsage()
        body(&d)
        days[key(now())] = d
        scheduleSave()
    }

    private func scheduleSave() {
        saveTimer?.cancel()
        saveTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let self, let file = self.file else { return }
            let days = self.days                                      // a copy, so the write needs no lock
            Task.detached(priority: .utility) { Self.write(days, to: file) }
        }
    }

    func save() {
        if let file { Self.write(days, to: file) }
    }

    nonisolated private static func write(_ days: [String: DayUsage], to file: URL) {
        guard let data = try? JSONEncoder().encode(days) else { return }
        let tmp = file.appendingPathExtension("tmp")
        guard FileManager.default.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        _ = rename(tmp.path, file.path)            // replaces the old file in one step
        var res = URLResourceValues(); res.isExcludedFromBackup = true
        var f = file; try? f.setResourceValues(res)
    }

    // MARK: reading

    func key(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private func totals(where keep: (String) -> Bool) -> UsageTotals {
        var t = UsageTotals()
        for (k, d) in days where keep(k) { t.add(d) }
        return t
    }

    var today: UsageTotals { let k = key(now()); return totals { $0 == k } }
    var thisMonth: UsageTotals { let m = key(now()).prefix(7); return totals { $0.hasPrefix(m) } }
    var allTime: UsageTotals { totals { _ in true } }
    var lastSevenDays: UsageTotals { totals(of: .week) }

    /// The first day with a count.
    var since: Date? {
        guard let k = days.keys.min() else { return nil }
        let p = k.split(separator: "-").compactMap { Int($0) }
        return p.count == 3 ? calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2])) : nil
    }

    /// The first day of each bar of a range, oldest first.
    private func starts(_ r: UsageRange) -> [Date] {
        let unit: Calendar.Component = r.monthly ? .month : .day
        let end = r.monthly
            ? calendar.date(from: calendar.dateComponents([.year, .month], from: now()))!
            : calendar.startOfDay(for: now())
        return (0..<r.bars).reversed().compactMap { calendar.date(byAdding: unit, value: -$0, to: end) }
    }

    /// One bar for each day or month of the range. Days without a search are zero.
    func bars(_ r: UsageRange) -> [UsageBar] {
        starts(r).map { d in
            let k = key(d)
            let n = r.monthly ? totals { $0.hasPrefix(k.prefix(7)) }.searches : days[k]?.searches ?? 0
            return UsageBar(date: d, searches: n)
        }
    }

    func totals(of r: UsageRange) -> UsageTotals {
        guard let first = starts(r).first else { return UsageTotals() }
        let from = key(first), to = key(now())
        return totals { $0 >= from && $0 <= to }
    }
}
