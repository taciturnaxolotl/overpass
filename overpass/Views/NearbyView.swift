import SwiftUI
import CoreLocation

private enum SortMode: String, CaseIterable {
    case closest   = "Closest"
    case cheapest  = "Cheapest"
    case balanced  = "Best Value"
}

struct NearbyView: View {
    @ObservedObject private var location = LocationManager.shared
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var store: StationStore

    @AppStorage("balance_mpg") private var balanceMpg: Double = 28
    @AppStorage("balance_tank") private var balanceTank: Double = 12
    @State private var error: String?
    @State private var sortMode: SortMode = .balanced

    private let radiusKm = BackgroundRefreshService.nearbyRadiusKm

    var body: some View {
        let stations = sortedStations
        NavigationStack {
            Group {
                if location.authorizationStatus == .denied {
                    ContentUnavailableView("Location access denied", systemImage: "location.slash")
                } else if location.location == nil {
                    VStack(spacing: 16) {
                        Image(systemName: "location.circle.fill")
                            .font(.system(size: 56))
                            .foregroundStyle(.secondary)
                        Text("Finding your location…")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if stations.isEmpty {
                    if let error {
                        ContentUnavailableView(error, systemImage: "antenna.radiowaves.left.and.right.slash")
                    } else {
                        ContentUnavailableView("No stations found", systemImage: "fuelpump.slash")
                    }
                } else {
                    List(stations) { station in
                        NavigationLink(destination: StationDetailView(station: station)) {
                            StationRow(station: station)
                        }
                    }
                    .refreshable { await loadLive() }
                }
            }
            .navigationTitle("Nearby")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Picker("Sort", selection: $sortMode) {
                            ForEach(SortMode.allCases, id: \.self) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                    } label: {
                        Label("Sort", systemImage: "line.3.horizontal.decrease")
                    }
                }
            }
        }
        .task(id: location.location == nil) { await initialLoad() }
        .onAppear { location.startUpdating() }
    }

    private var sortedStations: [Station] {
        guard let loc = location.location else { return [] }
        let nearby = store.stations(near: loc.coordinate, radiusKm: radiusKm)
        switch sortMode {
        case .closest:  return nearby
        case .cheapest: return nearby.sorted { $0.sortPrice < $1.sortPrice }
        case .balanced: return nearby.sorted { balanceScore($0, from: loc) < balanceScore($1, from: loc) }
        }
    }

    private func balanceScore(_ station: Station, from loc: CLLocation) -> Double {
        let miles = station.distance(from: loc) / 1609.34
        guard let price = station.regularPrice?.numericPrice else { return .infinity }
        // Effective price per gallon filled, accounting for round-trip fuel cost
        let roundTripFuelCost = (2 * miles / balanceMpg) * price
        return price + roundTripFuelCost / balanceTank
    }

    /// Shows the server cache instantly, then goes live if it came back empty or stale.
    private func initialLoad() async {
        guard let coord = location.location?.coordinate else { return }
        if let results = try? await api.fetchNearby(lat: coord.latitude, lng: coord.longitude, radiusKm: radiusKm, cacheOnly: true) {
            store.merge(results)
        }
        let nearby = store.stations(near: coord, radiusKm: radiusKm)
        if nearby.isEmpty || nearby.contains(where: \.cacheExpired) {
            await loadLive()
        }
    }

    /// May call GasBuddy if the server's cell is stale.
    private func loadLive() async {
        guard let coord = location.location?.coordinate else { return }
        do {
            store.merge(try await api.fetchNearby(lat: coord.latitude, lng: coord.longitude, radiusKm: radiusKm))
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
