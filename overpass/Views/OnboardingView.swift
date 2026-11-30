import SwiftUI

struct OnboardingView: View {
    @AppStorage("sh.dunkirk.overpass.onboarding_shown") private var onboardingShown = false

    var body: some View {
        VStack(spacing: 0) {
            Spacer()

            VStack(spacing: 16) {
                Image(systemName: "fuelpump.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(.red)

                VStack(spacing: 6) {
                    Text("Overpass")
                        .font(.largeTitle.bold())
                    Text("Find the cheapest gas near you.")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            VStack(spacing: 16) {
                Button {
                    onboardingShown = true
                } label: {
                    Text("Go find some gas!")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 40)
        }
        .interactiveDismissDisabled()
    }
}


