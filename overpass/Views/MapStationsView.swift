import SwiftUI
import MapKit

// MARK: - Annotation model

final class StationAnnotation: NSObject, MKAnnotation {
    let station: Station
    @objc dynamic var coordinate: CLLocationCoordinate2D
    @objc var title: String?

    init(_ station: Station, fuel: FuelType) {
        self.station = station
        self.coordinate = station.coordinate
        self.title = station.price(fuel)?.formattedPrice
        super.init()
    }
}

// MARK: - UIViewRepresentable

struct NativeMapView: UIViewRepresentable {
    let stations: [Station]
    let fuel: FuelType
    let tint: (Station) -> UIColor
    @Binding var selectedStation: Station?
    let onRegionChanged: (MKCoordinateRegion) -> Void

    // Populated by AppDelegate before any view renders.
    static var prewarmedView: MKMapView?

    func makeUIView(context: Context) -> MKMapView {
        let map: MKMapView
        if let prewarmed = Self.prewarmedView {
            map = prewarmed
            Self.prewarmedView = nil
            map.removeFromSuperview()   // detach from prewarm window
            (UIApplication.shared.delegate as? AppDelegate)?.teardownPrewarmWindow()
        } else {
            map = MKMapView()
        }
        map.delegate = context.coordinator
        map.showsUserLocation = true
        map.showsCompass = true
        map.showsScale = true
        map.userTrackingMode = .none
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.sync(map)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    // MARK: - Coordinator

    final class Coordinator: NSObject, MKMapViewDelegate {
        var parent: NativeMapView
        private var cache: [String: StationAnnotation] = [:]
        private var annotatedFuel: FuelType?
        private var centeredOnUser = false

        init(_ parent: NativeMapView) {
            self.parent = parent
        }

        func sync(_ map: MKMapView) {
            // Marker titles show the chosen fuel's price, so a fuel change rebuilds them all
            if annotatedFuel != parent.fuel {
                map.removeAnnotations(Array(cache.values))
                cache = [:]
                annotatedFuel = parent.fuel
            }

            let newIds = Set(parent.stations.map { $0.id })
            let oldIds = Set(cache.keys)

            let stale = cache.filter { !newIds.contains($0.key) }.map { $0.value }
            if !stale.isEmpty {
                map.removeAnnotations(stale)
                stale.forEach { cache.removeValue(forKey: $0.station.id) }
            }

            var toAdd: [StationAnnotation] = []
            for station in parent.stations where !oldIds.contains(station.id) {
                let ann = StationAnnotation(station, fuel: parent.fuel)
                cache[station.id] = ann
                toAdd.append(ann)
            }
            if !toAdd.isEmpty { map.addAnnotations(toAdd) }

            // Refresh tints only on already-visible annotation views (no iteration over all stations)
            for ann in map.annotations.compactMap({ $0 as? StationAnnotation }) {
                guard let view = map.view(for: ann) as? MKMarkerAnnotationView else { continue }
                view.markerTintColor = parent.tint(ann.station)
            }

            // Sync selection
            let wantId = parent.selectedStation?.id
            let haveId = (map.selectedAnnotations.first as? StationAnnotation)?.station.id
            guard wantId != haveId else { return }
            if wantId == nil {
                map.selectedAnnotations.forEach { map.deselectAnnotation($0, animated: false) }
            } else if let ann = cache[wantId!] {
                map.selectAnnotation(ann, animated: true)
            }
        }

        func mapView(_ map: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let ann = annotation as? StationAnnotation else { return nil }
            let view = (map.dequeueReusableAnnotationView(withIdentifier: "s") as? MKMarkerAnnotationView)
                ?? MKMarkerAnnotationView(annotation: ann, reuseIdentifier: "s")
            view.annotation = ann
            view.glyphImage = UIImage(systemName: "fuelpump.fill")
            view.markerTintColor = parent.tint(ann.station)
            view.titleVisibility = .visible
            view.canShowCallout = false
            return view
        }

        func mapView(_ map: MKMapView, didUpdate userLocation: MKUserLocation) {
            guard !centeredOnUser else { return }
            centeredOnUser = true
            let region = MKCoordinateRegion(center: userLocation.coordinate,
                                            latitudinalMeters: 16_000, longitudinalMeters: 16_000)
            map.setRegion(region, animated: false)
        }

        func mapView(_ map: MKMapView, regionDidChangeAnimated animated: Bool) {
            parent.onRegionChanged(map.region)
        }

        func mapView(_ map: MKMapView, didSelect annotation: MKAnnotation) {
            guard let ann = annotation as? StationAnnotation else { return }
            parent.selectedStation = ann.station
        }

        func mapView(_ map: MKMapView, didDeselect annotation: MKAnnotation) {
            if (annotation as? StationAnnotation)?.station.id == parent.selectedStation?.id {
                parent.selectedStation = nil
            }
        }
    }
}

// MARK: - MapStationsView

struct MapStationsView: View {
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var eia: EIAService
    @EnvironmentObject private var store: StationStore
    @ObservedObject private var location = LocationManager.shared
    @ObservedObject private var prefs = Preferences.shared

    @State private var visibleRegion: MKCoordinateRegion?
    @State private var selectedStation: Station?
    @State private var isLoading = false
    @State private var error: String?
    @State private var fetchedRegions: [MKCoordinateRegion] = []
    @State private var showNativeMap = false
    @State private var mapReady = false

    /// Zoomed out past this many degrees, the map shows on-device stations only.
    private static let maxFetchSpan = 1.0

    private var region: MKCoordinateRegion? {
        visibleRegion ?? location.location.map {
            MKCoordinateRegion(center: $0.coordinate, latitudinalMeters: 16_000, longitudinalMeters: 16_000)
        }
    }

    private var canFetch: Bool {
        guard let region else { return false }
        return max(region.span.latitudeDelta, region.span.longitudeDelta) <= Self.maxFetchSpan
    }

    var body: some View {
        let displayed = region.map { Self.declutter(store.stations(in: $0), in: $0, fuel: prefs.fuel) } ?? []
        NavigationStack {
            ZStack {
                if showNativeMap {
                    NativeMapView(
                        stations: displayed,
                        fuel: prefs.fuel,
                        tint: { markerTintColor(for: $0) },
                        selectedStation: $selectedStation,
                        onRegionChanged: { region in
                            visibleRegion = region
                            mapReady = true
                            Task { await autoLoad() }
                        }
                    )
                    .ignoresSafeArea()
                }
                if !mapReady {
                    Color(uiColor: .systemBackground).ignoresSafeArea()
                    ProgressView("Loading map…")
                }
            }
            .navigationTitle("Map")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { Task { await refresh() } } label: {
                        if isLoading { ProgressView() }
                        else { Label("Refresh area", systemImage: "arrow.clockwise") }
                    }
                    .disabled(isLoading || !canFetch)
                }
            }
            .overlay(alignment: .bottom) {
                if let message = error ?? (mapReady && !canFetch && displayed.isEmpty ? "Zoom in to load stations" : nil) {
                    Text(message)
                        .font(.caption)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.regularMaterial)
                        .clipShape(Capsule())
                        .padding(.bottom, 8)
                }
            }
            .sheet(item: $selectedStation) { station in
                NavigationStack {
                    StationDetailView(station: station)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { selectedStation = nil }
                            }
                        }
                }
                .presentationDetents([.medium, .large])
            }
        }
        .onAppear {
            location.startUpdating()
            DispatchQueue.main.async { showNativeMap = true }
        }
        .task { await autoLoad() }
    }

    private func markerTintColor(for station: Station) -> UIColor {
        if station.priceIsOld(prefs.fuel) { return .gray }
        if let dev = eia.deviation(for: station, fuel: prefs.fuel)?.amount {
            if dev < -0.05 { return .systemGreen }
            if dev >  0.05 { return .systemRed }
            return .systemYellow
        }
        return .systemGreen
    }

    /// Keeps the cheapest station in each neighbourhood so markers don't pile up.
    private static func declutter(_ stations: [Station], in region: MKCoordinateRegion, fuel: FuelType) -> [Station] {
        guard stations.count > 15 else { return stations }
        let minSep = min(region.span.latitudeDelta, region.span.longitudeDelta) / 8.0
        var occupied = Set<SIMD2<Int32>>()
        var kept: [Station] = []
        for s in stations.sorted(by: { $0.sortPrice(fuel) < $1.sortPrice(fuel) }) {
            let cell = SIMD2(Int32(floor(s.lat / minSep)), Int32(floor(s.lng / minSep)))
            let crowded = (-1...1).contains { dr in
                (-1...1).contains { dc in occupied.contains(cell &+ SIMD2(Int32(dr), Int32(dc))) }
            }
            if !crowded { kept.append(s); occupied.insert(cell) }
        }
        return kept
    }

    private func autoLoad() async {
        guard let region, canFetch, needsFetch(region) else { return }
        await loadCached(region)
        await refresh()
    }

    /// True for areas we haven't fetched this session, or that now show stale prices.
    private func needsFetch(_ region: MKCoordinateRegion) -> Bool {
        guard fetchedRegions.contains(where: { $0.contains(region.center) }) else { return true }
        return store.stations(in: region).contains(where: \.cacheExpired)
    }

    /// Cache-only read of a padded box around the view, so panning shows stations instantly.
    private func loadCached(_ region: MKCoordinateRegion) async {
        let c = region.center, s = region.span
        if let results = try? await api.fetchBbox(
            minLat: c.latitude - s.latitudeDelta * 0.75, minLng: c.longitude - s.longitudeDelta * 0.75,
            maxLat: c.latitude + s.latitudeDelta * 0.75, maxLng: c.longitude + s.longitudeDelta * 0.75
        ) {
            store.merge(results)
        }
    }

    /// Live fetch; the server refreshes the center from GasBuddy if its cache is stale.
    private func refresh() async {
        guard let region, canFetch, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let radiusKm = max(region.span.latitudeDelta, region.span.longitudeDelta) * 111 / 2
            store.merge(try await api.fetchNearby(lat: region.center.latitude, lng: region.center.longitude, radiusKm: radiusKm))
            fetchedRegions.append(region)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
