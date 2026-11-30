import SwiftUI
import MapKit
import CoreLocation

struct StationDetailView: View {
    let station: Station
    @EnvironmentObject private var eia: EIAService
    @ObservedObject private var location = LocationManager.shared
    @ObservedObject private var prefs = Preferences.shared

    private var otherPrices: [Price] {
        station.prices.filter { $0.nickname != prefs.fuel.rawValue && $0.formattedPrice != nil }
    }

    var body: some View {
        List {
            // ── Hero: chosen fuel ──
            Section {
                VStack(spacing: 6) {
                    if let fp = station.price(prefs.fuel)?.formattedPrice {
                        Text(fp)
                            .font(.system(size: 64, weight: .bold, design: .rounded))
                            .foregroundStyle(.primary)
                        Text(prefs.fuel.rawValue)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if let dev = eia.deviation(for: station, fuel: prefs.fuel) {
                            Text(dev.label)
                                .font(.callout.bold())
                                .foregroundStyle(dev.amount < 0 ? .green : .red)
                                .padding(.top, 2)
                        }
                    } else {
                        Text("No price reported")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }

            // ── Other fuel prices ──
            if !otherPrices.isEmpty {
                Section {
                    ForEach(otherPrices) { price in
                        HStack {
                            Text(price.nickname)
                                .font(.subheadline)
                            Spacer()
                            Text(price.formattedPrice!)
                                .font(.subheadline.bold())
                        }
                    }
                }
            }

            Section("\(prefs.fuel.rawValue), last 30 days") {
                PriceHistoryChart(station: station, fuel: prefs.fuel)
            }

            // ── Map + address ──
            Section {
                Map(initialPosition: .region(MKCoordinateRegion(
                    center: station.coordinate,
                    latitudinalMeters: 400, longitudinalMeters: 400
                ))) {
                    Marker(station.name, coordinate: station.coordinate)
                }
                .allowsHitTesting(false)
                .frame(height: 160)
                .listRowInsets(.init())

                Button(action: openInMaps) {
                    HStack(spacing: 10) {
                        Image(systemName: "mappin.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.red)
                        VStack(alignment: .leading, spacing: 2) {
                            if let address = station.address {
                                Text(address)
                            }
                            if let city = station.city, let state = station.state {
                                Text("\(city), \(state) \(station.zip ?? "")".trimmingCharacters(in: .whitespaces))
                                    .foregroundStyle(.secondary)
                            }
                            if let loc = location.location {
                                Text("\(station.distanceLabel(from: loc)) away")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.bold())
                            .foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.plain)
                .contentShape(Rectangle())
            } footer: {
                HStack(spacing: 6) {
                    Text("Price reported \(station.priceDate(prefs.fuel).formatted(.relative(presentation: .named)))")
                    if station.priceIsOld(prefs.fuel) {
                        Label("May be outdated", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
        .navigationTitle(station.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func openInMaps() {
        let item = MKMapItem(location: CLLocation(latitude: station.lat, longitude: station.lng), address: nil)
        item.name = station.name
        item.openInMaps()
    }
}
