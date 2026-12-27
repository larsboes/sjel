import SwiftUI

/// The sound and mood pages scroll vertically. Stack the buttons before a label gets cut off.
struct WristButtonRow<Buttons: View>: View {
    @ViewBuilder let buttons: Buttons

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) { buttons }.fixedSize(horizontal: true, vertical: false)
            VStack(spacing: 4) { buttons }
        }
    }
}
