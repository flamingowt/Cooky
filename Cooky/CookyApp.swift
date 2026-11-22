import SwiftUI

@main
struct CookyApp: App {
    init() {
        IngredientIconMapper.shared.onUnmatchedIngredient = { name, category in
            AnalyticsManager.shared.trackUnmatchedIngredient(rawName: name, category: category)
        }
        _ = CloudKitConfigManager.shared
        _ = AnalyticsManager.shared
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(.light)
        }
    }
}

