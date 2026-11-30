import AppIntents
import CoreLocation

/// Best Value pick near the user, shared by the Siri intents.
enum BestNearbyStation {
    struct NoLocation: LocalizedError {
        var errorDescription: String? { "I couldn't get your location." }
    }

    struct NoneFound: LocalizedError {
        var errorDescription: String? { "I couldn't find any stations with prices nearby." }
    }

    static func find() async throws -> (station: Station, location: CLLocation) {
        guard let location = LocationManager.shared.location ?? CLLocationManager().location else { throw NoLocation() }
        let prefs = Preferences.shared
        let radiusKm = BackgroundRefreshService.nearbyRadiusKm

        // Fall back to the on-device cache if the network is slow or down
        if let fresh = try? await APIClient.shared.fetchNearby(lat: location.coordinate.latitude, lng: location.coordinate.longitude, radiusKm: radiusKm) {
            StationStore.shared.merge(fresh)
        }
        let best = StationStore.shared.stations(near: location.coordinate, radiusKm: radiusKm)
            .filter { $0.price(prefs.fuel) != nil }
            .min { $0.bestValueScore(from: location, prefs: prefs) < $1.bestValueScore(from: location, prefs: prefs) }
        guard let best else { throw NoneFound() }
        return (best, location)
    }

    static func summary(_ station: Station, from location: CLLocation) -> String {
        let fuel = Preferences.shared.fuel
        let price = station.price(fuel)?.formattedPrice ?? "no price"
        let street = station.address.map { " on \($0)" } ?? ""
        return "\(station.name)\(street) has \(fuel.rawValue.lowercased()) at \(price), \(station.distanceLabel(from: location)) away."
    }
}

struct FindGasIntent: AppIntent {
    static var title: LocalizedStringResource = "Find Gas"
    static var description = IntentDescription("Find the best value gas station near you, counting the drive there.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let (station, location) = try await BestNearbyStation.find()
        return .result(dialog: "\(BestNearbyStation.summary(station, from: location))")
    }
}

struct NavigateToGasIntent: AppIntent {
    static var title: LocalizedStringResource = "Navigate to Gas"
    static var description = IntentDescription("Get driving directions to the best value gas station near you.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & OpensIntent {
        let (station, location) = try await BestNearbyStation.find()
        let url = URL(string: "maps://?daddr=\(station.lat),\(station.lng)&dirflg=d")!
        return .result(opensIntent: OpenURLIntent(url), dialog: "\(BestNearbyStation.summary(station, from: location))")
    }
}
