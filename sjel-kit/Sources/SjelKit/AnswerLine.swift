import SwiftUI

/// Says once why an answer is missing, and how old the copy is.
public struct AnswerLine<Answer: HomelabAnswer>: View {
    let model: SavedAnswerModel<Answer>

    public init(model: SavedAnswerModel<Answer>) { self.model = model }

    public var body: some View {
        let age = model.answer.map { "As of \($0.savedAt.formatted(date: Calendar.current.isDateInToday($0.savedAt) ? .omitted : .abbreviated, time: .shortened))." }
        let text = [model.problem?.localizedDescription ?? (model.hasServer ? nil : "This build has no homelab address."), age].compactMap(\.self)
        // Until the first answer comes, a recent copy is not worth a word.
        if model.problem != nil || !model.hasServer || model.answer?.isOld() == true {
            Text(text.joined(separator: " ")).font(.subheadline).foregroundStyle(SjelText.secondary)
                .padding(.horizontal, SjelSpacing.xs).accessibilityIdentifier("sjel.answer.age")
        }
    }
}
