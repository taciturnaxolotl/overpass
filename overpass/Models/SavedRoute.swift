import CoreLocation
import Foundation
import MapKit

// Stored fields stay flat so routes already saved in UserDefaults keep decoding.
struct SavedRoute: Codable, Identifiable {
    var id: UUID = UUID()
    var name: String
    var fromName: String? = nil
    var fromLat: Double? = nil
    var fromLng: Double? = nil
    var toName: String
    var toLat: Double
    var toLng: Double
    var distanceKm: Double? = nil
    var durationSeconds: Double? = nil
    var bboxMinLat: Double? = nil
    var bboxMinLng: Double? = nil
    var bboxMaxLat: Double? = nil
    var bboxMaxLng: Double? = nil
    var lastCachedAt: Date? = nil
    var cachedCount: Int? = nil

    /// nil means "start from wherever the user is".
    var fromItem: MKMapItem? {
        guard let lat = fromLat, let lng = fromLng else { return nil }
        return MKMapItem(location: CLLocation(latitude: lat, longitude: lng), address: nil)
    }

    var toItem: MKMapItem {
        MKMapItem(location: CLLocation(latitude: toLat, longitude: toLng), address: nil)
    }

    var cachedRegion: MKCoordinateRegion? {
        guard let minLat = bboxMinLat, let minLng = bboxMinLng,
              let maxLat = bboxMaxLat, let maxLng = bboxMaxLng else { return nil }
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLng + maxLng) / 2),
            span: MKCoordinateSpan(latitudeDelta: maxLat - minLat, longitudeDelta: maxLng - minLng)
        )
    }

    mutating func recordCache(_ response: PrefetchResponse) {
        lastCachedAt = Date()
        cachedCount = response.count
        bboxMinLat = response.bbox.minLat
        bboxMinLng = response.bbox.minLng
        bboxMaxLat = response.bbox.maxLat
        bboxMaxLng = response.bbox.maxLng
    }
}

// MARK: - Prefetching

enum RoutePrefetch {
    struct NoRouteError: LocalizedError {
        var errorDescription: String? { "Couldn't calculate a driving route" }
    }

    /// Caches stations along `saved`, merging them into the store and persisting the cache info.
    /// Pass `route` when directions are already in hand to skip recalculating them.
    static func run(_ saved: SavedRoute, route: MKRoute? = nil) async throws -> PrefetchResponse {
        var route = route
        if route == nil { route = await MKDirections.drivingRoute(from: saved.fromItem, to: saved.toItem) }
        guard let route else { throw NoRouteError() }
        let response = try await APIClient.shared.prefetchRoute(points: route.polyline.sampledPoints())
        StationStore.shared.merge(response.stations)
        var updated = saved
        updated.recordCache(response)
        RouteStore.shared.save(updated)
        BackgroundRefreshService.markRouteRefreshed()
        return response
    }
}

extension MKDirections {
    static func drivingRoute(from source: MKMapItem?, to destination: MKMapItem) async -> MKRoute? {
        let req = MKDirections.Request()
        req.source = source ?? .forCurrentLocation()
        req.destination = destination
        req.transportType = .automobile
        return try? await MKDirections(request: req).calculate().routes.first
    }
}

extension MKPolyline {
    nonisolated var coordinates: [CLLocationCoordinate2D] {
        var coords = [CLLocationCoordinate2D](repeating: .init(), count: pointCount)
        getCoordinates(&coords, range: NSRange(location: 0, length: pointCount))
        return coords
    }

    /// Evenly thinned `[lat, lng]` pairs, capped at `max` points for the prefetch API.
    func sampledPoints(max: Int = 400) -> [[Double]] {
        let coords = coordinates
        let step = Swift.max(1, Int(ceil(Double(coords.count) / Double(max))))
        return stride(from: 0, to: coords.count, by: step).map { [coords[$0].latitude, coords[$0].longitude] }
    }
}
