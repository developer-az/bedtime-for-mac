import SwiftUI

/// Bedtime is English-only, so dates and units are too. Region and 12/24-hour preferences still apply.
func englishLocale(_ base: Locale = .current) -> Locale {
    var components = Locale.Components(locale: base)
    components.languageComponents.languageCode = .english
    components.languageComponents.script = nil
    return Locale(components: components)
}

func clockTime(_ date: Date, locale: Locale = englishLocale()) -> String {
    let formatter = DateFormatter()
    formatter.locale = locale
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    formatter.doesRelativeDateFormatting = true
    return formatter.string(from: date)
}

func shortDuration(_ minutes: Int, locale: Locale = englishLocale()) -> String {
    Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated).locale(locale))
}

func quitTitle(armed: Bool) -> String { armed ? "Quit and Cancel Timer" : "Quit Bedtime" }

struct SleepSchedule {
    let date: Date
    let minutes: Int

    init(deadline: DispatchTime, date: Date, now: DispatchTime = .now()) {
        self.date = date
        minutes = (remainingSeconds(until: deadline, now: now) + 59) / 60
    }

    var localTime: String { clockTime(date) }
    var canExtend: Bool { minutes + extensionMinutes <= maximumMinutes }
    var remaining: String { minutes > 0 ? "About \(shortDuration(minutes)) remaining" : "Timer ending…" }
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
    let lastSleep: Date?
    let start: (Int) -> Void
    let extend: () -> Void
    let cancel: () -> Void
    let update: Updater.Status
    let openReleasesPage: () -> Void
    let dismissError: () -> Void
    let quit: (() -> Void)?
    let resize: (CGSize) -> Void

    @ObservedObject var form: DurationForm
    @FocusState private var editingDuration: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text(schedule == nil ? "Sleep timer" : "Sleep scheduled")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                if let schedule {
                    Text(schedule.localTime)
                        .font(.title2.weight(.semibold))
                    Text(schedule.remaining)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Button("Cancel Timer", action: cancel)
                        Button("+\(extensionMinutes) min", action: extend)
                            .disabled(!schedule.canExtend)
                            .help(schedule.canExtend
                                ? "Sleep \(extensionMinutes) minutes later" : "Timers can run for up to 24 hours")
                            .accessibilityLabel("Extend timer by \(extensionMinutes) minutes")
                            .accessibilityHint(schedule.canExtend ? "" : "Timers can run for up to 24 hours.")
                    }
                    .padding(.vertical, 4)
                    Text("Keeps running if you close the window, lock the Mac, or turn off the display. Closing the lid ends it.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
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
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    .overlay(alignment: .topTrailing) {
                        Button("Dismiss", action: dismissError)
                            .controlSize(.small)
                            .offset(y: -2)
                            .accessibilityLabel("Dismiss error")
                            .accessibilitySortPriority(-1)
                    }
                    .accessibilityElement(children: .contain)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text(schedule == nil ? "Sleep in" : "Replace timer")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 8) {
                    ForEach(presetMinutes, id: \.self) { minutes in
                        Button {
                            form.reset()
                            start(minutes)
                        } label: {
                            Text(shortDuration(minutes))
                                .frame(maxWidth: .infinity)
                        }
                        .accessibilityLabel(
                            Text("Sleep in \(Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide).locale(englishLocale())))")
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
                            .accessibilityHint("Enter a whole number from 1 to 1440.")
                        Text("min")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Button("Set Timer", action: startCustom)
                        Button("Cancel", action: form.reset)
                    }
                    .onExitCommand(perform: form.reset)
                    if form.invalid {
                        Label("Enter a whole number from 1 to 1440 minutes.", systemImage: "exclamationmark.circle")
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Button("Custom…") { form.isExpanded = true }
                        .accessibilityHint("Show the custom duration field.")
                }
            }
            if schedule == nil, powerError == nil, let lastSleep {
                SleepReceipt(time: clockTime(lastSleep))
            }
            if schedule == nil, powerError == nil {
                switch update {
                case .none:
                    EmptyView()
                case .ready(let version):
                    Text("Bedtime \(version) installs when no timer or window is open.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                case .manual(let version):
                    HStack(spacing: 4) {
                        Text("Bedtime \(version) is available.")
                            .foregroundStyle(.secondary)
                        Button("Download…", action: openReleasesPage)
                            .buttonStyle(.link)
                    }
                    .font(.caption)
                    .help("Bedtime can’t replace this copy itself")
                }
            }
            if let quit {
                Divider()
                HStack {
                    Spacer()
                    Button(quitTitle(armed: schedule != nil), action: quit)
                        .controlSize(.small)
                }
            }
        }
        .environment(\.locale, englishLocale())
        .padding(quit == nil ? 20 : 16)
        .frame(width: quit == nil ? 380 : 340)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGSize.self, of: { $0.size }, action: resize)
    }

    private func startCustom() {
        guard let minutes = customMinutes(form.text) else {
            form.invalid = true
            editingDuration = true
            AccessibilityNotification.Announcement("Enter a whole number from 1 to 1440 minutes.").post()
            return
        }
        editingDuration = false
        form.reset()
        start(minutes)
    }
}
