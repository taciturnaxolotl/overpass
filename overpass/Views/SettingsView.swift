import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var store: StationStore
    @ObservedObject private var prefs = Preferences.shared
    @State private var showClearConfirm = false
    @State private var devTapCount = 0
    @State private var showDevSettings = false

    var body: some View {
        NavigationStack {
            Form {
                fuelSection
                bestValueSection
                cacheSection
                aboutSection
            }
            .navigationTitle("Settings")
            .confirmationDialog(
                "Clear on-device cache?",
                isPresented: $showClearConfirm,
                titleVisibility: .visible
            ) {
                Button("Clear \(store.byId.count) stations", role: .destructive) {
                    store.clear()
                }
            } message: {
                Text("Station data will be re-fetched from the server when you next open the map.")
            }
            .sheet(isPresented: $showDevSettings) {
                DeveloperSettingsSheet(api: api)
            }
        }
    }

    // MARK: - Sections

    private var fuelSection: some View {
        Section {
            Picker("Fuel", selection: $prefs.fuel) {
                ForEach(FuelType.allCases) { Text($0.rawValue).tag($0) }
            }
            Toggle("Hide membership stations", isOn: $prefs.hideMembership)
        } footer: {
            Text("Costco, Sam's Club and BJ's need a paid membership to fill up.")
        }
    }

    private var bestValueSection: some View {
        Section {
            Stepper(value: $prefs.mpg, in: 10...60, step: 1) {
                LabeledContent("Fuel economy", value: "\(Int(prefs.mpg)) mpg")
            }
            Stepper(value: $prefs.tankGallons, in: 5...40, step: 1) {
                LabeledContent("Tank size", value: "\(Int(prefs.tankGallons)) gal")
            }
        } header: {
            Text("Best Value Sort")
        } footer: {
            Text("Used to estimate the real cost of driving to a cheaper station.")
        }
    }

    private var cacheSection: some View {
        Section("Cache") {
            LabeledContent("Cached stations") {
                Text("\(store.byId.count)")
                    .foregroundStyle(.secondary)
            }
            Button("Clear Cache", role: .destructive) {
                showClearConfirm = true
            }
            .disabled(store.byId.isEmpty)
        }
    }

    private var aboutSection: some View {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"

        return Section {
            LabeledContent("Version", value: "\(version) (\(build))")
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
                .onTapGesture {
                    devTapCount += 1
                    if devTapCount >= 7 {
                        devTapCount = 0
                        showDevSettings = true
                    }
                }
        } footer: {
            HStack {
                Spacer()
                Text("Made with ♥ by [Kieran Klukas](https://dunkirk.sh)")
                Spacer()
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.top, 8)
        }
    }
}

// MARK: - Developer Settings Sheet

private struct DeveloperSettingsSheet: View {
    let api: APIClient

    @AppStorage("sh.dunkirk.overpass.onboarding_shown") private var onboardingShown = false
    @State private var baseURL: String = ""
    @State private var deviceSecret: String = ""
    @State private var registrationError: String?
    @State private var isRegistering = false
    @State private var hasApiKey = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Hi! If you found this I bet you like breaking things. Shoot me an email and negotiate your price :)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                }

                Section("Server") {
                    TextField("Base URL", text: $baseURL, prompt: Text("https://overpass.dunkirk.sh"))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                }

                Section("Authentication") {
                    if hasApiKey {
                        Label("API key registered", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                        Button("Reset API key", role: .destructive) {
                            KeychainService.delete(forKey: "user_api_key")
                            hasApiKey = false
                        }
                    } else {
                        SecureField("Device secret", text: $deviceSecret)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)

                        Button(isRegistering ? "Registering…" : "Register API key") {
                            Task { await register() }
                        }
                        .disabled(isRegistering || deviceSecret.isEmpty || baseURL.isEmpty)

                        if let error = registrationError {
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                }

                Section("Onboarding") {
                    Button("Show Onboarding Again") {
                        onboardingShown = false
                    }
                }
            }
            .navigationTitle("Developer")
            .navigationBarTitleDisplayMode(.inline)
        }
        .onAppear {
            baseURL = api.baseURL
            deviceSecret = KeychainService.load(forKey: "device_secret") ?? ""
            hasApiKey = KeychainService.load(forKey: "user_api_key") != nil
        }
        .onChange(of: baseURL) { _, new in api.baseURL = new }
        .onChange(of: deviceSecret) { _, new in
            if new.isEmpty {
                KeychainService.delete(forKey: "device_secret")
            } else {
                KeychainService.save(new, forKey: "device_secret")
            }
        }
    }

    private func register() async {
        isRegistering = true
        registrationError = nil
        do {
            try await api.registerKey()
            hasApiKey = true
        } catch {
            registrationError = error.localizedDescription
        }
        isRegistering = false
    }
}
