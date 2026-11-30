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

    nonisolated var regularPrice: Price? {
        prices.first { $0.nickname == "Regular" }
    }

    /// Regular price for sorting; stations without one sink to the bottom.
    nonisolated var sortPrice: Double {
        regularPrice?.numericPrice ?? .infinity
    }

    nonisolated var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }

    nonisolated func distance(from location: CLLocation) -> CLLocationDistance {
        location.distance(from: CLLocation(latitude: lat, longitude: lng))
    }

    func distanceLabel(from location: CLLocation) -> String {
        let miles = distance(from: location) / 1609.34
        return String(format: miles < 10 ? "%.1f mi" : "%.0f mi", miles)
    }

    var fetchedDate: Date { Date(timeIntervalSince1970: Double(fetchedAt) / 1000) }

    /// When the regular price was reported, falling back to when we fetched it.
    var priceDate: Date { regularPrice?.postedDate ?? fetchedDate }

    /// Our copy is old enough that the server may have something newer.
    var cacheExpired: Bool { Date().timeIntervalSince(fetchedDate) > 6 * 60 * 60 }

    /// Nobody has reported a price here in a while, so it may not match the pump.
    var priceIsOld: Bool { Date().timeIntervalSince(priceDate) > 48 * 60 * 60 }
}

extension Station: Hashable {
    static func == (lhs: Station, rhs: Station) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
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
