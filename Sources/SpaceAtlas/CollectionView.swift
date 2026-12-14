import AtlasCore
import SwiftUI

struct CollectionPresentation: View {
    let model: AtlasModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if model.showCollection || model.tour.reviewing {
                Color.black.opacity(0.56)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if model.tour.reviewing { model.tour.closeReview() }
                        else if !model.movingItems { model.showCollection = false }
                    }
                    .transition(.opacity)
                CollectionView(model: model, practice: model.tour.reviewing ? model.tour.practice : nil)
                    .shadow(color: .black.opacity(0.55), radius: 30, y: 12)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .scale(scale: 0.94, anchor: .bottomLeading).combined(with: .opacity),
                        removal: .scale(scale: 0.82, anchor: .bottomLeading)
                            .combined(with: .offset(x: -54, y: 44)).combined(with: .opacity)
                    ))
                    .zIndex(1)
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.13) : .spring(duration: 0.37, bounce: 0.14),
                   value: model.showCollection || model.tour.reviewing)
    }
}

struct CollectionView: View {
    let model: AtlasModel
    var practice: TourPractice?
    @State private var confirming = false
    @FocusState private var closeFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var items: [TrashItem] { (practice?.map ?? model).collection }
    private var count: Int { items.count }
    private var total: Int64 { (practice?.map ?? model).collectionSize }
    private var moving: Bool { practice == nil ? model.movingItems : model.tour.movingPractice }
    private var countLabel: String { count == 1 ? "1 item" : "\(count.formatted()) items" }

    var body: some View {
        VStack(spacing: 0) {
            if count == 0 {
                emptyState
            } else {
                summary
                list
                actions
            }
        }
        .frame(width: 560)
        .foregroundStyle(AtlasColor.ivory)
        .background {
            AtlasColor.canvas
            // Keep the brightest stars between the heading and total when the list is visible.
            AtlasBackdrop(scene: .collection, emphasis: 0.9)
                .frame(width: count == 0 ? 560 : 326, height: count == 0 ? 280 : 163)
                .mask {
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .white.opacity(0.3), location: 0.23),
                        .init(color: .white, location: 0.29),
                        .init(color: .white, location: 0.70),
                        .init(color: .clear, location: 1)
                    ], startPoint: .leading, endPoint: .trailing)
                }
                .mask(LinearGradient(colors: [.white, .white, .clear], startPoint: .top, endPoint: .bottom))
                .offset(x: count == 0 ? 0 : 46)
                .frame(maxHeight: .infinity, alignment: .top)
            AtlasGrain().opacity(0.34)
        }
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(.white.opacity(0.23)) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Collection")
        .accessibilityAddTraits(.isModal)
        .onAppear { closeFocused = true }
        .onChange(of: count) { _, _ in confirming = false }
        .animation(reduceMotion ? nil : .snappy(duration: 0.27), value: confirming)
        .animation(reduceMotion ? nil : .snappy(duration: 0.31), value: count)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 0)
            Text("Your collection is empty")
                .font(.system(size: 25, design: .serif))
            Text("Select an item on the map and choose Collect.")
                .font(.system(size: 13))
                .foregroundStyle(AtlasColor.secondary)
            closeButton.padding(.top, 10)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 30)
        .frame(height: 280)
        .shadow(color: .black.opacity(0.85), radius: 4)
    }

    private var summary: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: confirming ? "trash" : "tray.full")
                .font(.system(size: 24))
                .foregroundStyle(AtlasColor.gold)
                .frame(width: 48, height: 48)
                .background(AtlasColor.panel.opacity(0.8), in: Circle())
                .overlay(Circle().strokeBorder(AtlasColor.gold.opacity(0.4)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(confirming ? "Move to Trash?" : "Collection")
                    .font(.system(size: 28, design: .serif))
                    .accessibilityAddTraits(.isHeader)
                Text(practice == nil ? countLabel + " selected" : "Only the two practice files are included")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(AtlasColor.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text(formatBytes(total))
                    .font(.system(size: 23, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(AtlasColor.gold)
                Text("On disk").font(.system(size: 11, weight: .medium))
            }
        }
        .shadow(color: .black.opacity(0.75), radius: 4)
        .padding(22)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(items) { item in
                    CollectionRow(item: item, total: total, canRemove: !confirming && !moving, practice: practice != nil) {
                        if practice != nil { model.tour.restorePractice(item) }
                        else { model.collection.removeAll { $0.id == item.id } }
                        model.feedback(.restore)
                    }
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: 24)))
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: CGFloat(min(5, count)) * 68)
        .background(AtlasColor.canvas.opacity(0.88), in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(AtlasColor.stroke) }
        .padding(.horizontal, 18)
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 16) {
            if confirming {
                Text("You can restore these items from Trash. Disk space becomes available when you empty Trash.")
                    .font(.system(size: 13))
                    .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
            HStack(spacing: 10) {
                if moving {
                    ProgressView().controlSize(.small)
                    Text("Moving to Trash…")
                    Spacer()
                } else if confirming {
                    // Keep the destructive action away from the initial review click.
                    trashButton(final: true)
                    Spacer()
                    closeButton
                } else {
                    closeButton
                    Spacer()
                    trashButton(final: false)
                }
            }
        }
        .padding(20)
    }

    private var closeButton: some View {
        Button(confirming ? "Cancel" : "Close") {
            if confirming { confirming = false }
            else if practice != nil { model.tour.closeReview() }
            else { model.showCollection = false }
        }
        .buttonStyle(AtlasButtonStyle())
        .keyboardShortcut(.cancelAction)
        .focused($closeFocused)
    }

    private func trashButton(final: Bool) -> some View {
        // The guided button acts only on the disposable samples. Reserve the
        // system destructive role for the user's actual Collection.
        Button(role: final && practice == nil ? .destructive : nil) {
            guard final else { confirming = true; return }
            if let practice {
                guard model.tour.practice === practice else { return }
                Task {
                    await model.tour.trashPractice()
                    switch model.tour.step {
                    case .trashed: model.feedback(.tourComplete)
                    case .practiceFailed: model.feedback(.caution)
                    default: break
                    }
                }
            } else {
                model.trashCollection()
            }
        } label: {
            Label(final ? "Move \(countLabel) to Trash" : "Move to Trash…",
                  systemImage: final ? "trash.fill" : "trash")
        }
        .buttonStyle(TrashButtonStyle(confirming: final))
        .accessibilityIdentifier(final ? "confirmTrash" : "reviewTrash")
    }
}

private struct CollectionRow: View {
    let item: TrashItem
    let total: Int64
    let canRemove: Bool
    let practice: Bool
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            FileGlyph(source: FileAppearance(name: item.name, kind: item.kind, url: item.id).icon, size: 36)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: item.name).font(.system(size: 14, weight: .semibold))
                Text(verbatim: practice ? "Space Atlas  ·  Temporary practice file" : item.id.deletingLastPathComponent().path)
                    .font(.system(size: 11))
                    .foregroundStyle(AtlasColor.secondary)
            }
            .lineLimit(1).truncationMode(.middle)
            .help(item.id.path)
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 6) {
                Text(formatBytes(item.allocated))
                    .font(.system(size: 13, weight: .medium)).monospacedDigit()
                if total > 0 {
                    Capsule().fill(.white.opacity(0.14))
                        .overlay(alignment: .leading) {
                            Capsule().fill(AtlasColor.sunlight)
                                .frame(width: 88 * Double(item.allocated) / Double(total))
                        }
                        .frame(width: 88, height: 4)
                        .accessibilityHidden(true)
                }
            }
            if canRemove {
                Button(action: remove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 26, height: 26)
                        .foregroundStyle(AtlasColor.secondary)
                        .background(.white.opacity(0.07), in: Circle())
                }
                .buttonStyle(AtlasRowStyle())
                .accessibilityLabel("Remove \(item.name) from Collection")
                .help("Remove from Collection and restore to the map")
            }
        }
        .padding(.horizontal, 15)
        .frame(height: 68)
        .overlay(alignment: .bottom) { Divider().padding(.leading, 62) }
    }
}

private struct TrashButtonStyle: ButtonStyle {
    let confirming: Bool
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 16).frame(height: 36)
            .foregroundStyle(AtlasColor.canvas)
            .background {
                let colors = confirming ? [Color(rgb: 0xFFAB91), Color(rgb: 0xFF776B)]
                                        : [Color(rgb: 0xFFD0A4), Color(rgb: 0xFF9780)]
                LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
                AtlasGrain().opacity(0.64)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(focused ? 1 : 0.36), lineWidth: focused ? 2 : 1) }
            .brightness(configuration.isPressed ? -0.12 : 0)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
