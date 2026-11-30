import Combine
import Foundation

enum FuelType: String, CaseIterable, Identifiable {
    case regular = "Regular"
    case midgrade = "Midgrade"
    case premium = "Premium"
    case diesel = "Diesel"
    case e85 = "E85"
    case e15 = "E15"

    var id: String { rawValue }
}

/// User choices that change which stations and prices the whole app shows.
final class Preferences: ObservableObject {
    static let shared = Preferences()

    private static let fuelKey = "sh.dunkirk.overpass.fuel"
    private static let hideMembershipKey = "sh.dunkirk.overpass.hide_membership"

    @Published var fuel: FuelType {
        didSet { UserDefaults.standard.set(fuel.rawValue, forKey: Self.fuelKey) }
    }

    @Published var hideMembership: Bool {
        didSet { UserDefaults.standard.set(hideMembership, forKey: Self.hideMembershipKey) }
    }

    /// Used by Best Value to price in the drive to a cheaper station.
    @Published var mpg: Double {
        didSet { UserDefaults.standard.set(mpg, forKey: Self.mpgKey) }
    }

    @Published var tankGallons: Double {
        didSet { UserDefaults.standard.set(tankGallons, forKey: Self.tankKey) }
    }

    private static let mpgKey = "balance_mpg"
    private static let tankKey = "balance_tank"

    private init() {
        let defaults = UserDefaults.standard
        fuel = defaults.string(forKey: Self.fuelKey).flatMap(FuelType.init) ?? .regular
        hideMembership = defaults.bool(forKey: Self.hideMembershipKey)
        mpg = defaults.object(forKey: Self.mpgKey) as? Double ?? 28
        tankGallons = defaults.object(forKey: Self.tankKey) as? Double ?? 12
    }
}
