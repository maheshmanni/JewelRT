import SwiftUI

struct ControlPanel: View {
    let selectedMaterial: MaterialType
    let hasModel: Bool
    let modelCount: Int
    let selectedModelIndex: Int
    let floorReflection: Bool
    let floorEnabled: Bool
    let glitterStrength: Float
    let onLoad: () -> Void
    let onAppend: () -> Void
    let onSetMaterial: (MaterialType) -> Void
    let onSelectModel: (Int) -> Void
    let onToggleFloorReflection: () -> Void
    let onToggleFloor: () -> Void
    let onGlitterChange: (Float) -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 10) {

            if hasModel {
                // ── Metal swatches ────────────────────────────────────────────
                pillContainer {
                    VStack(spacing: 6) {
                        ForEach(MaterialType.metalCases, id: \.id) { mat in
                            Button { onSetMaterial(mat) } label: {
                                HStack(spacing: 7) {
                                    Circle()
                                        .fill(metalGradient(mat))
                                        .frame(width: 22, height: 22)
                                        .overlay(
                                            Circle().stroke(
                                                selectedMaterial == mat
                                                    ? Color.white : Color.clear,
                                                lineWidth: 2)
                                        )
                                        .shadow(color: .black.opacity(0.4), radius: 3)
                                    Text(mat.displayName)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(
                                            selectedMaterial == mat
                                                ? .white : .white.opacity(0.55))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 4)
                }

                // ── Stone buttons ─────────────────────────────────────────────
                pillContainer {
                    VStack(spacing: 6) {
                        ForEach(MaterialType.stoneCases, id: \.id) { stone in
                            Button { onSetMaterial(stone) } label: {
                                HStack(spacing: 7) {
                                    Circle()
                                        .fill(stoneGradient(stone))
                                        .frame(width: 18, height: 18)
                                        .overlay(
                                            Circle().stroke(
                                                selectedMaterial == stone
                                                    ? Color.white : Color.clear,
                                                lineWidth: 2)
                                        )
                                    Text(stone.displayName)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(
                                            selectedMaterial == stone
                                                ? .white : .white.opacity(0.55))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 4)
                }

                // ── Model selector ────────────────────────────────────────────
                if modelCount > 1 {
                    pillContainer {
                        VStack(spacing: 4) {
                            Text("Model")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.5))
                            ForEach(0..<modelCount, id: \.self) { i in
                                Button { onSelectModel(i) } label: {
                                    Text("\(i + 1)")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(
                                            selectedModelIndex == i ? .black : .white)
                                        .frame(width: 28, height: 28)
                                        .background(
                                            Circle().fill(
                                                selectedModelIndex == i
                                                    ? Color.white
                                                    : Color.white.opacity(0.18))
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 8)
                        .padding(.horizontal, 8)
                    }
                }

                // ── Floor visibility toggle ───────────────────────────────────
                iconButton(
                    icon: floorEnabled ? "square.fill" : "square",
                    label: "Floor",
                    action: onToggleFloor,
                    active: floorEnabled
                )

                // ── Floor reflection toggle ───────────────────────────────────
                iconButton(
                    icon: floorReflection ? "circle.lefthalf.filled" : "circle",
                    label: "Reflect",
                    action: onToggleFloorReflection,
                    active: floorReflection
                )

                // ── Glitter strength slider ───────────────────────────────────
                pillContainer {
                    VStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(glitterStrength > 0 ? Color.white : Color.white.opacity(0.35))
                        Slider(
                            value: Binding(
                                get: { glitterStrength },
                                set: { onGlitterChange($0) }
                            ),
                            in: 0...0.01
                        )
                        .tint(.white.opacity(0.85))
                        .frame(width: 130)
                        .rotationEffect(.degrees(-90))
                        .frame(width: 36, height: 130)
                        Text("Glitter")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.white.opacity(0.5))
                    }
                    .padding(.vertical, 10)
                    .padding(.horizontal, 10)
                }

                // ── Add model button ──────────────────────────────────────────
                iconButton(
                    icon: "plus.square.on.square",
                    label: "Add",
                    action: onAppend
                )
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.4)
                        .onEnded { _ in onAppend() }
                )
            }

            // ── Load / replace ────────────────────────────────────────────────
            iconButton(
                icon: hasModel ? "arrow.triangle.2.circlepath" : "folder.badge.plus",
                label: hasModel ? "Replace" : "Open",
                action: onLoad
            )
        }
        .padding(.top, 8)
        .padding(.bottom, 16)
    }

    // MARK: - Sub-views

    @ViewBuilder
    private func pillContainer<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(Color.white.opacity(0.10), lineWidth: 1)
            )
    }

    private func iconButton(icon: String, label: String, action: @escaping () -> Void, active: Bool = false) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .medium))
                Text(label)
                    .font(.system(size: 9, weight: .medium))
            }
            .foregroundStyle(active ? Color.black : Color.white.opacity(0.85))
            .frame(width: 52, height: 52)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(active ? Color.white : Color.white.opacity(0.12))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(Color.white.opacity(active ? 0 : 0.10), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Gradients

    private func metalGradient(_ mat: MaterialType) -> LinearGradient {
        switch mat {
        case .gold:
            return LinearGradient(
                colors: [Color(red:1.0,green:0.87,blue:0.45),
                         Color(red:0.85,green:0.65,blue:0.15)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
        case .silver:
            return LinearGradient(
                colors: [Color(red:0.95,green:0.95,blue:0.98),
                         Color(red:0.70,green:0.70,blue:0.75)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
        case .roseGold:
            return LinearGradient(
                colors: [Color(red:1.0,green:0.82,blue:0.75),
                         Color(red:0.85,green:0.60,blue:0.52)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
        default:
            return LinearGradient(colors: [.gray], startPoint: .top, endPoint: .bottom)
        }
    }

    private func stoneGradient(_ mat: MaterialType) -> LinearGradient {
        switch mat {
        case .whiteStone:
            return LinearGradient(
                colors: [Color(red:0.97,green:0.97,blue:1.00),
                         Color(red:0.80,green:0.83,blue:0.95)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
        case .greenStone:
            return LinearGradient(
                colors: [Color(red:0.20,green:0.78,blue:0.40),
                         Color(red:0.05,green:0.42,blue:0.18)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
        default:
            return LinearGradient(colors: [.gray], startPoint: .top, endPoint: .bottom)
        }
    }
}
