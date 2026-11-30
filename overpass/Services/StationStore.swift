import Combine
import CoreLocation
import GRDB
import MapKit

// MARK: - GRDB conformance for Station

extension Station: FetchableRecord {
    nonisolated init(row: Row) throws {
        let pricesJson: String = row["prices_json"]
        let prices = (try? JSONDecoder().decode([Price].self, from: Data(pricesJson.utf8))) ?? []
        self.init(
            id: row["id"],
            name: row["name"],
            lat: row["lat"],
            lng: row["lng"],
            address: row["address"],
            city: row["city"],
            state: row["state"],
            zip: row["zip"],
            prices: prices,
            fetchedAt: row["fetched_at"]
        )
    }
}

extension Station: PersistableRecord {
    static let databaseTableName = "stations"

    nonisolated func encode(to container: inout PersistenceContainer) throws {
        container["id"] = id
        container["name"] = name
        container["lat"] = lat
        container["lng"] = lng
        container["address"] = address
        container["city"] = city
        container["state"] = state
        container["zip"] = zip
        container["prices_json"] = String(data: (try? JSONEncoder().encode(prices)) ?? Data(), encoding: .utf8) ?? "[]"
        container["fetched_at"] = fetchedAt
    }
}

// MARK: - Store

@MainActor
final class StationStore: ObservableObject {
    static let shared = StationStore()

    @Published private(set) var byId: [String: Station] = [:]
    /// Median price per fuel around each station, for stations with enough neighbours to judge.
    private(set) var localMedians: [FuelType: [String: Double]] = [:]
    private let db: DatabaseQueue

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        db = (try? DatabaseQueue(path: dir.appendingPathComponent("stations.sqlite").path)) ?? (try! DatabaseQueue())

        try? db.write { d in
            try d.create(table: Station.databaseTableName, ifNotExists: true) { t in
                t.column("id", .text).primaryKey()
                t.column("name", .text).notNull()
                t.column("lat", .double).notNull()
                t.column("lng", .double).notNull()
                t.column("address", .text)
                t.column("city", .text)
                t.column("state", .text)
                t.column("zip", .text)
                t.column("prices_json", .text).notNull()
                t.column("fetched_at", .integer).notNull()
            }
            try d.create(index: "idx_stations_lat_lng", on: Station.databaseTableName, columns: ["lat", "lng"], ifNotExists: true)
        }

        if let all = try? db.read({ try Station.fetchAll($0) }) {
            merge(all, persist: false)
        }
    }

    // MARK: - Mutations

    func merge(_ stations: [Station], persist: Bool = true) {
        if persist {
            try? db.write { d in
                for s in stations { try s.save(d) }
            }
        }
        var updated = byId
        for s in stations { updated[s.id] = s }
        localMedians = Dictionary(uniqueKeysWithValues: FuelType.allCases.map { ($0, Self.localMedians(of: updated.values, fuel: $0)) })
        byId = updated
    }

    func clear() {
        _ = try? db.write { try Station.deleteAll($0) }
        localMedians = [:]
        byId = [:]
    }

    /// Buckets stations into ~5 km cells and takes the median over each 3×3 neighbourhood.
    /// Membership clubs are left out since their prices aren't open to everyone.
    private static func localMedians(of stations: some Sequence<Station>, fuel: FuelType) -> [String: Double] {
        let cellDegrees = 0.05, minNeighbours = 6
        var buckets: [SIMD2<Int32>: [(id: String, price: Double)]] = [:]
        for s in stations where !s.isMembership {
            guard let price = s.price(fuel)?.numericPrice else { continue }
            let key = SIMD2(Int32(floor(s.lat / cellDegrees)), Int32(floor(s.lng / cellDegrees)))
            buckets[key, default: []].append((s.id, price))
        }

        var medians: [String: Double] = [:]
        for (key, members) in buckets {
            let prices = (-1...1).flatMap { dr in
                (-1...1).flatMap { dc in buckets[key &+ SIMD2(Int32(dr), Int32(dc))] ?? [] }
            }.map(\.price).sorted()
            guard prices.count >= minNeighbours else { continue }
            for m in members { medians[m.id] = prices[prices.count / 2] }
        }
        return medians
    }

    // MARK: - Queries

    func stations(near coord: CLLocationCoordinate2D, radiusKm: Double) -> [Station] {
        let region = MKCoordinateRegion(center: coord, latitudinalMeters: radiusKm * 2000, longitudinalMeters: radiusKm * 2000)
        let origin = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        return stations(in: region).sorted { $0.distance(from: origin) < $1.distance(from: origin) }
    }

    func stations(in region: MKCoordinateRegion) -> [Station] {
        let hideMembership = Preferences.shared.hideMembership
        return byId.values.filter { region.contains($0.coordinate) && !(hideMembership && $0.isMembership) }
    }
}

extension MKCoordinateRegion {
    func contains(_ coordinate: CLLocationCoordinate2D) -> Bool {
        abs(coordinate.latitude  - center.latitude)  <= span.latitudeDelta  / 2 &&
        abs(coordinate.longitude - center.longitude) <= span.longitudeDelta / 2
    }
}
