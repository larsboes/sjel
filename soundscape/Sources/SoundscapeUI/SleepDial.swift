import SjelKit
import SoundscapeKit
import SwiftUI

/// The minutes of a night on a round clock of 24 hours, with midnight at the top.
enum SleepDialScale {
    static let day = 24 * 60
    static let step = 5
    /// A shorter or longer night is a slip of the finger.
    static let nights = 2 * 60...14 * 60

    static func angle(_ minutes: Int) -> Angle { .degrees(Double(minutes) / Double(day) * 360 - 90) }

    static func point(_ minutes: Int, center: CGPoint, radius: CGFloat) -> CGPoint {
        let angle = angle(minutes).radians
        return CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
    }

    /// The time under a point, on whole steps.
    static func minutes(at point: CGPoint, center: CGPoint) -> Int {
        let turn = (atan2(point.y - center.y, point.x - center.x) / (2 * .pi) + 0.25) * Double(day)
        return wrap(Int((turn / Double(step)).rounded()) * step)
    }

    static func wrap(_ minutes: Int) -> Int { ((minutes % day) + day) % day }

    /// What the finger holds, and the time under it at the start. The night moves by the difference, so it never jumps.
    struct Grip: Equatable {
        enum End { case bed, wake, both }
        let end: End
        let from: Int
    }

    /// What a finger takes: the nearer end of the night, or the whole night between them.
    static func grip(at point: CGPoint, times: SleepTimes, center: CGPoint, radius: CGFloat, reach: CGFloat) -> Grip? {
        let toBed = distance(point, Self.point(times.bed, center: center, radius: radius))
        let toWake = distance(point, Self.point(times.wake, center: center, radius: radius))
        let touched = minutes(at: point, center: center)
        if min(toBed, toWake) <= reach { return Grip(end: toBed < toWake ? .bed : .wake, from: touched) }
        return wrap(touched - times.bed) < times.length ? Grip(end: .both, from: touched) : nil
    }

    /// The night after the finger moved, or nil when it would get too short or too long.
    static func moved(_ times: SleepTimes, grip: Grip, to minutes: Int) -> SleepTimes? {
        let by = minutes - grip.from
        let next = SleepTimes(bed: grip.end == .wake ? times.bed : wrap(times.bed + by),
                              wake: grip.end == .bed ? times.wake : wrap(times.wake + by))
        return nights.contains(next.length) ? next : nil
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
}

/// Both ends of the night on one ring. Drag an end, or drag the night between them.
struct SleepDial: View {
    let times: SleepTimes
    let windowMinutes: Int
    let profile: SleepProfile
    let change: (SleepTimes) -> Void
    /// After the finger lifts.
    let finish: () -> Void
    @State private var held: (grip: SleepDialScale.Grip, times: SleepTimes)?
    @State private var refused = false

    private static let size: CGFloat = 288
    private static let band: CGFloat = 42
    private var radius: CGFloat { (Self.size - Self.band) / 2 }
    private var center: CGPoint { CGPoint(x: Self.size / 2, y: Self.size / 2) }

    var body: some View {
        ZStack {
            Circle().inset(by: Self.band / 2).stroke(.primary.opacity(0.08), lineWidth: Self.band)
            night
            cycles
            hours
            handle(times.bed, "bed.double.fill", nightAccent)
            handle(times.wake, "alarm.fill", dawnAccent)
            SleepLength(times: times, profile: profile)
        }
        // The ring has a fixed size, so its words grow only as far as they fit.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .frame(width: Self.size, height: Self.size)
        // Only the ring takes the finger, so the page still scrolls from the middle.
        .contentShape(Ring(band: Self.band + 10), eoFill: true)
        .gesture(drag)
        .sensoryFeedback(.selection, trigger: [times.bed / 15, times.wake / 15])
        .frame(maxWidth: .infinity)
        // The two time fields below say and change the same.
        .accessibilityHidden(true)
    }

    private var night: some View {
        let start = SleepDialScale.angle(times.bed), length = Double(times.length) / Double(SleepDialScale.day)
        let window = 1 - Double(min(windowMinutes, times.length)) / Double(max(times.length, 1))
        return Circle()
            .inset(by: Self.band / 2)
            .trim(from: 0, to: length)
            .stroke(AngularGradient(stops: [.init(color: nightAccent, location: 0),
                                            .init(color: nightAccent.mix(with: dawnAccent, by: 0.25), location: length * window),
                                            .init(color: dawnAccent, location: length),
                                            // The round ends reach past the night, each in its own colour.
                                            .init(color: dawnAccent, location: (1 + length) / 2),
                                            .init(color: nightAccent, location: (1 + length) / 2)],
                                    center: .center),
                    style: StrokeStyle(lineWidth: Self.band, lineCap: .round))
            .rotationEffect(start)
    }

    /// A dot at the end of each full sleep cycle.
    private var cycles: some View {
        ForEach(1..<10, id: \.self) { cycle in
            let end = Int((profile.latencyMinutes + Double(cycle) * profile.cycleMinutes).rounded())
            if end < times.length - 20 {
                Circle().fill(.white.opacity(0.75)).frame(width: 5, height: 5)
                    .position(SleepDialScale.point(times.bed + end, center: center, radius: radius))
            }
        }
    }

    private var hours: some View {
        ForEach(0..<24, id: \.self) { hour in
            let place = SleepDialScale.point(hour * 60, center: center, radius: radius - Self.band / 2 - 13)
            if hour.isMultiple(of: 6) {
                Text("\(hour)").font(.caption.weight(.semibold)).foregroundStyle(SjelText.secondary).position(place)
            } else {
                Circle().fill(.primary.opacity(0.25)).frame(width: 2.5, height: 2.5).position(place)
            }
        }
    }

    private func handle(_ minutes: Int, _ symbol: String, _ tint: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(tint.readable(in: .light))
            .frame(width: Self.band - 8, height: Self.band - 8)
            .background(.white, in: .circle)
            .position(SleepDialScale.point(minutes, center: center, radius: radius))
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if held == nil, !refused {
                    if let grip = SleepDialScale.grip(at: value.startLocation, times: times, center: center, radius: radius, reach: 34) {
                        held = (grip, times)
                    } else {
                        refused = true
                    }
                }
                guard let held else { return }
                let touched = SleepDialScale.minutes(at: value.location, center: center)
                if let next = SleepDialScale.moved(held.times, grip: held.grip, to: touched) { change(next) }
            }
            .onEnded { _ in
                if held != nil { finish() }
                held = nil
                refused = false
            }
    }
}

private struct Ring: Shape {
    let band: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path(ellipseIn: rect)
        path.addEllipse(in: rect.insetBy(dx: band, dy: band))
        return path
    }
}

/// How long the night is, and how many full cycles fit.
private struct SleepLength: View {
    let times: SleepTimes
    let profile: SleepProfile

    var body: some View {
        VStack(spacing: 2) {
            Text(times.lengthText).font(.title2.weight(.semibold)).monospacedDigit()
            Text(times.cyclesText(profile)).font(.subheadline).foregroundStyle(SjelText.secondary)
        }
        .contentTransition(.numericText())
    }
}

extension SleepTimes {
    var lengthText: String {
        let (hours, minutes) = length.quotientAndRemainder(dividingBy: 60)
        return minutes == 0 ? "\(hours) h" : "\(hours) h \(minutes) min"
    }

    func cyclesText(_ profile: SleepProfile) -> String {
        let count = cycles(profile)
        return count == 1 ? "1 full cycle" : "\(count) full cycles"
    }

    static func clock(_ minutes: Int) -> String {
        let date = Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }
}

/// When I go to bed and when I get up. Everything here changes the saved plan at once.
struct SleepTimesEditor: View {
    @Bindable var night: SleepCycleController
    /// The night while a finger moves it. The plan is saved when the finger lifts.
    @State private var draft: SleepTimes?
    @State private var naming = false
    @State private var name = ""
    @Environment(\.dynamicTypeSize) private var typeSize

    private var times: SleepTimes { draft ?? night.times }

    var body: some View {
        VStack(spacing: SjelSpacing.l) {
            presets
            SleepDial(times: times, windowMinutes: night.criticalWakeTonight ? SleepCycleController.criticalWakeWindowMinutes : night.windowMinutes,
                      profile: night.profile, change: { draft = $0 }, finish: commit)
            let fields = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(alignment: .top))
            fields {
                field("In bed by", "bed.double.fill", nightAccent, \.bed, id: "soundscape.sleep.bedtime")
                Spacer(minLength: 0)
                field("Up by", "alarm.fill", dawnAccent, \.wake, id: "soundscape.sleep.deadline")
            }
            fullCycles
        }
        .onDisappear(perform: commit)
        .alert("Name this plan", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Save") { night.saveCurrentAsAlarmPreset(name: name) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A plan with the same name changes.")
        }
    }

    private func commit() {
        guard let draft else { return }
        night.times = draft
        self.draft = nil
    }

    private func field(_ title: String, _ symbol: String, _ tint: Color, _ end: WritableKeyPath<SleepTimes, Int>, id: String) -> some View {
        let date = Binding<Date>(
            get: { Calendar.current.date(bySettingHour: times[keyPath: end] / 60, minute: times[keyPath: end] % 60, second: 0, of: Date()) ?? Date() },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                var next = night.times
                next[keyPath: end] = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
                night.times = next
            }
        )
        return VStack(alignment: .leading, spacing: SjelSpacing.xs) {
            Label(title, systemImage: symbol).font(.subheadline.weight(.medium)).foregroundStyle(SjelText.secondary)
            DatePicker(title, selection: date, displayedComponents: .hourAndMinute)
                .labelsHidden()
                .datePickerStyle(.compact)
                .accessibilityIdentifier(id)
        }
    }

    private var presets: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: SjelSpacing.s) {
                ForEach(night.alarmPresets) { preset in
                    SjelChip(preset.name, tint: nightAccent, isSelected: night.uses(preset)) { night.applyAlarmPreset(preset) }
                        .accessibilityHint("Up by \(preset.timeString)")
                        .contextMenu {
                            Button("Delete \(preset.name)", systemImage: "trash", role: .destructive) { night.deleteAlarmPreset(preset) }
                        }
                }
                SjelChip("Save", systemImage: "plus", tint: nightAccent, isSelected: false) {
                    name = ""
                    naming = true
                }
                .accessibilityHint("Saves this wake time as a plan")
            }
        }
        .scrollClipDisabled()
    }

    /// The bedtimes that end a cycle right at the alarm.
    private var fullCycles: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            Text("Bedtimes for full cycles").font(.subheadline).foregroundStyle(SjelText.secondary)
            let row = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: SjelSpacing.s)) : AnyLayout(HStackLayout(spacing: SjelSpacing.s))
            row {
                ForEach([4, 5, 6], id: \.self) { cycles in
                    let bed = SleepTimes.bed(for: cycles, wake: times.wake, profile: night.profile)
                    Button {
                        night.times = SleepTimes(bed: bed, wake: times.wake)
                    } label: {
                        VStack(spacing: 1) {
                            Text(SleepTimes.clock(bed)).font(.headline).monospacedDigit()
                            Text("\(cycles) cycles").font(.caption).foregroundStyle(SjelText.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(nightAccent.opacity(times.bed == bed ? 0.32 : 0.10), in: .rect(cornerRadius: SjelRadius.inset))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(times.bed == bed ? .isSelected : [])
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
