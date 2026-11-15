import WidgetKit
import SwiftUI

@main
struct CookyWidgetsBundle: WidgetBundle {
    var body: some Widget {
        CookyCalendarWidget()
        CookyQuickImportWidget()
        CookyCategoryMediumWidget()
        CookyRandomCategoryWidget()
        CookyLatestDishWidget()
    }
}

