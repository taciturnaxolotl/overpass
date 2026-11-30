import Combine
import CoreLocation
import MapKit
import SwiftUI

// MARK: - Search completer

private final class SearchCompleter: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var results: [MKLocalSearchCompletion] = []
    private var _inner: MKLocalSearchCompleter?

    // Lazy — MKLocalSearchCompleter is only created when the user starts typing,
    // avoiding a main-thread stall on sheet presentation.
    private var inner: MKLocalSearchCompleter {
        if let c = _inner { return c }
        let c = MKLocalSearchCompleter()
        c.delegate = self
        c.resultTypes = [.address, .pointOfInterest]
        _inner = c
        return c
    }

    func query(_ text: String, near region: MKCoordinateRegion?) {
        if let r = region { inner.region = r }
        inner.queryFragment = text
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        results = Array(completer.results.prefix(6))
    }

    func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        results = []
    }
}

// MARK: - View

struct RouteEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var store: StationStore
    @EnvironmentObject private var routeStore: RouteStore
    @ObservedObject private var location = LocationManager.shared
    @ObservedObject private var prefs = Preferences.shared
    @StateObject private var completer = SearchCompleter()

    private let isEditing: Bool
    /// Persisted fields (id, cache info) the form doesn't edit directly.
    @State private var draft: SavedRoute

    init(route: SavedRoute?) {
        isEditing = route != nil
        _draft = State(initialValue: route ?? SavedRoute(name: "", toName: "", toLat: 0, toLng: 0))
    }

    enum ActiveField { case from, to }

    @State private var name: String = ""
    @State private var fromText: String = ""
    @State private var toText: String = ""
    @State private var fromItem: MKMapItem?
    @State private var toItem: MKMapItem?
    @State private var route: MKRoute?
    @State private var routePosition: MapCameraPosition = .automatic
    @State private var isPrefetching = false
    @State private var prefetchResult: (stations: Int, samples: Int)?
    @State private var routeStations: [Station] = []
    @State private var errorMsg: String?
    @FocusState private var focused: ActiveField?

    private var canSave: Bool { !name.isEmpty && toItem != nil }
    private var canPrefetch: Bool { toItem != nil && !isPrefetching }

    var body: some View {
        NavigationStack {
            List {
                nameSection
                locationsSection

                if focused != nil && !completer.results.isEmpty {
                    suggestionsSection
                }

                if let route {
                    routePreviewSection(route)
                }

                prefetchSection

                if let errorMsg {
                    Section {
                        Label(errorMsg, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }

                if let r = prefetchResult {
                    Section {
                        LabeledContent("Stations cached", value: "\(r.stations)")
                        LabeledContent("Grid cells fetched", value: "\(r.samples)")
                    }
                }

                if !routeStations.isEmpty {
                    Section {
                        ForEach(routeStations) { station in
                            NavigationLink {
                                StationDetailView(station: station)
                            } label: {
                                StationRow(station: station)
                            }
                        }
                    } header: {
                        Text("\(routeStations.count) Stations Along Route")
                    }
                }
            }
            .navigationTitle(isEditing ? "Edit Route" : "New Route")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(!canSave)
                }
            }
            .onAppear {
                restore()
                if !isEditing { Task { await prefillCurrentLocation() } }
            }
        }
    }

    // MARK: - Sections

    private var nameSection: some View {
        Section("Route Name") {
            TextField("e.g. Morning Commute", text: $name)
                .autocorrectionDisabled()
                .submitLabel(.next)
                .onSubmit { focused = .from }
        }
    }

    private var locationsSection: some View {
        Section {
            locationRow(
                systemImage: "location.fill", tint: .blue,
                text: $fromText, placeholder: "Current location", field: .from
            )
            locationRow(
                systemImage: "mappin.circle.fill", tint: .red,
                text: $toText, placeholder: "Destination", field: .to
            )
        }
    }

    private var suggestionsSection: some View {
        Section {
            ForEach(completer.results, id: \.self) { c in
                Button { pick(c) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.title).foregroundStyle(.primary)
                        if !c.subtitle.isEmpty {
                            Text(c.subtitle).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func routePreviewSection(_ route: MKRoute) -> some View {
        Section {
            Map(position: $routePosition) {
                MapPolyline(route.polyline)
                    .stroke(.blue, lineWidth: 3)
            }
            .frame(height: 180)
            .listRowInsets(.init())
            .clipShape(RoundedRectangle(cornerRadius: 10))

            HStack(spacing: 24) {
                Label(String(format: "%.0f km", route.distance / 1000), systemImage: "arrow.left.and.right")
                Label(formatDuration(route.expectedTravelTime), systemImage: "clock")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    private var prefetchSection: some View {
        Section {
            Button {
                Task { await prefetch() }
            } label: {
                Group {
                    if isPrefetching {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Caching stations…")
                        }
                    } else {
                        Text("Cache Stations Now")
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!canPrefetch)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        }
    }

    // MARK: - Row builder

    @ViewBuilder
    private func locationRow(
        systemImage: String,
        tint: Color,
        text: Binding<String>,
        placeholder: String,
        field: ActiveField
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
                .frame(width: 24)

            TextField(placeholder, text: text)
                .focused($focused, equals: field)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.words)
                .submitLabel(field == .from ? .next : .search)
                .onChange(of: text.wrappedValue) { _, new in
                    if focused == field {
                        completer.query(new, near: location.location.map {
                            MKCoordinateRegion(center: $0.coordinate,
                                              latitudinalMeters: 500_000,
                                              longitudinalMeters: 500_000)
                        })
                    }
                    if new.isEmpty {
                        if field == .from { fromItem = nil }
                        if field == .to { toItem = nil; route = nil }
                    }
                }
                .onSubmit { if field == .from { focused = .to } }

            if !text.wrappedValue.isEmpty {
                Button {
                    text.wrappedValue = ""
                    if field == .from { fromItem = nil }
                    if field == .to { toItem = nil; route = nil }
                    completer.results = []
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Actions

    private func restore() {
        guard isEditing else { return }
        name = draft.name
        fromText = draft.fromName ?? ""
        toText = draft.toName
        fromItem = draft.fromItem
        toItem = draft.toItem
        Task {
            await fetchRoute()
            guard let region = draft.cachedRegion else { return }
            routeStations = await Self.stationsAlong(route?.polyline, from: store.stations(in: region), fuel: prefs.fuel)
        }
    }

    private func prefillCurrentLocation() async {
        guard let loc = location.location,
              let request = MKReverseGeocodingRequest(location: loc),
              let item = try? await request.mapItems.first else { return }
        fromItem = item
        fromText = item.name ?? ""
    }

    private func pick(_ completion: MKLocalSearchCompletion) {
        let field = focused
        focused = nil
        completer.results = []
        Task {
            let req = MKLocalSearch.Request(completion: completion)
            guard let item = try? await MKLocalSearch(request: req).start().mapItems.first else { return }
            if field == .from {
                fromText = completion.title
                fromItem = item
            } else {
                toText = completion.title
                toItem = item
                if name.isEmpty {
                    name = fromText.isEmpty ? completion.title : "\(fromText) → \(completion.title)"
                }
            }
            await fetchRoute()
        }
    }

    private func fetchRoute() async {
        guard let dest = toItem,
              let r = await MKDirections.drivingRoute(from: fromItem, to: dest) else { return }
        route = r
        let rect = r.polyline.boundingMapRect
        routePosition = .rect(rect.insetBy(dx: -rect.size.width * 0.15, dy: -rect.size.height * 0.15))
    }

    private func prefetch() async {
        errorMsg = nil
        isPrefetching = true
        defer { isPrefetching = false }
        if route == nil { await fetchRoute() }

        do {
            let response = try await RoutePrefetch.run(buildRoute(), route: route)
            draft.recordCache(response)
            prefetchResult = (stations: response.count, samples: response.samples)
            routeStations = await Self.stationsAlong(route?.polyline, from: response.stations.filter { !(prefs.hideMembership && $0.isMembership) }, fuel: prefs.fuel)
        } catch {
            errorMsg = error.localizedDescription
        }
    }

    private func save() {
        routeStore.save(buildRoute())
        dismiss()
    }

    private func buildRoute() -> SavedRoute {
        var r = draft
        r.name = name
        r.fromName = fromText.isEmpty ? nil : fromText
        r.fromLat = fromItem?.location.coordinate.latitude
        r.fromLng = fromItem?.location.coordinate.longitude
        r.toName = toText
        r.toLat = toItem?.location.coordinate.latitude ?? r.toLat
        r.toLng = toItem?.location.coordinate.longitude ?? r.toLng
        if let route {
            r.distanceKm = route.distance / 1000
            r.durationSeconds = route.expectedTravelTime
        }
        return r
    }

    /// Stations within 2 km of the route, cheapest first. Off the main actor; this is O(stations × points).
    @concurrent private nonisolated static func stationsAlong(_ polyline: MKPolyline?, from stations: [Station], fuel: FuelType) async -> [Station] {
        let coords = polyline?.coordinates ?? []
        let step = max(1, coords.count / 200)
        let samples = stride(from: 0, to: coords.count, by: step).map { CLLocation(latitude: coords[$0].latitude, longitude: coords[$0].longitude) }
        let filtered = samples.isEmpty ? stations : stations.filter { station in
            samples.contains { station.distance(from: $0) <= 2000 }
        }
        return filtered.sorted { $0.sortPrice(fuel) < $1.sortPrice(fuel) }
    }

    // MARK: - Helpers

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let h = Int(seconds) / 3600
        let m = (Int(seconds) % 3600) / 60
        return h > 0 ? "\(h)h \(m)m" : "\(m) min"
    }
}
