import SwiftUI
import UniformTypeIdentifiers

final class RendererState: ObservableObject, @unchecked Sendable {
    var renderer: Renderer?
    @Published var hasModel: Bool        = false
    @Published var isLoading: Bool       = false
    @Published var errorMessage: String? = nil
    @Published var modelCount: Int       = 0
    @Published var selectedModelIndex: Int = 0
    @Published var selectedMaterial: MaterialType = .gold
    @Published var floorReflection:  Bool         = false
    @Published var floorEnabled:     Bool         = true
    @Published var glitterStrength:  Float        = 0.005
}

private enum PickerMode { case load, append }

struct ContentView: View {
    @StateObject private var state = RendererState()
    @State private var showFilePicker = false
    @State private var pickerMode: PickerMode = .load
    @State private var panelExpanded = true

    var body: some View {
        ZStack(alignment: .topTrailing) {

            // ── Full-screen Metal surface ─────────────────────────────────────
            MetalView(rendererState: state)
                .ignoresSafeArea()

            // ── Empty-state prompt ────────────────────────────────────────────
            if !state.hasModel && !state.isLoading {
                VStack(spacing: 16) {
                    Image(systemName: "rotate.3d")
                        .font(.system(size: 60))
                        .foregroundStyle(.white.opacity(0.5))
                    Text("Load a jewellery model to begin")
                        .foregroundStyle(.white.opacity(0.7))
                        .font(.headline)
                    Button("Open OBJ / STL…") {
                        pickerMode = .load
                        showFilePicker = true
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.init(red: 0.9, green: 0.7, blue: 0.3))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // ── Loading spinner ───────────────────────────────────────────────
            if state.isLoading {
                ProgressView("Loading…")
                    .padding(20)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .foregroundStyle(.white)
            }

            // ── Error banner (top-left) ───────────────────────────────────────
            if let err = state.errorMessage {
                VStack {
                    HStack {
                        Text(err)
                            .foregroundStyle(.white)
                            .font(.caption)
                            .padding(10)
                            .background(Color.red.opacity(0.85),
                                        in: RoundedRectangle(cornerRadius: 8))
                            .padding(.leading, 16)
                            .onTapGesture { state.errorMessage = nil }
                        Spacer()
                    }
                    .padding(.top, 60)
                    Spacer()
                }
            }

            // ── Floating right-edge panel ─────────────────────────────────────
            HStack(spacing: 0) {
                Spacer()
                VStack(alignment: .trailing, spacing: 0) {

                    // Collapse / expand toggle
                    Button {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) {
                            panelExpanded.toggle()
                        }
                    } label: {
                        Image(systemName: panelExpanded
                              ? "chevron.right.circle.fill"
                              : "slider.horizontal.3")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 44, height: 44)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 56)
                    .padding(.trailing, 16)

                    if panelExpanded {
                        ControlPanel(
                            selectedMaterial:   state.selectedMaterial,
                            hasModel:           state.hasModel,
                            modelCount:         state.modelCount,
                            selectedModelIndex: state.selectedModelIndex,
                            floorReflection:    state.floorReflection,
                            floorEnabled:       state.floorEnabled,
                            glitterStrength:    state.glitterStrength,
                            onLoad: {
                                pickerMode = .load
                                showFilePicker = true
                            },
                            onAppend: {
                                pickerMode = .append
                                showFilePicker = true
                            },
                            onSetMaterial: { mat in
                                state.renderer?.setMaterial(mat)
                                state.selectedMaterial = mat
                            },
                            onSelectModel: { i in
                                state.renderer?.selectModel(at: i)
                                state.selectedModelIndex = i
                                if let mat = state.renderer?.selectedModelMaterial {
                                    state.selectedMaterial = mat
                                }
                            },
                            onToggleFloorReflection: {
                                state.floorReflection.toggle()
                                state.renderer?.floorReflection = state.floorReflection
                                state.renderer?.frameIndex = 0
                            },
                            onToggleFloor: {
                                state.floorEnabled.toggle()
                                state.renderer?.floorEnabled = state.floorEnabled
                                state.renderer?.frameIndex = 0
                            },
                            onGlitterChange: { v in
                                state.glitterStrength = v
                                state.renderer?.glitterStrength = v
                                print("glitterStrength: \(v)")
                            }
                        )
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                        .padding(.trailing, 8)
                    }

                    Spacer()
                }
            }
        }
        .background(Color.black)
        .fileImporter(
            isPresented: $showFilePicker,
            allowedContentTypes: [
                UTType(filenameExtension: "obj") ?? .data,
                UTType(filenameExtension: "stl") ?? .data
            ],
            allowsMultipleSelection: false
        ) { result in
            handleFilePicker(result: result)
        }
    }

    private func handleFilePicker(result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            state.isLoading    = true
            state.errorMessage = nil
            let renderer  = state.renderer
            let appending = (pickerMode == .append)
            Task.detached(priority: .userInitiated) {
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                do {
                    if appending {
                        try renderer?.appendModel(url: url)
                    } else {
                        try renderer?.loadModel(url: url)
                    }
                    await MainActor.run {
                        state.hasModel           = true
                        state.modelCount         = renderer?.modelCount ?? 0
                        state.selectedModelIndex = renderer?.selectedModelIndex ?? 0
                        state.selectedMaterial   = renderer?.selectedModelMaterial ?? .gold
                        state.isLoading          = false
                    }
                } catch {
                    await MainActor.run {
                        state.errorMessage = "Failed to load: \(error.localizedDescription)"
                        state.isLoading    = false
                    }
                }
            }
        case .failure(let error):
            state.errorMessage = error.localizedDescription
        }
    }
}
