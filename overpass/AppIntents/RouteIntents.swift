import AppIntents

// MARK: - Entity

struct SavedRouteEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Route"
    static var defaultQuery = SavedRouteQuery()

    var id: UUID
    var name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

// MARK: - Query

struct SavedRouteQuery: EntityQuery {
    func entities(for identifiers: [UUID]) async throws -> [SavedRouteEntity] {
        await MainActor.run {
            RouteStore.shared.routes
                .filter { identifiers.contains($0.id) }
                .map { SavedRouteEntity(id: $0.id, name: $0.name) }
        }
    }

    func suggestedEntities() async throws -> [SavedRouteEntity] {
        await MainActor.run {
            RouteStore.shared.routes.map { SavedRouteEntity(id: $0.id, name: $0.name) }
        }
    }
}

// MARK: - Intent

struct PrefetchRouteIntent: AppIntent {
    static var title: LocalizedStringResource = "Cache Route"
    static var description = IntentDescription("Cache gas station data along a saved route.")

    @Parameter(title: "Route") var route: SavedRouteEntity

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let saved = RouteStore.shared.routes.first(where: { $0.id == route.id }) else {
            throw $route.needsValueError("Which route would you like to cache?")
        }
        do {
            let response = try await RoutePrefetch.run(saved)
            return .result(dialog: "Cached \(response.count) stations along \(saved.name).")
        } catch is RoutePrefetch.NoRouteError {
            return .result(dialog: "Couldn't calculate the route for \(saved.name).")
        }
    }
}

// MARK: - Shortcuts

struct OverpassShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: FindGasIntent(),
            phrases: [
                "Find gas with \(.applicationName)",
                "Find cheap gas with \(.applicationName)",
                "Where's the cheapest gas in \(.applicationName)",
            ],
            shortTitle: "Find Gas",
            systemImageName: "fuelpump.fill"
        )
        AppShortcut(
            intent: NavigateToGasIntent(),
            phrases: [
                "Take me to gas with \(.applicationName)",
                "Navigate to cheap gas with \(.applicationName)",
            ],
            shortTitle: "Navigate to Gas",
            systemImageName: "car.fill"
        )
        AppShortcut(
            intent: PrefetchRouteIntent(),
            phrases: [
                "Cache \(\.$route) in \(.applicationName)",
                "Prefetch \(\.$route) in \(.applicationName)",
                "Update \(\.$route) stations in \(.applicationName)",
            ],
            shortTitle: "Cache Route",
            systemImageName: "arrow.down.circle.fill"
        )
    }
}
