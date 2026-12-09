import SwiftUI
import Charts

struct BTCChartView: View {
    @ObservedObject var statsService: StatsService
    var chartHeight: CGFloat = 140
    @State private var selectedDate: Date? = nil
    @Environment(\.colorScheme) private var colorScheme

    private var data: [StatsService.ChartPoint] { statsService.chartData }

    private var isUp: Bool {
        guard let first = data.first?.price, let last = data.last?.price else { return true }
        return last >= first
    }

    private var lineColor: Color { TrendTone.color(up: isUp, scheme: colorScheme) }

    private var minPrice: Double { (data.map(\.price).min() ?? 0) * 0.998 }
    private var maxPrice: Double { (data.map(\.price).max() ?? 100_000) * 1.002 }

    private var highPoint: StatsService.ChartPoint? { data.max(by: { $0.price < $1.price }) }
    private var lowPoint: StatsService.ChartPoint? { data.min(by: { $0.price < $1.price }) }

    private func shortPrice(_ v: Double) -> String { AppCurrency.current.formatShort(v) }

    // Shift the label inward when its point sits near the chart's left/right
    // edge, so the text isn't clipped by the chart frame.
    private func edgeAwarePosition(for date: Date, vertical: AnnotationPosition) -> AnnotationPosition {
        guard let first = data.first?.date, let last = data.last?.date, last > first else { return vertical }
        let f = date.timeIntervalSince(first) / last.timeIntervalSince(first)
        if f > 0.85 { return vertical == .top ? .topLeading : .bottomLeading }
        if f < 0.15 { return vertical == .top ? .topTrailing : .bottomTrailing }
        return vertical
    }

    private var selectedPoint: StatsService.ChartPoint? {
        guard let selectedDate else { return nil }
        return data.min(by: {
            abs($0.date.timeIntervalSince(selectedDate)) < abs($1.date.timeIntervalSince(selectedDate))
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Price History")
                        .font(.system(.caption2, weight: .medium))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                        .tracking(0.3)
                    if let point = selectedPoint {
                        Text(BitcoinPrice(usd: point.price, timestamp: point.date).formatted)
                            .font(.system(.title3, design: .rounded, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        Text(point.date, style: .time)
                            .font(.system(.caption2, weight: .medium))
                            .foregroundStyle(.secondary)
                            .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.15), value: selectedPoint?.id)

                Spacer()

                HStack(spacing: 1) {
                    ForEach(StatsService.ChartRange.allCases, id: \.self) { range in
                        Button {
                            Task { await statsService.fetchChart(range: range) }
                        } label: {
                            Text(range.rawValue)
                                .font(.system(.caption2, weight: statsService.chartRange == range ? .bold : .regular))
                                .foregroundStyle(statsService.chartRange == range ? Color.orange : Color.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 4)
                                .background {
                                    if statsService.chartRange == range {
                                        Capsule().fill(Color.orange.opacity(colorScheme == .dark ? 0.24 : 0.18))
                                    }
                                }
                                // Full 44pt-tall tap target (the pill stays
                                // small). Width is 36pt so all six ranges plus
                                // the title still fit on a 375pt-wide iPhone.
                                .frame(minWidth: 36, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if data.isEmpty {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
                    .frame(height: chartHeight)
                    .overlay(ProgressView().tint(.orange))
            } else {
                Chart {
                    ForEach(data) { point in
                        AreaMark(
                            x: .value("Time", point.date),
                            yStart: .value("Base", minPrice),
                            yEnd: .value("Price", point.price)
                        )
                        .foregroundStyle(lineColor.opacity(0.12))
                        .interpolationMethod(.monotone)

                        LineMark(
                            x: .value("Time", point.date),
                            y: .value("Price", point.price)
                        )
                        .foregroundStyle(lineColor)
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    }

                    // Subtle high/low markers so the chart is readable at a glance
                    if let high = highPoint {
                        PointMark(
                            x: .value("Time", high.date),
                            y: .value("Price", high.price)
                        )
                        .foregroundStyle(Color.primary.opacity(0.55))
                        .symbolSize(18)
                        .annotation(position: edgeAwarePosition(for: high.date, vertical: .top), spacing: 2,
                                    overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                            Text(shortPrice(high.price))
                                .font(.system(.caption2, design: .rounded, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(Color.primary.opacity(0.72))
                        }
                    }
                    if let low = lowPoint {
                        PointMark(
                            x: .value("Time", low.date),
                            y: .value("Price", low.price)
                        )
                        .foregroundStyle(Color.primary.opacity(0.55))
                        .symbolSize(18)
                        .annotation(position: edgeAwarePosition(for: low.date, vertical: .bottom), spacing: 2,
                                    overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                            Text(shortPrice(low.price))
                                .font(.system(.caption2, design: .rounded, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(Color.primary.opacity(0.72))
                        }
                    }

                    if let selected = selectedPoint {
                        RuleMark(x: .value("Selected", selected.date))
                            .foregroundStyle(Color.primary.opacity(0.35))
                            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))

                        PointMark(
                            x: .value("Time", selected.date),
                            y: .value("Price", selected.price)
                        )
                        .foregroundStyle(lineColor)
                        .symbolSize(55)
                    }
                }
                .chartYScale(domain: minPrice...maxPrice)
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .chartXSelection(value: $selectedDate)
                .frame(height: chartHeight)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .onChange(of: statsService.chartData.last?.id) { _, _ in
                    selectedDate = nil
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .priceScreenCard(cornerRadius: 18)
    }
}
