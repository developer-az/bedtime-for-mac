import SwiftUI

struct SleepSchedule {
    let date: Date
    let minutes: Int

    init(deadline: DispatchTime, now: DispatchTime = .now(), date: Date = .now) {
        let nanos = max(deadline.uptimeNanoseconds, now.uptimeNanoseconds) - now.uptimeNanoseconds
        self.date = date.addingTimeInterval(Double(nanos) / 1_000_000_000)
        minutes = (remainingSeconds(until: deadline, now: now) + 59) / 60
    }

    var localTime: String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter.string(from: date)
    }

    var remaining: String {
        guard minutes > 0 else { return "Timer ending…" }
        return Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }
}

@MainActor
final class DurationForm: ObservableObject {
    @Published var isExpanded = false
    @Published var text = ""
    @Published var invalid = false

    func reset() {
        isExpanded = false
        text = ""
        invalid = false
    }
}

struct TimerPopover: View {
    let schedule: SleepSchedule?
    let powerError: String?
    let start: (Int) -> Void
    let cancel: () -> Void
    let quit: (() -> Void)?
    let resize: (CGSize) -> Void

    @ObservedObject var form: DurationForm
    @FocusState private var editingDuration: Bool

    private let presets = [30, 60, 120, 240]
    private let units: Set<Duration.UnitsFormatStyle.Unit> = [.hours, .minutes]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text(schedule == nil ? "Sleep timer" : "Sleep scheduled")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                if let schedule {
                    Text(schedule.localTime)
                        .font(.title2.weight(.semibold))
                    if schedule.minutes > 0 {
                        Text("About \(schedule.remaining) remaining")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .help(quit == nil ? "Updates when you return to this window." : "Updates when you open the popover.")
                    } else {
                        Text(schedule.remaining)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Button("Cancel Timer", action: cancel)
                        .padding(.top, 4)
                } else {
                    Text("Keep your Mac awake until the timer ends, then put it to sleep. Your display can still sleep.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let powerError {
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Timer error").fontWeight(.semibold)
                        Text(powerError)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                }
                .accessibilityElement(children: .combine)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text(schedule == nil ? "Sleep in" : "Replace timer")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 8) {
                    ForEach(presets, id: \.self) { minutes in
                        let duration = Duration.seconds(minutes * 60)
                        Button {
                            form.reset()
                            start(minutes)
                        } label: {
                            Text(duration.formatted(.units(allowed: units, width: .abbreviated)))
                                .frame(maxWidth: .infinity)
                        }
                        .accessibilityLabel(
                            Text("Sleep in \(duration.formatted(.units(allowed: units, width: .wide)))")
                        )
                    }
                }
                if form.isExpanded {
                    HStack(spacing: 8) {
                        Text("Custom")
                        TextField("Custom duration in minutes", text: $form.text, prompt: Text("1–1440"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .focused($editingDuration)
                            .onAppear { editingDuration = true }
                            .onChange(of: form.text) { form.invalid = false }
                            .onSubmit(startCustom)
                            .accessibilityLabel("Custom duration in minutes")
                            .accessibilityHint("Enter a whole number from 1 to 1,440.")
                        Text("min")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Button("Set Timer", action: startCustom)
                        Button("Cancel", action: form.reset)
                    }
                    .onExitCommand(perform: form.reset)
                    if form.invalid {
                        Label("Enter a whole number from 1 to 1,440 minutes.", systemImage: "exclamationmark.circle")
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Button("Custom…") { form.isExpanded = true }
                        .accessibilityHint("Show the custom duration field.")
                }
            }
            if let quit {
                Divider()
                HStack {
                    Spacer()
                    Button("Quit Bedtime", action: quit)
                        .controlSize(.small)
                }
            }
        }
        .padding(quit == nil ? 20 : 16)
        .frame(width: quit == nil ? 380 : 340)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGSize.self, of: { $0.size }, action: resize)
        .onChange(of: powerError) {
            if let powerError {
                AccessibilityNotification.Announcement("Timer error. \(powerError)").post()
            }
        }
    }

    private func startCustom() {
        guard let minutes = customMinutes(form.text) else {
            form.invalid = true
            editingDuration = true
            AccessibilityNotification.Announcement("Enter a whole number from 1 to 1,440 minutes.").post()
            return
        }
        editingDuration = false
        form.reset()
        start(minutes)
    }
}
