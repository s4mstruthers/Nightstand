import SwiftUI

/// Nightstand for iPhone and iPad. The library itself (books, covers, saving, importing, lookups) is the Mac
/// app's own code from `Sources/Nightstand`; what's in this folder is the touch interface over it.
@main
struct NightstandMobileApp: App {
    @State private var model = MobileModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                // Books opened from Files, Mail, AirDrop and other apps.
                .onOpenURL { model.add([$0]) }
        }
        .onChange(of: phase) { _, phase in
            // iOS can end the app at any time once it's in the background, so nothing may wait to be saved.
            if phase != .active { model.store.saveNow() }
        }
    }
}
