import CoreLocation
import Foundation

/// Lightweight refresh logic, called when the app becomes active.
enum BackgroundRefreshService {
    private static let nearbyKey = "last_nearby_refresh"
    private static let routeKey = "last_route_refresh"
    private static let nearbyTTL: TimeInterval = 30 * 60     // 30 min
    private static let routeTTL: TimeInterval = 6 * 60 * 60  // 6 h
    static let nearbyRadiusKm = 16.0

    static func refreshIfNeeded() async {
        async let nearby: Void = refreshNearbyIfNeeded()
        async let routes: Void = refreshRoutesIfNeeded()
        _ = await (nearby, routes)
    }

    static func refreshNearbyIfNeeded() async {
        guard isDue(nearbyKey, ttl: nearbyTTL) else { return }
        let lat = UserDefaults.standard.double(forKey: "last_lat")
        let lng = UserDefaults.standard.double(forKey: "last_lng")
        guard lat != 0 || lng != 0 else { return }

        if let results = try? await APIClient.shared.fetchNearby(lat: lat, lng: lng, radiusKm: nearbyRadiusKm) {
            StationStore.shared.merge(results)
            markDone(nearbyKey)
        }
    }

    static func refreshRoutesIfNeeded() async {
        guard isDue(routeKey, ttl: routeTTL) else { return }
        for saved in RouteStore.shared.routes where saved.lastCachedAt != nil {
            _ = try? await RoutePrefetch.run(saved)
        }
        markDone(routeKey)
    }

    /// Call after a successful manual prefetch to reset the route TTL.
    static func markRouteRefreshed() { markDone(routeKey) }

    private static func isDue(_ key: String, ttl: TimeInterval) -> Bool {
        Date().timeIntervalSince1970 - UserDefaults.standard.double(forKey: key) > ttl
    }

    private static func markDone(_ key: String) {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: key)
    }
}
