import SwiftUI
import PhotosUI
import CoreImage
import UniformTypeIdentifiers

/// The studio: a live depth-music-video preview on top, a transport + source bar, and the
/// contre-jour control deck below. One screen, cinematic, French-first.
struct StudioView: View {
    @StateObject private var render = RenderModel()
    @StateObject private var audio = AudioConductor()

    @State private var videoItem: PhotosPickerItem?
    @State private var imageItem: PhotosPickerItem?
    @State private var showAudioImporter = false
    @State private var loadingMessage: String?

    @State private var exportProgress: Double?
    @State private var exportToast: String?
    @State private var showError: String?

    private let exporter = VideoExporter()

    var body: some View {
        ZStack {
            Palette.skyGradient.ignoresSafeArea()
            backlitVignette.ignoresSafeArea()

            VStack(spacing: 14) {
                header
                preview
                sourceBar
                ScrollView {
                    ControlsPanel(params: $render.params, bands: render.currentBands)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                    exportButton
                        .padding(.horizontal, 16)
                        .padding(.bottom, 24)
                }
            }
            .padding(.top, 4)

            if let msg = loadingMessage { loadingOverlay(msg) }
            if let p = exportProgress { exportOverlay(p) }
        }
        .task { await bootstrap() }
        // Stream the live bands into the render model for the Metal view.
        .onReceive(audio.$bands) { render.currentBands = $0 }
        .onChange(of: videoItem) { _, item in Task { await loadVideo(item) } }
        .onChange(of: imageItem) { _, item in Task { await loadImage(item) } }
        .fileImporter(isPresented: $showAudioImporter,
                      allowedContentTypes: [.audio, .mp3, .wav, .mpeg4Audio, .aiff],
                      allowsMultipleSelection: false) { result in
            handleAudioImport(result)
        }
        .alert("Oups", isPresented: Binding(get: { showError != nil }, set: { if !$0 { showError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(showError ?? "") }
        .overlay(alignment: .bottom) {
            if let toast = exportToast {
                toastView(toast).padding(.bottom, 30).transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    // MARK: - Sections

    private var header: some View {
        VStack(spacing: 2) {
            Text("LE CONTRE-JOUR")
                .font(.system(size: 22, weight: .heavy, design: .rounded))
                .tracking(3)
                .foregroundStyle(
                    LinearGradient(colors: [Palette.amberHot, Palette.amber, Palette.ember],
                                   startPoint: .leading, endPoint: .trailing))
            Text("clip musical en profondeur")
                .font(.caption2.weight(.medium))
                .tracking(2)
                .foregroundStyle(Palette.inkDim)
        }
    }

    private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Palette.abyss)
            if render.source != nil {
                PreviewMetalView(renderModel: render)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            FocusReticleOverlay()
                .allowsHitTesting(false)
            VStack {
                HStack {
                    provenanceBadge
                    Spacer()
                    if audio.isPlaying { liveMeter }
                }
                .padding(12)
                Spacer()
            }
        }
        .aspectRatio(16.0/9.0, contentMode: .fit)
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Palette.teal.opacity(0.4), lineWidth: 1)
        )
        .padding(.horizontal, 16)
        .shadow(color: Palette.ember.opacity(0.25), radius: 24, y: 8)
    }

    private var provenanceBadge: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(render.provenance.isTrue ? Palette.amber : Palette.tealBright)
                .frame(width: 7, height: 7)
            Text(render.provenance.label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Palette.ink)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Capsule().fill(Palette.abyss.opacity(0.7)))
        .overlay(Capsule().strokeBorder(Palette.teal.opacity(0.4), lineWidth: 0.5))
    }

    private var liveMeter: some View {
        HStack(spacing: 3) {
            meterBar(render.currentBands.bass, Palette.ember)
            meterBar(render.currentBands.mid, Palette.amber)
            meterBar(render.currentBands.high, Palette.tealBright)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Capsule().fill(Palette.abyss.opacity(0.7)))
    }

    private func meterBar(_ v: SpectralBands.ValueType, _ color: Color) -> some View {
        Capsule().fill(color)
            .frame(width: 4, height: 6 + 18 * CGFloat(min(1, v)))
            .animation(.easeOut(duration: 0.1), value: v)
    }

    private var sourceBar: some View {
        HStack(spacing: 10) {
            // Play / pause the audio bed.
            Button {
                audio.toggle()
            } label: {
                Image(systemName: audio.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(Palette.amber)
            }

            sourcePill(icon: "film.stack", title: "Clip Cinématique") {
                PhotosPicker(selection: $videoItem, matching: .videos, photoLibrary: .shared()) {
                    pillLabel(icon: "film.stack", title: "Clip")
                }
            }
            sourcePill(icon: "photo", title: "Image") {
                PhotosPicker(selection: $imageItem, matching: .images, photoLibrary: .shared()) {
                    pillLabel(icon: "photo", title: "Image")
                }
            }
            Button { showAudioImporter = true } label: {
                pillLabel(icon: "waveform", title: audioPillTitle)
            }
            Button { audio.loadBundledBed() } label: {
                pillLabel(icon: "music.note", title: "Lit")
            }
            .opacity(audio.sourceName == "Lit synthétisé" ? 0.5 : 1)
        }
        .padding(.horizontal, 16)
    }

    private var audioPillTitle: String {
        let n = audio.sourceName
        if n == "Lit synthétisé" { return "Audio" }
        return n.count > 8 ? String(n.prefix(8)) + "…" : n
    }

    private func sourcePill<Content: View>(icon: String, title: String, @ViewBuilder content: () -> Content) -> some View {
        content()
    }

    private func pillLabel(icon: String, title: String) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 16, weight: .semibold))
            Text(title).font(.caption2.weight(.medium))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .foregroundStyle(Palette.ink)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.teal.opacity(0.28)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.teal.opacity(0.4), lineWidth: 0.5))
    }

    private var exportButton: some View {
        Button {
            Task { await runExport() }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "square.and.arrow.up.on.square.fill")
                Text("Exporter le clip")
                    .font(.headline.weight(.bold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .foregroundStyle(Palette.abyss)
            .background(
                LinearGradient(colors: [Palette.amberHot, Palette.amber, Palette.ember],
                               startPoint: .leading, endPoint: .trailing),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: Palette.ember.opacity(0.5), radius: 16, y: 6)
        }
        .disabled(render.source == nil || exportProgress != nil)
    }

    // MARK: - Overlays

    private var backlitVignette: some View {
        RadialGradient(colors: [.clear, Palette.abyss.opacity(0.55)],
                       center: .center, startRadius: 120, endRadius: 520)
    }

    private func loadingOverlay(_ msg: String) -> some View {
        ZStack {
            Palette.abyss.opacity(0.6).ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView().tint(Palette.amber).scaleEffect(1.3)
                Text(msg).font(.subheadline).foregroundStyle(Palette.ink)
            }
            .padding(28)
            .background(RoundedRectangle(cornerRadius: 18).fill(Palette.abyss.opacity(0.9)))
        }
    }

    private func exportOverlay(_ p: Double) -> some View {
        ZStack {
            Palette.abyss.opacity(0.7).ignoresSafeArea()
            VStack(spacing: 16) {
                Text("Rendu du clip…").font(.headline).foregroundStyle(Palette.ink)
                ProgressView(value: p).tint(Palette.amber).frame(width: 220)
                Text("\(Int(p * 100)) %").font(.caption.monospacedDigit()).foregroundStyle(Palette.amber)
                Text("profondeur · brume · pulsation")
                    .font(.caption2).foregroundStyle(Palette.inkDim)
            }
            .padding(30)
            .background(RoundedRectangle(cornerRadius: 20).fill(Palette.abyss.opacity(0.92)))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Palette.teal.opacity(0.4), lineWidth: 1))
        }
    }

    private func toastView(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Palette.abyss)
            .padding(.horizontal, 20).padding(.vertical, 12)
            .background(Capsule().fill(Palette.amber))
            .shadow(radius: 10)
    }

    // MARK: - Actions

    private func bootstrap() async {
        // Load the bundled demo so the whole experience runs immediately, then start the bed.
        if let sample = StillDepthSource.bundledSample() {
            render.setSource(sample)
        } else {
            // Last-resort: a generated radial-depth solid so the screen is never empty.
            let solid = CIImage(color: CIColor(red: 0.05, green: 0.18, blue: 0.22))
                .cropped(to: CGRect(x: 0, y: 0, width: 1280, height: 720))
            let depth = DepthEstimator.radialDepth(extent: solid.extent)
            render.setSource(StillDepthSource(colour: solid, depth: depth, provenance: .radialEstimate))
        }
        audio.play()
    }

    private func loadVideo(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        loadingMessage = "Lecture de la profondeur…"
        defer { loadingMessage = nil }
        do {
            guard let file = try await item.loadTransferable(type: VideoFile.self) else {
                showError = "Impossible de charger la vidéo."
                return
            }
            if let source = await CinematicVideoSource.load(url: file.url) {
                render.setSource(source)
            } else {
                showError = "Vidéo illisible. Essaie une autre."
            }
        } catch {
            showError = error.localizedDescription
        }
    }

    private func loadImage(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        loadingMessage = "Estimation de la profondeur…"
        defer { loadingMessage = nil }
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let ci = CIImage(data: data) else {
                showError = "Image illisible."
                return
            }
            // Bake in the picked image's orientation.
            let oriented = ci.oriented(forExifOrientation: 1)
            let source = StillDepthSource.fromPickedImage(oriented)
            render.setSource(source)
        } catch {
            showError = error.localizedDescription
        }
    }

    private func handleAudioImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            audio.loadAudioFile(url: url)
            if !audio.isPlaying { audio.play() }
        case .failure(let error):
            showError = error.localizedDescription
        }
    }

    private func runExport() async {
        guard let source = render.source else { return }
        exportProgress = 0
        defer { exportProgress = nil }
        let settings = VideoExporter.Settings(
            fps: 30,
            duration: source.isStill ? 8.0 : min(max(source.duration, 4), 12),
            maxDimension: 1080)
        do {
            _ = try await exporter.export(
                source: source,
                audioSamples: audio.sourceSamples,
                audioSampleRate: audio.sourceSampleRate,
                params: render.params,
                settings: settings) { p in
                    Task { @MainActor in exportProgress = p }
                }
            withAnimation { exportToast = "Clip enregistré dans Photos ✦" }
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            withAnimation { exportToast = nil }
        } catch {
            showError = "Export impossible : \(error.localizedDescription)"
        }
    }
}

extension SpectralBands {
    typealias ValueType = Float
}
