import AppKit
import PipCore
import SwiftUI

// The first start after "What I watch": Eti walks past the work apps on this Mac, then says where
// it can start. `--demo-setup` plays the same walk with made-up work in other apps.

/// An app's own icon if it is installed, else the bundled logo (preview only), else its first letter.
struct AppLogo: View {
    var stop: SetupTour.Stop
    var size: CGFloat

    var body: some View {
        if let image = Self.image(stop) {
            Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).fill(Theme.bronze)
                .overlay(Text(stop.name.prefix(1)).font(.system(size: size * 0.55, weight: .bold)).foregroundStyle(.white))
                .frame(width: size, height: size)
        }
    }

    @MainActor private static var kept: [String: NSImage] = [:]

    @MainActor private static func image(_ stop: SetupTour.Stop) -> NSImage? {
        if let image = kept[stop.id] { return image }
        let image: NSImage?
        if let id = stop.bundleID {
            image = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { NSWorkspace.shared.icon(forFile: $0.path) }
        } else {
            image = Bundle.main.url(forResource: stop.id, withExtension: "png", subdirectory: "logos").flatMap(NSImage.init(contentsOf:))
        }
        kept[stop.id] = image
        return image
    }
}

/// The whole dog, for the walk only. The head is the one from the pill.
struct WalkingDog: View {
    enum Gait { case walking, looking, standing }
    var gait: Gait
    var happy = false
    var width: CGFloat

    private static let box = CGSize(width: 132, height: 112)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { timeline in
            figure(reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate)
        }
        .frame(width: Self.box.width, height: Self.box.height)
        .scaleEffect(width / Self.box.width, anchor: .topLeading)
        .frame(width: width, height: width * Self.box.height / Self.box.width, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    private func figure(_ t: Double) -> some View {
        let walking = gait == .walking && !reduceMotion
        let step = walking ? 24 * sin(t * 2 * .pi / 0.56) : 0
        let wag = 3 + 13 * sin(t * 2 * .pi / (gait == .looking ? 0.5 : 1.1))
        let nose = sin(t * 2 * .pi / 0.68)
        return ZStack(alignment: .topLeading) {
            tail.fill(Color(red: 0.851, green: 0.667, blue: 0.235)).rotationEffect(.degrees(wag), anchor: UnitPoint(x: 0.18, y: 0.55))
            leg(x: 34, y: 76, height: 32, angle: -step, far: true)
            leg(x: 76, y: 76, height: 32, angle: step, far: true)
            Capsule().fill(LinearGradient(colors: [Self.light, Self.dark], startPoint: .top, endPoint: .bottom))
                .frame(width: 78, height: 42).offset(x: 18, y: 48)
            leg(x: 24, y: 76, height: 33, angle: step, far: false)
            leg(x: 86, y: 74, height: 35, angle: -step, far: false)
            WindowDog(state: happy ? .done : .hello, awake: true, size: 77)
                .rotationEffect(.degrees(gait == .looking ? 11 + 2 * nose : 0), anchor: UnitPoint(x: 0.4, y: 0.8))
                .offset(x: 52 + (gait == .looking ? 7 + 2 * nose : 0), y: gait == .looking ? 19 + 3 * nose : 0)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: gait)
        }
        .frame(width: Self.box.width, height: Self.box.height, alignment: .topLeading)
        .offset(y: walking ? -1.5 + 1.5 * cos(t * 4 * .pi / 0.56) : 0)
    }

    private static let light = Color(red: 0.976, green: 0.875, blue: 0.541)
    private static let dark = Color(red: 0.89, green: 0.718, blue: 0.282)

    private func leg(x: CGFloat, y: CGFloat, height: CGFloat, angle: Double, far: Bool) -> some View {
        Capsule().fill(far ? Color(red: 0.769, green: 0.592, blue: 0.227) : Color(red: 0.922, green: 0.765, blue: 0.341))
            .frame(width: far ? 11 : 12, height: height)
            .rotationEffect(.degrees(angle), anchor: UnitPoint(x: 0.5, y: 0.05))
            .offset(x: x, y: y)
    }

    private var tail: Path {
        Path { path in
            path.move(to: CGPoint(x: 24, y: 62))
            path.addCurve(to: CGPoint(x: 10, y: 32), control1: CGPoint(x: 8, y: 58), control2: CGPoint(x: 4, y: 42))
            path.addCurve(to: CGPoint(x: 17, y: 36), control1: CGPoint(x: 13, y: 28), control2: CGPoint(x: 18, y: 31))
            path.addCurve(to: CGPoint(x: 31, y: 53), control1: CGPoint(x: 16, y: 45), control2: CGPoint(x: 22, y: 50))
            path.closeSubpath()
        }
    }
}

/// One app as a small drawn window. Its content is always a drawing, never the person's data.
private struct MiniWindow: View {
    var stop: SetupTour.Stop
    var lit: Int        // how many of `hits` are lit
    var known: Bool     // the dog has been here
    var preview: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                AppLogo(stop: stop, size: 24)
                Text(stop.name).font(Theme.body(.semibold))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 40)
            .background(Theme.tint)
            content.padding(EdgeInsets(top: 11, leading: 20, bottom: 12, trailing: 12))
        }
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line))
        .overlay(alignment: .topTrailing) {
            if known, !preview {
                Text(stop.worksNow ? "Works now" : "Not yet")
                    .font(Theme.small(.semibold))
                    .padding(.horizontal, 9)
                    .frame(height: 22)
                    .background(stop.worksNow ? Theme.honey : Theme.line, in: Capsule())
                    .padding(9)
                    .transition(.opacity)
            }
        }
        .shadow(color: Theme.paperShadow, radius: 6, y: 3)
    }

    @ViewBuilder private var content: some View {
        switch stop.layout {
        case .sheet: grid(columns: 1, rows: 5)
        case .list: grid(columns: 1, rows: 4)
        case .form: grid(columns: 2, rows: 4)
        case .board: grid(columns: 3, rows: 3)
        case .chat:
            GeometryReader { box in
                VStack(spacing: 9) {
                    ForEach(0..<4, id: \.self) { i in
                        cell(i).frame(width: box.size.width * 0.72)
                            .frame(maxWidth: .infinity, alignment: i.isMultiple(of: 2) ? .leading : .trailing)
                    }
                }
            }
        }
    }

    private func grid(columns: Int, rows: Int) -> some View {
        VStack(spacing: 7) {
            ForEach(0..<rows, id: \.self) { row in
                HStack(spacing: 7) {
                    ForEach(0..<columns, id: \.self) { column in cell(row * columns + column) }
                }
            }
        }
    }

    private func cell(_ index: Int) -> some View {
        let on = stop.hits.prefix(lit).contains(index)
        return RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(on ? Theme.honey : Theme.tint.opacity(0.6))
            .overlay(alignment: .leading) {
                GeometryReader { box in
                    Capsule().fill(on ? Theme.ink.opacity(0.6) : Theme.ink.opacity(0.16))
                        .frame(width: max(0, box.size.width * 0.62), height: 6)
                        .frame(maxHeight: .infinity)
                        .padding(.leading, 7)
                }
            }
    }
}

/// The walk itself. Calls `done` when the person goes on.
struct SetupWalkView: View {
    var tour: SetupTour
    var done: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var place = -1                 // which stop is in front of the dog
    @State private var lit = 0
    @State private var seen: Set<String> = []
    @State private var gait = WalkingDog.Gait.standing
    @State private var line = "Looking for the apps you work with"
    @State private var finished = false
    @State private var linksShown = 0

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 5) {
                Text(tour.isPreview ? "Getting to know your work" : "Looking around this Mac")
                    .font(Theme.title).tracking(-0.2)
                    .accessibilityAddTraits(.isHeader)
                Text(line).font(Theme.body()).foregroundStyle(Theme.quietInk)
                    .contentTransition(.opacity)
                    .accessibilityAddTraits(.updatesFrequently)
            }
            .padding(.bottom, 16)
            scene
            progress
            HStack(spacing: 10) {
                ForEach(tour.stops) { stop in
                    AppLogo(stop: stop, size: 34)
                        .opacity(seen.contains(stop.id) || current?.id == stop.id ? 1 : 0.3)
                        .offset(y: current?.id == stop.id && !finished ? -4 : 0)
                        .accessibilityLabel(stop.name)
                }
            }
            .frame(height: 72)
            HStack {
                Text(tour.isPreview ? "Preview with made-up data. Eti isn't connected to these apps yet."
                                    : "Eti only checks which apps are installed. It opens none of them.")
                    .font(Theme.small()).foregroundStyle(Theme.quietInk)
                Spacer(minLength: 12)
                Button(finished ? "Continue" : "Skip", action: done)
                    .buttonStyle(EtiButtonStyle(kind: finished ? .honey : .quiet))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 20)
        }
        .task { await walk() }
    }

    private var current: SetupTour.Stop? { tour.stops.indices.contains(place) ? tour.stops[place] : nil }

    private var progress: some View {
        GeometryReader { box in
            Rectangle().fill(Theme.line)
                .overlay(alignment: .leading) {
                    Rectangle().fill(Theme.ink)
                        .frame(width: box.size.width * CGFloat(seen.count) / CGFloat(max(1, tour.stops.count)))
                }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }

    private var scene: some View {
        GeometryReader { box in
            let width = box.size.width, stage = min(width, 760), left = (width - stage) / 2
            let dog = min(220, stage * 0.29), ground = box.size.height - 46
            ZStack(alignment: .topLeading) {
                Theme.tint
                Rectangle().fill(Theme.line).frame(height: 62).frame(maxHeight: .infinity, alignment: .bottom)
                ForEach(Array(tour.stops.enumerated()), id: \.element.id) { index, stop in
                    MiniWindow(stop: stop, lit: index < place ? stop.hits.count : (index == place ? lit : 0),
                               known: seen.contains(stop.id), preview: tour.isPreview)
                        .frame(width: 310, height: 224)
                        .offset(x: left + stage * 0.42 + CGFloat(index - place) * width, y: ground - 224)
                }
                links.frame(width: 310, height: 224)
                    .offset(x: left + stage * 0.45 + CGFloat(tour.stops.count - place) * width, y: ground - 224)
                WalkingDog(gait: gait, happy: finished, width: dog)
                    .offset(x: left + stage * 0.42 + 8 - dog, y: ground + 18 - dog * 112 / 132)
            }
        }
        .frame(minHeight: 250, maxHeight: 440)
        .clipped()
        .accessibilityHidden(true)
    }

    /// The end of the walk: what belongs together (preview), or where Eti can start.
    @ViewBuilder private var links: some View {
        VStack(spacing: 8) {
            if tour.isPreview {
                ForEach(Array(tour.links.enumerated()), id: \.element.id) { index, link in
                    HStack(spacing: 9) {
                        ForEach([link.from, link.to], id: \.self) { id in
                            if let stop = tour.stops.first(where: { $0.id == id }) { AppLogo(stop: stop, size: 30) }
                            if id == link.from { Capsule().fill(Theme.bronze).frame(width: 22, height: 2) }
                        }
                        Spacer(minLength: 0)
                        Text(link.gap).font(Theme.body(.semibold))
                    }
                    .modifier(EndCard(shown: index < linksShown))
                }
            } else {
                ForEach(Array(tour.working.enumerated()), id: \.element.id) { index, stop in
                    HStack(spacing: 10) {
                        AppLogo(stop: stop, size: 30)
                        Text(stop.name).font(Theme.body(.semibold))
                        Spacer(minLength: 0)
                        MarkView(mark: .verified)
                    }
                    .modifier(EndCard(shown: index < linksShown))
                }
            }
        }
    }

    private struct EndCard: ViewModifier {
        var shown: Bool
        func body(content: Content) -> some View {
            content.padding(.horizontal, 12).frame(height: 52)
                .background(.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line))
                .opacity(shown ? 1 : 0)
                .offset(y: shown ? 0 : 8)
        }
    }

    // MARK: The walk

    private func walk() async {
        do {
            try await pause(0.5)
            for (index, stop) in tour.stops.enumerated() {
                line = tour.line(at: stop)
                try await go(to: index)
                gait = .looking
                try await pause(tour.isPreview ? 0.5 : 0.8)
                for hit in stop.hits.indices {
                    withAnimation(Theme.fade) { lit = hit + 1 }
                    try await pause(0.34)
                }
                withAnimation(Theme.fade) { _ = seen.insert(stop.id) }
                try await pause(tour.isPreview ? 0.35 : 0.7)
            }
            line = tour.isPreview ? "Connecting what belongs together" : "Almost done"
            try await go(to: tour.stops.count)
            for index in 0..<max(tour.links.count, tour.working.count) {
                withAnimation(reduceMotion ? Theme.fade : Theme.peek) { linksShown = index + 1 }
                try await pause(0.35)
            }
            line = tour.summary
            finished = true
        } catch {}   // the person skipped, or closed the window
    }

    private func go(to index: Int) async throws {
        lit = 0
        guard !reduceMotion else {
            place = index
            return
        }
        gait = .walking
        withAnimation(.easeInOut(duration: 1.25)) { place = index }
        try await pause(1.25)
        gait = .standing
    }

    private func pause(_ seconds: Double) async throws { try await Task.sleep(for: .seconds(seconds)) }
}

/// Preview only: the made-up routines, each with its evidence. Nothing here is saved or switched on.
struct SetupReviewView: View {
    var tour: SetupTour
    var done: (Int) -> Void
    @State private var answers: [String: Bool] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Does this match your work?").font(Theme.title).tracking(-0.2).accessibilityAddTraits(.isHeader)
            Text("Nothing is active until you approve it.").font(Theme.body()).foregroundStyle(Theme.quietInk)
                .padding(.top, 4).padding(.bottom, 16)
            ForEach(tour.links) { link in
                Rectangle().fill(Theme.line).frame(height: 1)
                HStack(spacing: 16) {
                    HStack(spacing: 5) {
                        ForEach(tour.stops.filter { $0.id == link.from || $0.id == link.to }) { AppLogo(stop: $0, size: 28) }
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(link.title).font(Theme.body(.semibold))
                        Text(link.evidence).font(Theme.small()).foregroundStyle(Theme.quietInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    answer("Reject", link, false)
                    answer("Approve", link, true)
                }
                .padding(.vertical, 16)
            }
            Rectangle().fill(Theme.line).frame(height: 1)
            Button(answers.count < tour.links.count ? "\(tour.links.count - answers.count) left to review" : "Continue") {
                done(answers.values.filter { $0 }.count)
            }
            .buttonStyle(EtiButtonStyle(kind: .honey, wide: true))
            .keyboardShortcut(.defaultAction)
            .disabled(answers.count < tour.links.count)
            .padding(.top, 20)
            Text("Preview with made-up data.").font(Theme.small()).foregroundStyle(Theme.quietInk).padding(.top, 10)
        }
        .frame(maxWidth: 600)
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func answer(_ title: String, _ link: SetupTour.Link, _ yes: Bool) -> some View {
        let chosen = answers[link.id] == yes
        return Button(title) { answers[link.id] = yes }
            .buttonStyle(EtiButtonStyle(kind: chosen ? .honey : .quiet))
            .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// The last screen of the setup: where Eti can start on this Mac, with what macOS still needs.
struct SetupReadyView: View {
    @Bindable var model: AppModel
    var tour: SetupTour
    /// Preview: how many made-up routines were approved.
    var approved: Int

    var body: some View {
        VStack(spacing: 0) {
            WindowDog(state: .done, awake: true, size: 92)
            Text("Eti is ready").font(Theme.title).tracking(-0.2).padding(.top, 10).accessibilityAddTraits(.isHeader)
            Text(words).font(Theme.body()).foregroundStyle(Theme.quietInk)
                .multilineTextAlignment(.center)
                .padding(.top, 4).padding(.bottom, 18)
            if !tour.isPreview {
                ForEach(tour.working) { stop in
                    Rectangle().fill(Theme.line).frame(height: 1)
                    HStack(spacing: 12) {
                        AppLogo(stop: stop, size: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(stop.name).font(Theme.body(.semibold))
                            Text(kind(stop) == .numbers ? "Finishes a table after your first row" : "Suggests a follow-up for a promised payment")
                                .font(Theme.small()).foregroundStyle(Theme.quietInk)
                        }
                        Spacer(minLength: 8)
                        PermissionControl(model: model, kind: kind(stop))
                    }
                    .padding(.vertical, 11)
                }
                if !tour.later.isEmpty {
                    Rectangle().fill(Theme.line).frame(height: 1)
                    HStack(spacing: 8) {
                        Text("Also here, not connected yet").font(Theme.small()).foregroundStyle(Theme.quietInk)
                        Spacer(minLength: 8)
                        ForEach(tour.later) { AppLogo(stop: $0, size: 24).opacity(0.6).accessibilityLabel($0.name) }
                    }
                    .padding(.vertical, 12)
                }
            }
            Button(model.welcomed ? "Done" : "Start watching") { model.finishWelcome() }
                .buttonStyle(EtiButtonStyle(kind: .honey, wide: true))
                .keyboardShortcut(.defaultAction)
                .padding(.top, 16)
        }
        .frame(maxWidth: 440)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { model.refreshAccess() }
    }

    private var words: String {
        if tour.isPreview {
            return approved == 0 ? "No routines approved. This was a preview with made-up data."
                : "\(approved) routine\(approved == 1 ? "" : "s") approved. This was a preview with made-up data, so nothing was switched on."
        }
        return tour.working.isEmpty ? "Eti works in Numbers and Mail. Install one of them to start."
            : "Work as usual. Eti asks before every change."
    }

    private func kind(_ stop: SetupTour.Stop) -> PermissionKind { stop.name == "Numbers" ? .numbers : .accessibility }
}
