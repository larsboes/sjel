import SwiftUI

/// The next step of the project that the task page shows, with the way to change it in place.
struct ProjectStep: View {
    @State private var text = ""
    @State private var isEditing = false
    @FocusState private var isFocused: Bool
    let project: SharedRecord
    let projects: RecordBook
    let tasks: RecordBook
    /// The open tasks of the project.
    let open: [PlanTask]

    private var step: String { project.fields["next"]?.text ?? "" }
    /// The step as the name of a task.
    private var name: String { PlanCapture.recordName(step) }
    private var isTask: Bool { open.contains { $0.title.caseInsensitiveCompare(name) == .orderedSame } }

    var body: some View {
        if isEditing {
            TextField("Next step", text: $text, axis: .vertical).lineLimit(1...5).focused($isFocused)
                .labelsHidden()
                .onAppear { isFocused = true }
                .onChange(of: text) { _, new in
                    // A vertical field takes Return as a new line.
                    if new.hasSuffix("\n") { save(String(new.dropLast())) }
                }
                .accessibilityIdentifier("sjel.project.step.text")
            ForEach(open.filter { $0.title != name }.prefix(5)) { task in
                Button { save(task.title) } label: {
                    Label(task.title, systemImage: "circle").foregroundStyle(.primary).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Makes it the next step")
            }
            HStack {
                Button("Cancel") { isEditing = false }
                Spacer()
                Button("Save") { save(text) }.fontWeight(.semibold).accessibilityIdentifier("sjel.project.step.save")
            }
            .buttonStyle(.borderless)
        } else {
            Button(action: edit) {
                Text(step.isEmpty ? "No next step" : step).foregroundStyle(step.isEmpty ? AnyShapeStyle(SjelText.secondary) : AnyShapeStyle(.primary))
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!projects.isEditable)
            .accessibilityHint("Changes it")
            .accessibilityIdentifier("sjel.project.step")
            if !name.isEmpty, !isTask, tasks.isEditable {
                Button("Make a Task", systemImage: "plus.circle") {
                    // It is next, so the task stands under Next.
                    Task { await tasks.add(name: name, values: ["project": .text(project.name), "priority": "soon"], done: "Task saved: \(name)") }
                }
                .accessibilityIdentifier("sjel.project.step.task")
            }
        }
    }

    private func edit() { (text, isEditing) = (step, true) }
    private func save(_ new: String) {
        let next = new.trimmingCharacters(in: .whitespacesAndNewlines)
        isEditing = false
        guard next != step else { return }
        Task { await projects.save(project, values: ["next": .text(next)], done: next.isEmpty ? "No next step" : "Next step: \(next)") }
    }
}
