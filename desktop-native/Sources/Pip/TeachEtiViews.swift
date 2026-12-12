import SwiftUI

// MARK: - Teach Eti views. Same palette, sizes and motion as the rest of Etc. (Theme.swift).
// No new colours: honey for what can be pressed, cream/wash/tint surfaces, ink text, bronze edges.

/// The window card on Home: "Teach Eti" → live recording (apps, captured steps, crops) → Save routine.
struct TeachEtiCard: View {
    @Bindable var teach: TeachEtiModel
    /// Shows "Play demo" (made-up items, nothing is written).
    var demo = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    private var strong: Bool { contrast == .increased }

    private var recording: Bool { teach.session.isRecording }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if recording {
                apps
                steps
                footer
                if teach.live { Quiet("Window images stay on this Mac. Save before two minutes or cancel to discard.") }
            } else {
                if let bridge = teach.bridge {
                    Picker("Mode", selection: $teach.live) {
                        Text("Preview").tag(false)
                        Text("On this Mac").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .disabled(teach.ownsPill || bridge.busy || bridge.recording != nil)
                    if teach.live { liveControls(bridge) }
                }
                if demo && !teach.live { previews }
                if !teach.live && !teach.saved.isEmpty { saved }
            }
            if !recording, !teach.refinements.isEmpty {
                ChipFlow(spacing: 5) {
                    ForEach(Array(teach.refinements.suffix(4).enumerated()), id: \.offset) { _, note in
                        RefinementChip(text: note)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(recording ? Theme.wash : .white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(strong ? Theme.ink : (recording ? Theme.honey : Theme.line),
                          lineWidth: strong ? 2 : (recording ? 1.5 : 1)))
        .animation(reduceMotion ? Theme.fade : Theme.grow, value: recording)
        .animation(reduceMotion ? Theme.fade : Theme.grow, value: teach.session.capturedSteps.count)
    }

    private func liveControls(_ bridge: TeachBridge) -> some View {
        @Bindable var bridge = bridge
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Menu(bridge.watchesAll ? "All eligible apps" : "Apps for this routine") {
                    ForEach(bridge.appChoices, id: \.self) { app in
                        Toggle(app, isOn: Binding(
                            get: { bridge.apps.contains(app) },
                            set: { bridge.selectApp(app, enabled: $0) }))
                    }
                }
                .disabled(bridge.watchesAll)
                Toggle("Visual clicks", isOn: $bridge.visualClicks)
                    .help("Find controls by comparing local window screenshots. Review the orange ring before each click.")
            }
            .disabled(bridge.busy)
            if bridge.visualClicks {
                Quiet("Pause briefly before clicking a distinct icon. Window images stay on this Mac.")
            }
            if !bridge.saved.isEmpty {
                HStack {
                    Menu("Saved routines") {
                        ForEach(bridge.saved) { routine in
                            Button(routine.name) { bridge.prepare(routine.id) }
                        }
                    }
                    .disabled(!teach.canStart || bridge.apps.isEmpty)
                    if bridge.matching {
                        Button("Stop") { bridge.cancel() }
                    } else {
                        Button("Match recording") { bridge.match() }
                            .disabled(!teach.canStart || bridge.apps.isEmpty)
                    }
                }
            }
            if !bridge.message.isEmpty { Quiet(bridge.message) }
            if bridge.needsRecordingAccess {
                Button("Review permissions", action: bridge.reviewAccess)
                    .buttonStyle(EtiButtonStyle(kind: .quiet))
            }
            if let recording = bridge.recording {
                Text(recording.name).font(Theme.body(.semibold))
                DisclosureGroup("\(recording.steps.count) recorded steps") {
                    ForEach(Array(recording.steps.enumerated()), id: \.offset) { index, text in
                        Quiet("\(index + 1). \(text)" + (index == recording.trigger ? " · already performed" : ""))
                    }
                }
                ForEach(recording.inputs) { field in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(field.label).font(Theme.small(.medium))
                        TextField("Value for this run", text: Binding(
                            get: { bridge.values[field.id] ?? "" },
                            set: { bridge.values[field.id] = $0 }))
                        .disabled(bridge.busy)
                    }
                }
                if !recording.fileMode.isEmpty {
                    Quiet("Choose a destination. Eti will write a new copy and leave the original intact.")
                } else {
                    Quiet("Switch to the requested app. Check each action, then press Control-Return to approve or Escape to stop.")
                }
                HStack {
                    Button(bridge.busy ? "Stop" : "Cancel") {
                        if teach.ownsPill { teach.waveOff() } else { bridge.cancel() }
                    }
                    Spacer()
                    Button(recording.fileMode.isEmpty ? "Run routine" : "Choose file…") { bridge.replay() }
                        .buttonStyle(EtiButtonStyle(kind: .honey))
                        .disabled(!bridge.canReplay)
                }
            } else if !bridge.matching {
                Divider()
                HStack {
                    Picker("Example", selection: $bridge.example) {
                        Text("PDF invoices → Excel").tag(1)
                        Text("Notes → Word").tag(2)
                        Text("Expense form").tag(3)
                        Text("Mail → Reminders").tag(4)
                    }
                    Button("Review files") { bridge.choose() }
                        .buttonStyle(EtiButtonStyle(kind: .quiet))
                }
                .disabled(!teach.canStart)
                Quiet("Choose a bundled example or drop demo-kit files here.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { files, _ in
            guard bridge.recording == nil, teach.canStart, !files.isEmpty, files.allSatisfy(\.isFileURL) else { return false }
            bridge.choose(files)
            return true
        }
    }

    // MARK: Parts

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            WindowDog(state: recording ? .offer : (teach.saved.isEmpty ? .hello : .done), awake: recording, size: 46)
            VStack(alignment: .leading, spacing: 2) {
                Text(recording ? (teach.isPreview ? "Recording preview" : "Recording routine") : "Teach Eti")
                    .font(Theme.body(.semibold))
                if recording {
                    HStack(spacing: 6) {
                        RecordDot()
                        Text("\(teach.session.elapsedText) · \(teach.session.stepCountText)")
                            .monospacedDigit()
                            .contentTransition(reduceMotion ? .opacity : .numericText())
                    }
                    .font(Theme.small(.medium))
                    .foregroundStyle(Theme.quietInk)
                } else {
                    Quiet(teach.live ? (teach.bridge?.scopeText ?? "Choose apps") + " · Up to 2 min"
                                     : "Try an example. No apps are recorded or changed.")
                }
            }
            Spacer(minLength: 8)
            if recording {
                Button("Cancel") { teach.cancelRecording() }
                    .buttonStyle(EtiButtonStyle(kind: .quiet))
                Button { teach.finishRecording() } label: {
                    Label("Save routine", systemImage: "checkmark")
                }
                .buttonStyle(EtiButtonStyle(kind: .honey))
                .disabled(!teach.canFinish)
            } else {
                Button { teach.startRecording() } label: {
                    Label(teach.live ? "Record a routine" : "Preview recording", systemImage: "record.circle")
                }
                .buttonStyle(EtiButtonStyle(kind: .honey))
                .disabled(!teach.canStart || (teach.live && (teach.bridge?.apps.isEmpty != false || teach.bridge?.recording != nil)))
                .accessibilityHint(teach.live ? "Record until you save or cancel" : "Show simulated steps for this example")
            }
        }
    }

    private var apps: some View {
        HStack(spacing: 6) {
            Text(teach.isPreview ? "Example apps" : "Apps used").font(Theme.small()).foregroundStyle(Theme.quietInk)
            Text(teach.session.appsLine).font(Theme.small(.semibold)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var steps: some View {
        VStack(spacing: 0) {
            if teach.session.capturedSteps.isEmpty {
                Quiet(teach.isPreview ? "The first example step will appear here." : "Waiting for your first step.")
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            let steps = teach.session.capturedSteps
            if steps.count > 4 {
                Text(steps.count == 5 ? "1 earlier step" : "\(steps.count - 4) earlier steps")
                    .font(Theme.small()).padding(.vertical, 4)
            }
            ForEach(Array(steps.enumerated().suffix(4)), id: \.element.id) { index, step in
                if index > 0 { Rectangle().fill(strong ? Theme.ink : Theme.line).frame(height: 1) }
                RecordedStepRow(number: index + 1, step: step)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
            }
        }
        .background(.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line))
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: "viewfinder").font(.system(size: 11, weight: .semibold))
            let count = teach.session.cropCount
            let noun = count == 1 ? "image" : "images"
            Text(teach.isPreview ? "\(count) sample \(noun)" : "\(count) \(noun) on this Mac")
                .lineLimit(1)
            Spacer(minLength: 8)
            TextField("Routine name", text: $teach.session.blueprintName)
                .textFieldStyle(.plain)
                .font(Theme.small(.medium))
                .padding(.horizontal, 9)
                .frame(width: 186, height: 26)
                .background(.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(strong ? Theme.ink : Theme.bronze))
                .accessibilityLabel("Name of the routine")
        }
        .font(Theme.small())
        .foregroundStyle(Theme.quietInk)
    }

    private var previews: some View {
        HStack(spacing: 10) {
            Picker("Example", selection: $teach.scenario) {
                ForEach(TeachEtiDemoFixtures.Scenario.allCases) { scenario in
                    Text(scenario.title).tag(scenario)
                }
            }
            .pickerStyle(.menu)
            .font(Theme.small(.medium))
            .frame(maxWidth: 250)
            Spacer(minLength: 0)
            Button("Play demo") { teach.playDemo() }
                .buttonStyle(EtiButtonStyle(kind: .quiet))
        }
        .disabled(!teach.canStart)
    }

    private var saved: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.seal").font(.system(size: 12, weight: .semibold))
            Text("Saved in this preview · \(teach.saved.prefix(2).joined(separator: ", "))")
                .font(Theme.small(.medium))
                .lineLimit(1)
            Spacer(minLength: 8)
        }
    }
}

/// One captured step: number, what was touched, in which app, what it holds on to, and a crop badge.
struct RecordedStepRow: View {
    var number: Int
    var step: RecordedStep

    var body: some View {
        HStack(spacing: 10) {
            Text("\(number)")
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .frame(width: 20, height: 20)
                .background(Theme.honey, in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(step.controlLabel).font(Theme.body(.medium)).lineLimit(1)
                HStack(spacing: 5) {
                    Text(step.appName)
                    Text("·")
                    Image(systemName: step.anchorKind.symbol).font(.system(size: 10, weight: .semibold))
                    Text(step.anchorKind.label)
                }
                .font(Theme.small())
                .foregroundStyle(Theme.quietInk)
            }
            Spacer(minLength: 8)
            if step.hasKeyframeCrop {
                HStack(spacing: 4) {
                    Image(systemName: "viewfinder").font(.system(size: 10, weight: .semibold))
                    Text("Crop")
                }
                .font(Theme.small(.semibold))
                .padding(.horizontal, 8)
                .frame(height: 20)
                .background(Theme.wash, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.bronze.opacity(0.45)))
                .accessibilityLabel("Keyframe screenshot kept")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }
}

/// A small ink dot that breathes while Eti records. Still under Reduce Motion.
struct RecordDot: View {
    var size: CGFloat = 7
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathing = false

    var body: some View {
        Circle()
            .fill(Theme.ink)
            .frame(width: size, height: size)
            .overlay(Circle().stroke(Theme.bronze.opacity(0.6), lineWidth: 3).scaleEffect(breathing ? 1.9 : 1)
                .opacity(breathing ? 0 : 0.8))
            .onChange(of: reduceMotion, initial: true) { _, reduced in breathing = !reduced }
            .animation(reduceMotion ? nil : .easeOut(duration: 1.2).repeatForever(autoreverses: false), value: breathing)
            .accessibilityHidden(true)
    }
}

/// The recording pill's end: the apps in use, quiet, then the honey Done chip.
struct TeachPillAccessory: View {
    var teach: TeachPillLook
    var strong: Bool
    var onDone: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if !teach.apps.isEmpty {
                Text(teach.apps)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(strong ? Theme.ink : Theme.quietInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 144)
            }
            Button(action: onDone) {
                HStack(spacing: 6) {
                    RecordDot(size: 6)
                    Text("Done")
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .modifier(Chip(strong: strong))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!teach.canFinish)
            .opacity(teach.canFinish ? 1 : 0.55)
            .accessibilityLabel("Done recording")
            .accessibilityHint(teach.canFinish ? "Control Return saves the routine" : "Add a step and a routine name first")
        }
    }
}

/// On the routine card, under where it goes: "88% match · Instant"; open, the true signals as chips.
struct ConfidenceStrip: View {
    var confidence: BlueprintConfidence
    var open: Bool
    var strong: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: confidence.executionMode.symbol).font(.system(size: 10, weight: .bold))
                    Text(confidence.badge).monospacedDigit()
                }
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(Theme.wash, in: Capsule())
                .overlay(Capsule().strokeBorder(strong ? Theme.ink : Theme.bronze.opacity(0.45)))
                Spacer(minLength: 0)
                if !open {
                    Text(confidence.whyTitle)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.quietInk)
                }
            }
            if open {
                ChipFlow(spacing: 5) {
                    ForEach(Array(confidence.matchedSignals.prefix(4).enumerated()), id: \.offset) { _, signal in
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                            Text(signal).lineLimit(1)
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, 8)
                        .frame(height: 20)
                        .background(Theme.tint, in: Capsule())
                    }
                }
                .transition(.opacity)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(confidence.percent) percent match, \(confidence.executionMode.label). \(confidence.matchedSignals.joined(separator: ", "))")
    }
}

/// The card's last line after a run: checking, fixing with mouse and keys, or checked.
struct ReviewLine: View {
    var state: CompletionReviewState
    var strong: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(Theme.ink.opacity(strong ? 1 : 0.14)).frame(height: 1)
                .padding(.vertical, 6)
            HStack(spacing: 7) {
                Image(systemName: state.symbol)
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 14)
                    .symbolEffect(.pulse, options: .repeating, isActive: state.isBusy && !reduceMotion)
                Text(state.detail)
                    .lineLimit(1)
                    .contentTransition(.opacity)
                Spacer(minLength: 0)
                if case .selfHealing(_, let attempt, let maxAttempts) = state {
                    Text("\(attempt)/\(maxAttempts)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .monospacedDigit()
                        .padding(.horizontal, 7)
                        .frame(height: 18)
                        .background(Theme.honey, in: Capsule())
                }
            }
            .font(.system(size: 12, weight: state.isBusy ? .regular : .semibold))
            .foregroundStyle(state.isBusy && !strong ? Theme.quietInk : Theme.ink)
        }
        .animation(Theme.fade, value: state)
        .accessibilityElement(children: .combine)
    }
}

/// Chips that wrap onto the next line when the card is full.
struct ChipFlow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let limit = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? .greatestFiniteMagnitude
        var x: CGFloat = 0
        var y: CGFloat = 0
        var row: CGFloat = 0
        var widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: limit, height: nil))
            if x > 0, x + size.width > limit {
                x = 0
                y += row + spacing
                row = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            row = max(row, size.height)
        }
        return CGSize(width: limit == .greatestFiniteMagnitude ? widest : limit, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var row: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += row + spacing
                row = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}

/// The click-to-talk mic on a Teach Eti offer or review pill. Same honey chip as the other mic,
/// but a click, not a hold: first click listens, second click stops and saves the improvement.
struct TeachMicButton: View {
    var voice: TeachVoiceLook
    var strong: Bool
    var onClick: () -> Void
    @State private var since = Date()

    var body: some View {
        Button(action: onClick) {
            HStack(spacing: 5) {
                Image(systemName: voice.listening ? "mic.fill" : "mic")
                    .font(.system(size: 11, weight: .semibold))
                if voice.listening {
                    LevelWave(level: voice.level, startedAt: since, endsAt: nil)
                        .animation(.linear(duration: 0.1), value: voice.level)
                        .frame(minWidth: LevelWave.size.width)
                } else if voice.settling {
                    LevelWave(level: 0, startedAt: since, endsAt: nil, live: false)
                        .frame(minWidth: LevelWave.size.width)
                }
            }
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Theme.ink.opacity(voice.listening ? 0.12 : 0), in: Capsule())
            .modifier(Chip(strong: strong || voice.listening, edged: !voice.settling))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(voice.settling)
        .onChange(of: voice.listening) { _, on in if on { since = Date() } }
        .animation(Theme.fade, value: voice.listening)
        .accessibilityLabel(voice.listening ? "Microphone is on" : "Say an improvement")
        .accessibilityHint(voice.listening ? "Click again to stop and save what you said."
                                           : "Click, say an improvement or correction, click again.")
    }
}

/// Spoken improvements as warm note chips: honey tint, bronze edge, ink text.
struct RefinementNotes: View {
    var notes: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(Theme.ink.opacity(0.14)).frame(height: 1)
                .padding(.vertical, 6)
            ChipFlow(spacing: 5) {
                ForEach(Array(notes.suffix(3).enumerated()), id: \.offset) { _, note in
                    RefinementChip(text: note)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Your improvements: \(notes.joined(separator: ", "))")
    }
}

struct RefinementChip: View {
    var text: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "mic.fill").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.bronze)
            Text("“\(text)”").lineLimit(1)
        }
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 8)
        .frame(height: 20)
        .background(Theme.wash, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.bronze.opacity(0.45)))
    }
}
