import Charts
import SwiftUI

/// Last 30 days of reported prices for one fuel at one station.
struct PriceHistoryChart: View {
    let station: Station
    let fuel: FuelType
    @EnvironmentObject private var api: APIClient
    @State private var points: [PricePoint]?

    private var series: [PricePoint] {
        (points ?? []).filter { $0.fuel == fuel.rawValue }
    }

    var body: some View {
        Group {
            if points == nil {
                ProgressView().frame(maxWidth: .infinity, minHeight: 140)
            } else if series.count < 2 {
                Text("Not enough reports yet. History fills in as prices are reported.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                chart
            }
        }
        .task(id: station.id) {
            points = (try? await api.fetchHistory(stationId: station.id)) ?? []
        }
    }

    private var chart: some View {
        let prices = series.map(\.price)
        let lo = prices.min()!, hi = prices.max()!
        let pad = max((hi - lo) * 0.2, 0.05)
        // Prices hold until the next report, so draw steps and carry the last one to now
        let extended = series + [PricePoint(fuel: fuel.rawValue, price: series.last!.price, reportedAt: Int64(Date().timeIntervalSince1970 * 1000))]

        return Chart(extended) { p in
            LineMark(x: .value("Date", p.date), y: .value("Price", p.price))
                .interpolationMethod(.stepEnd)
            if p.id != extended.last?.id {
                PointMark(x: .value("Date", p.date), y: .value("Price", p.price))
                    .symbolSize(18)
            }
        }
        .chartYScale(domain: (lo - pad)...(hi + pad))
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisValueLabel { Text(value.as(Double.self).map { String(format: "$%.2f", $0) } ?? "") }
            }
        }
        .frame(height: 140)
        .foregroundStyle(.orange)
    }
}
