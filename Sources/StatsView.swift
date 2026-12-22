import SwiftUI
import Charts

/// Worked time per day and per week, like Screen Time: the week's total, the change against the week before,
/// a bar per day, a table of the days, and the last 8 weeks. A session counts on the day it started;
/// a running session counts on today with the time worked so far.
struct StatsView: View {
    let url: URL
    @ObservedObject var store: Store
    @State private var sessions: [Session] = []
    @State private var weekOffset = 0        // 0 = this week, -1 = last week, …
    @State private var hoveredDay: Date?
    @State private var hoveredWeek: Date?

    private struct Day: Identifiable { let date: Date; var worked: TimeInterval = 0; var count = 0; var id: Date { date } }
    private struct Week: Identifiable { let start: Date; let worked: TimeInterval; let offset: Int; var id: Date { start } }

    private var cal: Calendar { Calendar.current }

    var body: some View {
        let perDay = self.perDay()
        let days = self.days(weekOffset, perDay)
        let total = days.map(\.worked).reduce(0, +)
        let previous = self.days(weekOffset - 1, perDay).map(\.worked).reduce(0, +)
        let average = total / Double(max(daysCounted(weekOffset), 1))

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                summary(total: total, previous: previous, average: average)
                dayChart(days, average: average)
                dayTable(days)
                Divider()
                weekChart(perDay)
            }
            .padding(20)
        }
        .frame(minWidth: 460, minHeight: 560)
        .task { sessions = await Session.loadInBackground(from: url) }
    }

    // MARK: Parts
    private var header: some View {
        HStack {
            Button { weekOffset -= 1 } label: { Image(systemName: "chevron.left") }
            Text(weekTitle(weekOffset)).font(.headline).frame(minWidth: 200)
            Button { weekOffset += 1 } label: { Image(systemName: "chevron.right") }.disabled(weekOffset >= 0)
            Spacer()
            Button("Reload") { Task { sessions = await Session.loadInBackground(from: url) } }
        }
    }

    private func summary(total: TimeInterval, previous: TimeInterval, average: TimeInterval) -> some View {
        let diff = total - previous
        return HStack(alignment: .firstTextBaseline, spacing: 24) {
            VStack(alignment: .leading, spacing: 2) {
                Text(hm(total)).font(.system(size: 34, weight: .semibold).monospacedDigit())
                Text("worked").font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                Label((diff >= 0 ? "+" : "−") + hm(abs(diff)),
                      systemImage: diff >= 0 ? "arrow.up.right" : "arrow.down.right")
                    .font(.title3.monospacedDigit())
                Text("vs. week before (\(hm(previous)))").font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(hm(average)).font(.title3.monospacedDigit())
                Text("daily average").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// One bar per day; a dashed line marks the daily average. Hover a bar for its value.
    private func dayChart(_ days: [Day], average: TimeInterval) -> some View {
        Chart {
            ForEach(days) { d in
                BarMark(x: .value("Day", d.date, unit: .day), y: .value("Hours", d.worked / 3600), width: .ratio(0.55))
                    .cornerRadius(4)
                    .foregroundStyle(Color.accentColor.opacity(hoveredDay == nil || hoveredDay == d.date ? 1 : 0.35))
                    .annotation(position: .top) {
                        if hoveredDay == d.date {
                            Text("\(hm(d.worked)) · \(d.count) session\(d.count == 1 ? "" : "s")")
                                .font(.caption.monospacedDigit())
                        }
                    }
            }
            if average > 0 {
                RuleMark(y: .value("Average", average / 3600))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .foregroundStyle(.secondary)
                    .annotation(position: .top, alignment: .trailing) {
                        Text("avg \(hm(average))").font(.caption2).foregroundStyle(.secondary)
                    }
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .day)) { _ in AxisValueLabel(format: .dateTime.weekday(.abbreviated), centered: true) }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { v in
                AxisGridLine().foregroundStyle(.quaternary)
                AxisValueLabel { if let h = v.as(Double.self) { Text("\(h, specifier: "%g") h") } }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        guard case .active(let p) = phase,
                              let date: Date = proxy.value(atX: p.x - geo[proxy.plotAreaFrame].origin.x)
                        else { hoveredDay = nil; return }
                        hoveredDay = cal.startOfDay(for: date)
                    }
            }
        }
        .frame(height: 200)
    }

    /// The same numbers as text, so nothing depends on reading the bars.
    private func dayTable(_ days: [Day]) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
            ForEach(days) { d in
                GridRow {
                    Text(d.date.formatted(.dateTime.weekday(.wide).day().month()))
                        .fontWeight(cal.isDateInToday(d.date) ? .semibold : .regular)
                    Text(d.worked > 0 ? hm(d.worked) : "–").monospacedDigit().gridColumnAlignment(.trailing)
                    Text(d.count > 0 ? "\(d.count) session\(d.count == 1 ? "" : "s")" : "")
                        .foregroundStyle(.secondary)
                }
                .font(.callout)
            }
        }
    }

    /// Totals of the last 8 weeks; the week shown above is highlighted. Click a bar to show that week.
    private func weekChart(_ perDay: [Date: Day]) -> some View {
        let weeks = (-7...0).map { o in
            Week(start: weekStart(o), worked: days(o, perDay).map(\.worked).reduce(0, +), offset: o)
        }
        return VStack(alignment: .leading, spacing: 8) {
            Text("Last 8 weeks").font(.headline)
            Chart(weeks) { w in
                BarMark(x: .value("Week", w.start, unit: .weekOfYear), y: .value("Hours", w.worked / 3600), width: .ratio(0.6))
                    .cornerRadius(4)
                    .foregroundStyle(Color.accentColor.opacity(w.offset == weekOffset ? 1 : 0.35))
                    .annotation(position: .top) {
                        if w.offset == weekOffset || hoveredWeek == w.start {
                            Text(hm(w.worked)).font(.caption2.monospacedDigit())
                        }
                    }
            }
            .chartXAxis {
                AxisMarks(values: weeks.map(\.start)) { _ in AxisValueLabel(format: .dateTime.day().month(.abbreviated), centered: true) }
            }
            .chartYAxis {
                AxisMarks(position: .leading) { v in
                    AxisGridLine().foregroundStyle(.quaternary)
                    AxisValueLabel { if let h = v.as(Double.self) { Text("\(h, specifier: "%g") h") } }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            guard case .active(let p) = phase,
                                  let date: Date = proxy.value(atX: p.x - geo[proxy.plotAreaFrame].origin.x)
                            else { hoveredWeek = nil; return }
                            hoveredWeek = cal.dateInterval(of: .weekOfYear, for: date)?.start
                        }
                        .onTapGesture { p in
                            guard let date: Date = proxy.value(atX: p.x - geo[proxy.plotAreaFrame].origin.x),
                                  let w = weeks.first(where: { cal.isDate($0.start, equalTo: date, toGranularity: .weekOfYear) })
                            else { return }
                            weekOffset = w.offset
                        }
                }
            }
            .frame(height: 140)
        }
    }

    // MARK: Data
    /// Worked time and session count per calendar day (session start), plus the running session on today.
    private func perDay() -> [Date: Day] {
        var out: [Date: Day] = [:]
        for s in sessions {
            guard let w = s.totalWorked else { continue }
            let d = cal.startOfDay(for: s.start)
            out[d, default: Day(date: d)].worked += w
            out[d, default: Day(date: d)].count += 1
        }
        if store.phase != .idle {
            let d = cal.startOfDay(for: Date())
            out[d, default: Day(date: d)].worked += store.shownWorked
            out[d, default: Day(date: d)].count += 1
        }
        return out
    }

    private func weekStart(_ offset: Int) -> Date {
        let start = cal.dateInterval(of: .weekOfYear, for: Date())?.start ?? cal.startOfDay(for: Date())
        return cal.date(byAdding: .weekOfYear, value: offset, to: start) ?? start
    }

    private func days(_ offset: Int, _ perDay: [Date: Day]) -> [Day] {
        (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: weekStart(offset)) }
            .map { perDay[$0] ?? Day(date: $0) }
    }

    /// Days the average is taken over: all 7 for past weeks, the days so far (today included) for this week.
    private func daysCounted(_ offset: Int) -> Int {
        guard offset == 0 else { return 7 }
        return (cal.dateComponents([.day], from: weekStart(0), to: cal.startOfDay(for: Date())).day ?? 0) + 1
    }

    private func weekTitle(_ offset: Int) -> String {
        let start = weekStart(offset)
        let end = cal.date(byAdding: .day, value: 6, to: start) ?? start
        let range = "\(start.formatted(.dateTime.day().month())) – \(end.formatted(.dateTime.day().month()))"
        switch offset {
        case 0:  return "This week · " + range
        case -1: return "Last week · " + range
        default: return range
        }
    }

    private func hm(_ s: TimeInterval) -> String {
        let m = Int(s) / 60
        return m < 60 ? "\(m)m" : "\(m / 60)h \(String(format: "%02d", m % 60))m"
    }
}
