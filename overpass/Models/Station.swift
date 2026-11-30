import CoreLocation
import Foundation

struct Price: Codable, Identifiable {
    var id: String { nickname }
    let nickname: String
    let formattedPrice: String?
    let postedTime: String?

    // "$3.29" → 3.29
    nonisolated var numericPrice: Double? {
        guard let fp = formattedPrice, fp.hasPrefix("$") else { return nil }
        return Double(fp.dropFirst())
    }

    /// When a GasBuddy user reported this price, e.g. "2026-03-26T02:54:59.383Z".
    nonisolated var postedDate: Date? {
        guard let postedTime else { return nil }
        return try? Date(postedTime, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}

struct Station: Codable, Identifiable, Sendable {
    let id: String
    let name: String
    let lat: Double
    let lng: Double
    let address: String?
    let city: String?
    let state: String?
    let zip: String?
    let prices: [Price]
    let fetchedAt: Int64

    nonisolated func price(_ fuel: FuelType) -> Price? {
        prices.first { $0.nickname == fuel.rawValue && $0.formattedPrice != nil }
    }

    /// Price for sorting; stations without one sink to the bottom.
    nonisolated func sortPrice(_ fuel: FuelType) -> Double {
        price(fuel)?.numericPrice ?? .infinity
    }

    /// Warehouse clubs whose pumps need a paid membership.
    nonisolated var isMembership: Bool {
        let n = name.lowercased()
        return ["costco", "sam's club", "bj's"].contains { n.hasPrefix($0) }
    }

    nonisolated var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }

    nonisolated func distance(from location: CLLocation) -> CLLocationDistance {
        location.distance(from: CLLocation(latitude: lat, longitude: lng))
    }

    /// Effective price per gallon once the round trip to get here is paid for; lower is better.
    func bestValueScore(from location: CLLocation, prefs: Preferences) -> Double {
        guard let price = price(prefs.fuel)?.numericPrice else { return .infinity }
        let miles = distance(from: location) / 1609.34
        let roundTripFuelCost = (2 * miles / prefs.mpg) * price
        return price + roundTripFuelCost / prefs.tankGallons
    }

    func distanceLabel(from location: CLLocation) -> String {
        let miles = distance(from: location) / 1609.34
        return String(format: miles < 10 ? "%.1f mi" : "%.0f mi", miles)
    }

    var fetchedDate: Date { Date(timeIntervalSince1970: Double(fetchedAt) / 1000) }

    /// When the price was reported, falling back to when we fetched it.
    func priceDate(_ fuel: FuelType) -> Date { price(fuel)?.postedDate ?? fetchedDate }

    /// Our copy is old enough that the server may have something newer.
    var cacheExpired: Bool { Date().timeIntervalSince(fetchedDate) > 6 * 60 * 60 }

    /// Nobody has reported a price here in a while, so it may not match the pump.
    func priceIsOld(_ fuel: FuelType) -> Bool { Date().timeIntervalSince(priceDate(fuel)) > 48 * 60 * 60 }
}

extension Station: Hashable {
    static func == (lhs: Station, rhs: Station) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct PricePoint: Codable, Identifiable {
    let fuel: String
    let price: Double
    let reportedAt: Int64

    var id: Int64 { reportedAt }
    var date: Date { Date(timeIntervalSince1970: Double(reportedAt) / 1000) }
}

struct PrefetchResponse: Codable {
    struct Bbox: Codable {
        let minLat: Double
        let minLng: Double
        let maxLat: Double
        let maxLng: Double
    }
    let bbox: Bbox
    let samples: Int
    let stations: [Station]
    let count: Int
    let cachedAt: Int64

    enum CodingKeys: String, CodingKey {
        case bbox, samples, stations, count
        case cachedAt = "cached_at"
    }
}
