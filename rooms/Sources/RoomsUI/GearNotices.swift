import RoomsKit
import SjelKit
import SwiftUI

/// What the owner should know about the items: they can be old, a change still waits, or a change was refused.
/// It shows nothing when everything is up to date.
public struct GearNotices: View {
    let model: GearModel
    public init(_ model: GearModel) { self.model = model }

    public var body: some View {
        if model.state != nil || !model.problems.isEmpty {
            VStack(alignment: .leading, spacing: SjelSpacing.s) {
                if let state = model.state {
                    Label(state, systemImage: "icloud.slash").font(.callout).foregroundStyle(SjelText.secondary)
                }
                ForEach(model.problems) { problem in
                    HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.s) {
                        Label {
                            Text("Your change to “\(problem.change.name ?? problem.change.record.name)” was not saved. \(problem.message)")
                        } icon: { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange) }
                        .font(.callout)
                        Button("Dismiss") { Task { await model.dismiss(problem) } }.buttonStyle(.borderless)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("sjel.gear.notices")
        }
    }
}
