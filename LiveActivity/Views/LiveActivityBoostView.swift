import SwiftUI
import WidgetKit

/// Boost's meal phase and dose, coloured as on the AAPS Boost meal widget.
struct LiveActivityBoostView: View {
    let boost: LiveActivityAttributes.BoostLine

    private var phaseColor: Color {
        switch boost.mealState {
        case "OBSERVING": return Color(red: 1.0, green: 0.757, blue: 0.027) // #FFC107
        case "CONFIRMED": return Color(red: 1.0, green: 0.431, blue: 0.251) // #FF6E40
        case "COMMITTED": return Color(red: 1.0, green: 0.596, blue: 0.0) // #FF9800
        case "RECOVERING": return Color(red: 0.149, green: 0.776, blue: 0.855) // #26C6DA
        default: return Color(red: 0.471, green: 0.565, blue: 0.612) // #78909C
        }
    }

    private var doseColor: Color {
        switch boost.doseTone {
        case .limited: return Color(red: 0.957, green: 0.843, blue: 0.0) // #F4D700
        case .raised: return Color(red: 0.259, green: 0.647, blue: 0.961) // #42A5F5
        case .plain: return .primary
        }
    }

    // One line, as the lock-screen Live Activity has little height to spare.
    var body: some View {
        (
            Text(boost.phase).fontWeight(.semibold).foregroundColor(phaseColor)
                + Text(" · ") + Text(boost.dose).foregroundColor(doseColor)
        )
        .font(.footnote)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
