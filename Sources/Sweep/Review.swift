import SwiftUI
import SweepCore

/// Everything in the bin, as whole pictures again.
struct ReviewView: View {
    let model: AppModel
    let plan: Plan

    var body: some View {
        let shelf = plan.shelf
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(Format.bytes(model.sweptBytes)).number(42).contentTransition(.numericText(value: Double(model.sweptBytes)))
                    .frame(height: 48)
                Text(model.notice ?? itemsText(model.sweptCount))
                    .font(.system(size: 15))
                    .foregroundStyle(model.notice == nil ? Theme.quiet : Theme.warning)
                    .contentTransition(.numericText())
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .frame(height: 22)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(shelf.width), spacing: Plan.Shelf.gap), count: shelf.columns), alignment: .leading, spacing: Plan.Shelf.gap) {
                    ForEach(model.swept) { Swept(model: model, item: $0, shelf: shelf, corner: 20 * shelf.width / plan.card.width) }
                }
                .padding(.top, Plan.Shelf.top - Plan.header - 8 - 48 - 22)
            }
            .animation(Motion.glide(0.4), value: model.sweptCount)
            .padding(.top, Plan.header + 8)
            .padding(.horizontal, Plan.Shelf.side)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: Double.self) { -$0.frame(in: .named("review")).minY } action: { model.scrolled(to: $0) }
        }
        .coordinateSpace(name: "review")
        .background(Theme.bg)
        .disabled(model.phase == .deleting)
    }
}

/// Back, and the one thing to do here.
struct ReviewBar: View {
    let model: AppModel
    let plan: Plan

    var body: some View {
        let busy = model.phase == .deleting
        HStack(spacing: 0) {
            Button { model.leaveReview() } label: { Icon.back.view(20, pen: 1.9) }
                .buttonStyle(IconStyle())
                .help("Back (esc)").accessibilityLabel("Back")
            Spacer(minLength: 0)
            Button { Task { await model.moveToRecentlyDeleted() } } label: {
                Text("Move to Recently Deleted").opacity(busy ? 0 : 1)
                    .overlay { if busy { ProgressView().controlSize(.small).colorScheme(.light) } }
            }
            .buttonStyle(PillStyle(Theme.away, height: 36, side: 17))
            .keyboardShortcut(.defaultAction)
        }
        .disabled(busy)
        // Room for the three buttons of the window.
        .padding(.leading, 86)
        .padding(.trailing, 14)
        .frame(width: plan.size.width, height: Plan.header)
        .background(alignment: .top) {
            // The pictures fade away under it.
            VStack(spacing: 0) { Theme.bg; LinearGradient(colors: [Theme.bg, Theme.bg.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: 14) }
                .padding(.bottom, -14)
                .allowsHitTesting(false)
        }
    }
}

/// One item in the bin. Its picture shows once its flakes have put it together.
private struct Swept: View {
    let model: AppModel
    let item: Item
    let shelf: Plan.Shelf
    /// The same corner as the print had, so the change from flakes to picture cannot be seen.
    let corner: CGFloat
    @State private var picture: CGImage?

    var body: some View {
        let waits = model.stage.isWaiting(for: item.id)
        VStack(spacing: 8) {
            Color.clear
                .overlay {
                    if let picture {
                        Image(decorative: picture, scale: 1).resizable().interpolation(.high).scaledToFill()
                    } else {
                        Theme.line
                    }
                }
                .frame(width: shelf.width, height: shelf.height)
                .clipShape(RoundedRectangle(cornerRadius: corner))
                .opacity(waits ? 0 : 1)
                .accessibilityElement()
                .accessibilityLabel("\(model.name(item)), \(kindText(item))")
                .accessibilityAddTraits(.isImage)
            HStack(spacing: 8) {
                Text(sizeText(item)).font(.system(size: 14, weight: .semibold)).monospacedDigit()
                Spacer(minLength: 0)
                Button { withAnimation(Motion.glide(0.35)) { model.keepAfterAll(item) } } label: { Icon.check.view(15, pen: 1.8).padding(.horizontal, -1) }
                    .buttonStyle(PillStyle(Theme.keep, height: 30, side: 8.5))
                    .help("Keep").accessibilityLabel("Keep \(model.name(item))")
            }
            .frame(width: shelf.width, height: 32)
            .opacity(waits ? 0 : 1)
            .animation(Motion.fade(0.2), value: waits)
        }
        .task(id: item.id) { picture = await model.loader.thumb(item.id) }
    }
}

/// The bin empties itself over the whole window, from the button you pressed. Afterwards the colour goes back into the bin.
struct Spill: View {
    let isDone: Bool
    /// How big the bin is, if it is there.
    let rest: CGFloat
    let plan: Plan
    @State private var fromTop = false
    @State private var radius: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let all = hypot(plan.size.width, plan.size.height), full = isDone && radius > 0
        ZStack(alignment: .topLeading) {
            // The pictures are gone at once: their flakes are already in the air.
            if isDone { Theme.bg.transition(.identity) }
            Circle().fill(Theme.awayField)
                .frame(width: 2 * (full ? all : radius), height: 2 * (full ? all : radius))
                .position(fromTop ? CGPoint(x: plan.size.width - 100, y: Plan.header / 2) : plan.disc(.away))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: isDone) {
            if isDone {
                fromTop = true
                withAnimation(calm ? nil : Motion.glide(0.7)) { radius = all }
            } else {
                withAnimation(calm ? nil : Motion.glide(0.6)) { fromTop = false; radius = rest } completion: { radius = 0 }
            }
        }
    }
}

struct DoneView: View {
    let model: AppModel
    let plan: Plan
    let bytes: Int64
    @State private var here = false
    @State private var grown = 0.0
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        VStack(spacing: 6) {
            Total(bytes: bytes, size: min(128, plan.size.width * 0.15), grown: grown)
            Text("Moved to Recently Deleted").font(.system(size: 17, weight: .medium))
            Button("Done") { model.keepSweeping() }
                .buttonStyle(PillStyle(Theme.ink, ink: Theme.bg, side: 32))
                .keyboardShortcut(.defaultAction)
                .padding(.top, 26)
        }
        .scaleEffect(here || calm ? 1 : 0.9)
        .opacity(here ? 1 : 0)
        .frame(width: plan.size.width, height: plan.size.height)
        .onAppear {
            // Once the colour is there. Fast at first, then slower and slower: the last megabytes roll in.
            let wait = 0.2 * Motion.slow
            withAnimation(calm ? nil : Motion.glide(0.5).delay(wait)) { here = true }
            withAnimation(calm ? nil : .timingCurve(0.165, 0.84, 0.44, 1, duration: 1.3 * Motion.slow).delay(wait)) { grown = 1 }
        }
    }

    private struct Total: View, Animatable {
        let bytes: Int64, size: CGFloat
        var grown: Double
        var animatableData: Double {
            get { grown }
            set { grown = newValue }
        }

        var body: some View {
            Text(Format.bytes(Int64(Double(bytes) * grown), like: bytes)).number(size).lineLimit(1).fixedSize()
                .accessibilityLabel(Format.bytes(bytes))
                .accessibilityAddTraits(.isHeader)
        }
    }
}
