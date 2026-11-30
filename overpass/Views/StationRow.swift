import SwiftUI
import CoreLocation

struct StationRow: View {
    let station: Station
    @EnvironmentObject private var eia: EIAService
    @ObservedObject private var location = LocationManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(station.name)
                    .font(.headline)
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    if let price = station.regularPrice?.formattedPrice {
                        Text(price)
                            .font(.headline)
                    } else {
                        Text("—")
                            .foregroundStyle(.secondary)
                    }
                    if let dev = eia.deviation(for: station) {
                        Text(EIAService.deviationLabel(dev))
                            .font(.caption2.bold())
                            .foregroundStyle(dev < 0 ? .green : .red)
                    }
                }
            }

            HStack(spacing: 6) {
                if let city = station.city, let state = station.state {
                    Text("\(city), \(state)")
                }
                if let loc = location.location {
                    Text("·")
                    Text(station.distanceLabel(from: loc))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if station.isStale {
                Label("Stale data", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 2)
    }
}
