import SwiftUI
import SweepCore

/// The window has three layers: what lies on the table, the stage with the prints, and the controls on top.
struct RootView: View {
    let model: AppModel
    @Environment(\.accessibilityReduceMotion) private var calm
    @FocusState private var focused: Bool

    var body: some View {
        GeometryReader { geo in
            let plan = Plan(geo.size)
            ZStack(alignment: .topLeading) {
                Theme.bg
                under(plan)
                StageLayer(stage: model.stage)
                over(plan)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .clipped()
        }
        .ignoresSafeArea()
        .font(.system(size: 13))
        .fontDesign(.rounded)
        .foregroundStyle(Theme.ink)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(phases: .down) { model.key($0) ? .handled : .ignored }
        .onAppear { focused = true; model.stage.world.calm = calm }
        .onChange(of: calm) { model.stage.world.calm = calm }
        .onChange(of: screen) { focused = true }
        .task { await model.start() }
    }

    @ViewBuilder private func under(_ plan: Plan) -> some View {
        ZStack(alignment: .topLeading) {
            switch model.phase {
            case .start, .needsAccess, .loading: Color.clear
            case .swiping: Table(model: model, plan: plan)
            case .review, .deleting: ReviewView(model: model, plan: plan).transition(.opacity.animation(Motion.fade(0.26))).zIndex(1)
            case .done: Color.clear
            }
            Spill(isDone: isDone, rest: model.isEmpty ? 0 : Plan.disc / 2, plan: plan).zIndex(2)
        }
        .frame(width: plan.size.width, height: plan.size.height, alignment: .topLeading)
    }

    @ViewBuilder private func over(_ plan: Plan) -> some View {
        switch model.phase {
        case .start: EmptyView()
        case .needsAccess(let denied): AccessView(model: model, denied: denied, plan: plan)
        case .loading(let done, let total): LoadingView(share: total > 0 ? Double(done) / Double(total) : 0, plan: plan)
        case .swiping: Cockpit(model: model, plan: plan).transition(.opacity.animation(Motion.fade(0.26)))
        case .review, .deleting: ReviewBar(model: model, plan: plan)
        case .done(_, let bytes): DoneView(model: model, plan: plan, bytes: bytes).transition(.opacity.animation(Motion.fade(0.14)))
        }
    }

    private var isDone: Bool { if case .done = model.phase { true } else { false } }
    /// The phase without the progress of loading, which can change several times within one frame.
    private var screen: AppModel.Phase { if case .loading = model.phase { .start } else { model.phase } }
}

// MARK: Under the prints

/// The colour of your choice, and how big the thing on top is.
struct Table: View {
    let model: AppModel
    let plan: Plan

    var body: some View {
        ZStack(alignment: .topLeading) {
            Flood(stage: model.stage, plan: plan)
            Caption(model: model, plan: plan).modifier(Shaken(stage: model.stage))
        }
    }
}

/// The crash runs through everything on the table.
struct Shaken: ViewModifier {
    let stage: Stage
    func body(content: Content) -> some View { content.offset(stage.shake) }
}

/// Pull a card and the button on that side grows until it fills the window. You feel the choice before you let go.
struct Flood: View {
    let stage: Stage
    let plan: Plan
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let pull = stage.pull, at = plan.disc(pull < 0 ? .away : .keep)
        // As far as the farthest corner.
        let all = hypot(max(at.x, plan.size.width - at.x), at.y), grown = 1 - pow(1 - min(1, abs(pull)), 1.7)
        let size = 2 * all * (calm ? 1 : grown)
        Circle()
            .fill(pull < 0 ? Theme.awayField : Theme.keepField)
            .frame(width: size, height: size)
            .position(at)
            .opacity(calm ? grown : abs(pull) > 0.004 ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct Caption: View {
    let model: AppModel
    let plan: Plan
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        if let item = model.current {
            // It makes room while you drag the card over it.
            let covered = model.stage.isHeld && abs(model.stage.pull) > 0.1
            VStack(spacing: 0) {
                Text(sizeText(item)).number(38).contentTransition(.numericText(value: Double(item.bytes)))
                Text(item.date.map(dateText) ?? " ").font(.system(size: 14)).foregroundStyle(Theme.quiet).monospacedDigit().contentTransition(.numericText())
            }
            .lineLimit(1).fixedSize()
            .animation(calm ? nil : Motion.glide(0.45), value: item.id)
            .opacity(covered ? 0 : 1)
            .animation(Motion.fade(covered ? 0.12 : 0.24), value: covered)
            .position(x: plan.row.midX, y: plan.row.midY)
            .accessibilityHidden(true)
        }
    }
}

// MARK: Over the prints

struct Cockpit: View {
    let model: AppModel
    let plan: Plan

    var body: some View {
        ZStack(alignment: .topLeading) {
            card
            if let item = model.current {
                if item.kind == .video { VideoControls(model: model, item: item, plan: plan) }
                Discs(model: model, plan: plan).modifier(Shaken(stage: model.stage))
            } else {
                LastOne(model: model, plan: plan)
            }
            TopBar(model: model, plan: plan)
            if model.showsInfo, let item = model.current {
                InfoPanel(model: model, item: item)
                    .frame(width: plan.size.width - 16, alignment: .trailing)
                    .offset(y: 58)
                    .transition(.pop)
            }
        }
        .animation(Motion.glide(0.42), value: model.showsInfo)
        .frame(width: plan.size.width, height: plan.size.height, alignment: .topLeading)
    }

    /// The stage is a picture. This is what VoiceOver sees of the top card.
    private var card: some View {
        let item = model.current
        let label = item.map { [model.name($0), kindText($0), Format.bytes($0.bytes), $0.date.map(dateText)].compactMap { $0 }.joined(separator: ", ") }
        return Color.clear
            .frame(width: plan.card.width, height: plan.card.height)
            .offset(x: plan.card.minX, y: plan.card.minY)
            .accessibilityElement()
            .accessibilityLabel(label ?? "")
            .accessibilityHidden(label == nil)
            .accessibilityAddTraits(.isImage)
            .accessibilityAction(named: "Delete") { model.press(.sweep) }
            .accessibilityAction(named: "Keep") { model.press(.keep) }
            .accessibilityAction(named: "Undo") { model.press(.takeBack) }
            .accessibilityAction(named: item?.kind == .video ? "Play or Pause" : "Show Whole Photo") { model.togglePlay() }
            .allowsHitTesting(false)
    }
}

/// The bin and the check. The bin opens as you pull; when it is wide open, letting go is enough.
struct Discs: View {
    let model: AppModel
    let plan: Plan

    var body: some View {
        let pull = model.stage.pull, far = min(1, abs(pull) * plan.size.width * World.span / World.reach)
        ZStack {
            disc(.away, mine: pull < 0 ? far : 0, other: pull > 0 ? far : 0)
            disc(.keep, mine: pull > 0 ? far : 0, other: pull < 0 ? far : 0)
        }
    }

    private func disc(_ side: Side, mine: Double, other: Double) -> some View {
        let away = side == .away, sure = mine >= 1
        return Button { model.press(away ? .sweep : .keep) } label: { (away ? Icon.trash(lid: mine) : .check).view(26, pen: 2.2) }
            .buttonStyle(DiscStyle(fill: away ? Theme.away : Theme.keep, lit: model.pressed == side))
            .scaleEffect(1 + 0.12 * mine)
            .scaleEffect(sure ? 1.14 : 1)
            .animation(.spring(response: 0.26 * Motion.slow, dampingFraction: 0.5), value: sure)
            .opacity(1 - 0.8 * other)
            .help(away ? "Delete (\u{2190})" : "Keep (\u{2192})")
            .accessibilityLabel(away ? "Delete" : "Keep")
            .position(plan.disc(side))
    }
}

struct TopBar: View {
    let model: AppModel
    let plan: Plan

    var body: some View {
        HStack(spacing: 2) {
            if model.canTakeBack {
                Button { model.press(.takeBack) } label: { Icon.undo.view() }
                    .buttonStyle(IconStyle())
                    .help("Undo (U)").accessibilityLabel("Undo")
                    .transition(.opacity)
            }
            stackMenu
            // The other icons step aside first.
            if model.sweptCount > 0 { Bin(model: model).padding(.leading, 8).transition(.pop.animation(Motion.glide(0.3).delay(0.14 * Motion.slow))) }
        }
        .padding(.trailing, 14)
        .frame(width: plan.size.width, height: Plan.header, alignment: .trailing)
        .animation(Motion.glide(0.35), value: model.sweptCount > 0)
        .animation(Motion.fade(0.2), value: model.canTakeBack)
    }

    private var stackMenu: some View {
        Menu {
            Section("\(countText(model.deck.total - model.deck.decidedCount)) left") {
                Picker("Order", selection: Binding(get: { model.order }, set: { model.setOrder($0) })) {
                    ForEach(Order.allCases, id: \.self) { Text(label($0)).tag($0) }
                }
                .pickerStyle(.inline).labelsHidden()
            }
            Picker("Show", selection: Binding(get: { model.filter }, set: { model.setFilter($0) })) {
                ForEach(Filter.allCases, id: \.self) { Text(label($0)).tag($0) }
            }
            .pickerStyle(.inline).labelsHidden()
            if model.limited {
                Divider()
                Button("Allow All Photos\u{2026}") { model.openPrivacySettings() }
            }
        } label: {
            // A menu with a hidden label is hidden from VoiceOver as a whole.
            Icon.sort.view(20).modifier(IconFace()).accessibilityElement(children: .ignore).accessibilityLabel("Sort and filter")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Sort and filter")
        .accessibilityLabel("Sort and filter")
        .accessibilityValue("\(label(model.order)), \(label(model.filter))")
    }
}

/// What is in the bin. It is open and counts while pieces fall, and snaps shut when the last one has landed.
struct Bin: View {
    let model: AppModel
    @State private var shut = 0
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let here = max(0, model.sweptBytes - model.stage.afloat), falling = model.stage.afloat > 0
        Button { model.openReview() } label: {
            HStack(spacing: 7) {
                Lid(open: falling && !calm ? 1 : 0)
                    .animation(falling ? Motion.glide(0.25) : .spring(response: 0.24 * Motion.slow, dampingFraction: 0.45), value: falling)
                Text(Format.bytes(here, like: here > 0 ? model.sweptBytes : 0)).monospacedDigit()
            }
        }
        .buttonStyle(PillStyle(Theme.ink, ink: Theme.bg, height: 36, side: 15))
        .onChange(of: falling) { if !falling, !calm { shut += 1 } }
        .phaseAnimator([1, 1.09, 1], trigger: shut) { $0.scaleEffect($1) } animation: {
            $0 > 1 ? Motion.fade(0.08) : .spring(response: 0.32 * Motion.slow, dampingFraction: 0.45)
        }
        .help("Review \(itemsText(model.sweptCount))")
        .accessibilityLabel("Review \(itemsText(model.sweptCount)), \(Format.bytes(model.sweptBytes))")
    }
}

private struct Lid: View, Animatable {
    var open: Double
    var animatableData: Double {
        get { open }
        set { open = newValue }
    }
    var body: some View { Icon.trash(lid: open).view(17, pen: 1.7) }
}

/// The table is empty.
struct LastOne: View {
    let model: AppModel
    let plan: Plan

    var body: some View {
        let nothing = model.deck.total == 0 && model.sweptCount + model.keptCount == 0
        VStack(spacing: 20) {
            Icon.check.view(38, pen: 3.4).foregroundStyle(Theme.onColour).frame(width: 88, height: 88).background(Theme.keep, in: Circle())
            Text(nothing ? "Nothing here" : "All done").font(.system(size: 22, weight: .semibold))
            if model.sweptCount > 0 {
                Button("Review") { model.openReview() }.buttonStyle(PillStyle(Theme.ink, ink: Theme.bg)).keyboardShortcut(.defaultAction)
            }
        }
        .position(x: plan.size.width / 2, y: plan.size.height / 2)
        .transition(.pop)
    }
}

/// At rest only a play button and the length. Under the pointer it opens into the whole bar.
struct VideoControls: View {
    let model: AppModel
    let item: Item
    let plan: Plan
    @State private var skims = false

    var body: some View {
        let reel = model.reel, shown = model.stage.isStill, open = model.stage.isHovered || reel.isPlaying || reel.place != nil
        HStack(spacing: 0) {
            Button { model.togglePlay() } label: {
                Group {
                    if reel.isWaiting { ProgressView().controlSize(.small).colorScheme(.dark) } else { (reel.isPlaying ? Icon.pause : .play).view(13) }
                }
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
            }
            .help(reel.isPlaying ? "Pause (space)" : "Play (space)")
            .accessibilityLabel(reel.isPlaying ? "Pause" : "Play")
            if open, !reel.failed { track.padding(.trailing, 12).transition(.opacity) }
            Text(reel.failed ? "This video won\u{2019}t play" : clock).font(.system(size: 12, weight: .semibold)).monospacedDigit().fixedSize()
                .padding(.trailing, open && !reel.failed ? 4 : 15)
            if open, !reel.failed {
                Button { model.toggleSound() } label: { (model.sound ? Icon.soundOn : .soundOff).view(17, pen: 1.6).frame(width: 38, height: 40).contentShape(Rectangle()) }
                    .help(model.sound ? "Mute (M)" : "Sound on (M)")
                    .accessibilityLabel(model.sound ? "Mute" : "Sound on")
                    .transition(.opacity)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .background(Theme.onPhoto, in: Capsule(style: .circular))
        .animation(Motion.glide(0.34), value: open)
        .padding(14)
        .frame(width: plan.card.width, height: plan.card.height, alignment: .bottomLeading)
        .offset(x: plan.card.minX, y: plan.card.minY)
        .opacity(shown ? 1 : 0)
        // Gone the moment you pick the card up, back when it lies still.
        .animation(shown ? Motion.fade(0.16) : nil, value: shown)
        .allowsHitTesting(shown)
    }

    /// What is left of it.
    private var clock: String { Format.duration((item.duration * (1 - (model.reel.place ?? 0))).rounded(.down)) }

    private var track: some View {
        GeometryReader { geo in
            let place = model.reel.place ?? 0, room = max(1, geo.size.width)
            ZStack(alignment: .leading) {
                Capsule(style: .circular).fill(.white.opacity(0.3))
                Capsule(style: .circular).fill(.white).frame(width: max(4, room * place))
            }
            .frame(height: skims ? 8 : 4)
            .animation(Motion.glide(0.2), value: skims)
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .onContinuousHover { hover in
                if case .active(let at) = hover {
                    skims = true
                    if !model.reel.isPlaying { model.seek(to: at.x / room) }
                } else {
                    skims = false
                }
            }
            .gesture(DragGesture(minimumDistance: 0).onChanged { model.seek(to: $0.location.x / room) })
        }
        .frame(height: 40)
        .accessibilityRepresentation {
            Slider(value: Binding(get: { model.reel.place ?? 0 }, set: { model.seek(to: $0) })) { Text("Position in video") }
        }
    }
}

struct InfoPanel: View {
    let model: AppModel
    let item: Item

    var body: some View {
        let details = model.details[item.id]
        VStack(alignment: .leading, spacing: 14) {
            Text(details?.name ?? kindText(item)).font(.system(size: 15, weight: .semibold)).lineLimit(3)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 0, verticalSpacing: 9) {
                row("Size", item.bytes > 0 ? Format.bytes(item.bytes) : "Unknown")
                row("Kind", kindText(item))
                if let date = item.date { row("Taken", momentText(date)) }
                row("Dimensions", "\(item.pixelWidth) \u{00D7} \(item.pixelHeight)")
                if item.kind == .video { row("Length", Format.duration(item.duration)) }
                if let details { row("Original", details.inCloud ? "In iCloud" : "On this Mac") }
            }
        }
        .padding(EdgeInsets(top: 16, leading: 18, bottom: 18, trailing: 18))
        .frame(width: 268, alignment: .leading)
        .background { RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.panel).shadow(color: Theme.shadow.opacity(0.24), radius: 25, y: 18) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Info")
    }

    private func row(_ name: String, _ value: String) -> some View {
        GridRow {
            Text(name).foregroundStyle(Theme.quiet).frame(width: 84, alignment: .leading)
            Text(value).monospacedDigit().frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension AnyTransition {
    /// Comes up from a little below, like something that is laid on the table.
    static var pop: AnyTransition {
        .modifier(active: Pop(on: 0), identity: Pop(on: 1))
    }

    private struct Pop: ViewModifier {
        let on: Double
        @Environment(\.accessibilityReduceMotion) private var calm
        func body(content: Content) -> some View {
            content.scaleEffect(calm ? 1 : 0.9 + 0.1 * on, anchor: .center).opacity(on)
        }
    }
}

// MARK: Before the first card

/// The sign for a photo, on the blank print that lies on top.
private struct Blank: View {
    let plan: Plan
    @State private var here = false

    var body: some View {
        Icon.picture.view(92, pen: 4)
            .foregroundStyle(Theme.ink.opacity(0.16))
            .opacity(here ? 1 : 0)
            .position(x: plan.card.midX, y: plan.card.midY)
            // Once the prints have landed.
            .onAppear { withAnimation(Motion.fade(0.4).delay(0.7)) { here = true } }
            .allowsHitTesting(false)
    }
}

struct AccessView: View {
    let model: AppModel
    let denied: Bool
    let plan: Plan

    var body: some View {
        ZStack {
            Blank(plan: plan)
            VStack(spacing: 14) {
                Text(denied ? "Photos access is off" : "Allow access to your photos").font(.system(size: 18, weight: .semibold))
                Button(denied ? "Open Settings" : "Continue") {
                    if denied { model.openPrivacySettings() } else { Task { await model.requestAccess() } }
                }
                .buttonStyle(PillStyle(Theme.keep, height: 40, side: 26))
                .keyboardShortcut(.defaultAction)
            }
            .position(x: plan.row.midX, y: plan.row.midY + 6)
        }
    }
}

struct LoadingView: View {
    let share: Double
    let plan: Plan

    var body: some View {
        ZStack {
            Blank(plan: plan)
            Capsule(style: .circular).fill(Theme.line)
                .overlay(alignment: .leading) { Capsule(style: .circular).fill(Theme.ink).frame(width: max(5, 180 * share)) }
                .frame(width: 180, height: 5)
                .opacity(share > 0 ? 1 : 0)
                .animation(Motion.fade(0.2), value: share)
                .position(x: plan.row.midX, y: plan.row.midY)
                .accessibilityElement()
                .accessibilityLabel("Loading photos")
                .accessibilityValue("\(Int(share * 100)) percent")
        }
    }
}
