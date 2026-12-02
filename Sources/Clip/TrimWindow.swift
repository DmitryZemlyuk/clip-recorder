import AppKit
import AVKit
import SwiftUI
import ClipKit

/// Window with the video, an always-visible trimming strip and one row of actions:
/// No sound, Replace the original, Trash, Show in Finder and Save.
@MainActor
final class TrimWindowController: NSObject, NSWindowDelegate {
    private(set) var url: URL
    private let window: NSWindow
    private let playerView = AVPlayerView()
    private let state = TrimState()
    private var timeObserver: Any?
    private weak var observedPlayer: AVPlayer?
    private var loadTask: Task<Void, Never>?
    /// Called with the old file and the one that now holds the recording (nil = moved to Trash).
    var onFileChanged: ((URL, URL?) -> Void)?
    var onClose: (() -> Void)?

    /// `announce`: message shown in a toast when the window opens (e.g. right after recording).
    init(url: URL, announce: String? = nil) {
        self.url = url
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 640),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 640, height: 440)
        window.delegate = self

        playerView.controlsStyle = .inline
        playerView.showsFullScreenToggleButton = true

        let panel = NSHostingView(rootView: TrimPanel(
            state: state,
            onSeek: { [weak self] t in self?.seek(to: t) },
            onRangeEdited: { [weak self] edge in self?.rangeEdited(edge) },
            onMuted: { [weak self] m in self?.playerView.player?.isMuted = m },
            onTrash: { [weak self] in self?.trash() },
            onReveal: { [weak self] in self?.reveal() },
            onSave: { [weak self] in self?.save() }))
        let root = NSView()
        playerView.translatesAutoresizingMaskIntoConstraints = false
        panel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(playerView)
        root.addSubview(panel)
        NSLayoutConstraint.activate([
            playerView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            playerView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            playerView.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            playerView.bottomAnchor.constraint(equalTo: panel.topAnchor),
            panel.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            panel.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        // Fixed full-width strip, so the toast is centred from its first frame and never re-lays out.
        let toast = PassThroughHostingView(rootView: ToastView(state: state))
        toast.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(toast)
        NSLayoutConstraint.activate([
            toast.leadingAnchor.constraint(equalTo: playerView.leadingAnchor, constant: 16),
            toast.trailingAnchor.constraint(equalTo: playerView.trailingAnchor, constant: -16),
            toast.topAnchor.constraint(equalTo: playerView.topAnchor, constant: 14),
            toast.heightAnchor.constraint(equalToConstant: 64)
        ])
        window.contentView = root
        load()
        window.center()
        if let announce { state.show(announce) }
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        // Focus on the video (space plays it), not on the first control.
        window.makeFirstResponder(playerView)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.window.makeFirstResponder(self.playerView)
        }
    }

    // MARK: Loading

    private func load() {
        window.title = url.deletingPathExtension().lastPathComponent
        window.representedURL = url
        detachTimeObserver()
        let player = AVPlayer(url: url)
        playerView.player = player
        observedPlayer = player
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.state.playhead = t.seconds.isFinite ? t.seconds : 0 }
        }
        state.reset()
        let url = self.url
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            let asset = AVURLAsset(url: url)
            let duration = (try? await asset.load(.duration).seconds) ?? 0
            let audio = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
            var audioRate: Double = 0
            for t in audio { audioRate += Double((try? await t.load(.estimatedDataRate)) ?? 0) }
            let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
            guard let self, !Task.isCancelled, self.url == url else { return }
            let d = duration.isFinite ? duration : 0
            self.state.duration = d
            self.state.end = d
            self.state.hasAudio = !audio.isEmpty
            self.state.fileSize = size
            self.state.audioBytes = audioRate / 8 * d
            self.state.loaded = true
            await self.loadThumbnails(asset: asset, duration: d, url: url)
        }
    }

    private func loadThumbnails(asset: AVURLAsset, duration: Double, url: URL) async {
        guard duration > 0 else { return }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 240, height: 120)
        gen.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 2)
        gen.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 2)
        let count = 12
        var images: [NSImage] = []
        for i in 0..<count {
            let t = CMTime(seconds: duration * (Double(i) + 0.5) / Double(count), preferredTimescale: 600)
            if let cg = try? await gen.image(at: t).image {
                images.append(NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
            }
            if Task.isCancelled || self.url != url { return }
        }
        state.thumbnails = images
    }

    private func detachTimeObserver() {
        if let o = timeObserver { observedPlayer?.removeTimeObserver(o) }
        timeObserver = nil
    }

    // MARK: Playback within the range

    private func seek(to t: Double) {
        let time = CMTime(seconds: max(0, min(t, state.duration)), preferredTimescale: 600)
        playerView.player?.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        state.playhead = time.seconds
    }

    /// Keeps playback inside the selection and shows the frame at the moved edge.
    private func rangeEdited(_ edge: TrimEdge) {
        guard let item = playerView.player?.currentItem else { return }
        item.reversePlaybackEndTime = CMTime(seconds: state.start, preferredTimescale: 600)
        item.forwardPlaybackEndTime = CMTime(seconds: state.end, preferredTimescale: 600)
        playerView.player?.pause()
        seek(to: edge == .start ? state.start : state.end)
    }

    // MARK: Actions

    private func save() {
        guard state.hasChanges, !state.busy else { return }
        let src = url
        let range = CMTimeRange(start: CMTime(seconds: state.start, preferredTimescale: 600),
                                end: CMTime(seconds: state.end, preferredTimescale: 600))
        let trimmed = state.isTrimmed
        let keepAudio = !(state.muted && state.hasAudio)
        let replace = Prefs.shared.replaceOnTrim
        let dir = src.deletingLastPathComponent()
        let tmp = dir.appendingPathComponent(".\(UUID().uuidString).mp4")
        let suffix = trimmed ? L("file.trimmed") : L("file.muted")
        let replacedToast = trimmed ? L("toast.trimmed") : L("toast.muted")
        state.busy = true
        playerView.player?.pause()
        Task { [weak self] in
            do {
                try await Finalizer.export(src: src, range: trimmed ? range : nil, keepAudio: keepAudio, dst: tmp)
                var result: URL
                if replace {
                    self?.detachTimeObserver()
                    self?.playerView.player?.replaceCurrentItem(with: nil)
                    _ = try FileManager.default.replaceItemAt(src, withItemAt: tmp)
                    result = src
                } else {
                    let name = Naming.derivedName(src.lastPathComponent, suffix: suffix)
                    result = Naming.uniqueURL(in: dir, name: name) { FileManager.default.fileExists(atPath: $0.path) }
                    try FileManager.default.moveItem(at: tmp, to: result)
                }
                guard let self else { return }
                self.url = result
                self.onFileChanged?(src, result)
                self.load()
                self.state.show(replace ? replacedToast : LF("toast.copy", result.lastPathComponent))
            } catch {
                try? FileManager.default.removeItem(at: tmp)
                guard let self else { return }
                self.state.busy = false
                if self.playerView.player?.currentItem == nil { self.load() }
                showAlert(trimmed ? L("error.trim") : L("error.save"), error.localizedDescription)
            }
        }
    }

    private func trash() {
        detachTimeObserver()
        playerView.player?.replaceCurrentItem(with: nil)
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            onFileChanged?(url, nil)
            window.close()
        } catch {
            load()
            showAlert(L("error.save"), error.localizedDescription)
        }
    }

    private func reveal() {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func windowWillClose(_ notification: Notification) {
        loadTask?.cancel()
        detachTimeObserver()
        playerView.player?.pause()
        playerView.player = nil
        onClose?()
    }
}

enum TrimEdge { case start, end }

@MainActor
final class TrimState: ObservableObject {
    @Published var loaded = false
    @Published var duration: Double = 0
    @Published var start: Double = 0
    @Published var end: Double = 0
    @Published var playhead: Double = 0
    @Published var muted = false
    @Published var hasAudio = false
    @Published var fileSize: Int64 = 0
    @Published var audioBytes: Double = 0
    @Published var thumbnails: [NSImage] = []
    @Published var busy = false
    @Published var toast: String?
    /// Changes on every toast, so the checkmark bounces even when the text repeats.
    @Published var toastID = 0
    private var toastTask: Task<Void, Never>?

    /// Shortest piece that can be kept.
    static let minLength: Double = 0.3
    private static let tolerance: Double = 0.05

    func reset() {
        loaded = false
        duration = 0; start = 0; end = 0; playhead = 0
        muted = false; hasAudio = false
        fileSize = 0; audioBytes = 0
        thumbnails = []
        busy = false
    }

    var isTrimmed: Bool {
        loaded && (start > Self.tolerance || end < duration - Self.tolerance)
    }

    var hasChanges: Bool { isTrimmed || (muted && hasAudio) }

    /// Rough size of the result: the kept share of the file, minus the sound if it's removed.
    var estimatedSize: Int64 {
        guard duration > 0 else { return fileSize }
        var bytes = Double(fileSize)
        if muted && hasAudio { bytes = max(0, bytes - audioBytes) }
        return Int64(bytes * (end - start) / duration)
    }

    /// Shows a short confirmation over the video for a few seconds.
    func show(_ message: String) {
        toastTask?.cancel()
        if toast != nil { toast = nil }   // replay the entrance for a new message
        toastID += 1
        withAnimation(.spring(response: 0.45, dampingFraction: 0.6)) { toast = message }
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) { self?.toast = nil }
        }
    }
}

// MARK: - Panel under the video

private struct TrimPanel: View {
    @ObservedObject var state: TrimState
    @ObservedObject var prefs = Prefs.shared
    let onSeek: (Double) -> Void
    let onRangeEdited: (TrimEdge) -> Void
    let onMuted: (Bool) -> Void
    let onTrash: () -> Void
    let onReveal: () -> Void
    let onSave: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            TrimStrip(state: state, onSeek: onSeek, onRangeEdited: onRangeEdited)
                .frame(height: 52)
                .disabled(state.busy || !state.loaded)
                .allowsHitTesting(!state.busy && state.loaded)
            HStack {
                Text(Format.precise(0))
                Spacer()
                Text("\(Format.precise(state.start)) – \(Format.precise(state.end))")
                    .foregroundStyle(.primary)
                    .fontWeight(.medium)
                Spacer()
                Text(Format.precise(state.duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                if state.busy {
                    ProgressView().controlSize(.small)
                    Text(L("trim.saving")).foregroundStyle(.secondary)
                } else {
                    infoText.lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 8)
                Toggle(L("trim.nosound.toggle"), isOn: $state.muted)
                    .toggleStyle(.checkbox)
                    .fixedSize()
                    .disabled(state.busy || !state.hasAudio)
                    .help(state.hasAudio ? "" : L("trim.nosound.none"))
                Toggle(L("trim.replace"), isOn: $prefs.replaceOnTrim)
                    .toggleStyle(.checkbox)
                    .fixedSize()
                    .disabled(state.busy)
                Button(role: .destructive, action: onTrash) {
                    Image(systemName: "trash").foregroundStyle(.red)
                }
                .glassButton()
                .help(L("trim.trash"))
                .accessibilityLabel(L("trim.trash"))
                .disabled(state.busy)
                Button(action: onReveal) {
                    Image(systemName: "folder")
                }
                .glassButton()
                .help(L("trim.reveal"))
                .accessibilityLabel(L("trim.reveal"))
                .disabled(state.busy)
                Button(L("trim.save"), action: onSave)
                    .prominentGlassButton()
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(state.busy || !state.hasChanges)
            }
            .font(.callout)
            .controlSize(.large)
            .padding(.top, 6)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 12)
        .onChange(of: state.muted) { _, m in onMuted(m) }
    }

    private var infoText: Text {
        guard state.loaded else { return Text(" ") }
        let original = "\(Format.duration(state.duration)) · \(bytes(state.fileSize))"
        if state.hasChanges {
            return Text("\(Format.seconds(state.end - state.start, unit: L("unit.sec"))) · ≈ \(bytes(state.estimatedSize)) ")
                .foregroundColor(.secondary)
                + Text(LF("trim.was", original)).foregroundColor(Color(nsColor: .tertiaryLabelColor))
        }
        let suffix = state.hasAudio ? "" : " · " + L("trim.nosound")
        return Text(original + suffix).foregroundColor(.secondary)
    }
}

/// Thumbnails with a yellow frame: drag its edges to choose what to keep,
/// click or drag elsewhere to move the playhead.
private struct TrimStrip: View {
    @ObservedObject var state: TrimState
    let onSeek: (Double) -> Void
    let onRangeEdited: (TrimEdge) -> Void
    private let handle: CGFloat = 12
    /// Value of the dragged edge when the drag began, so the grip doesn't jump under the pointer.
    @State private var dragBase: Double?

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let h = geo.size.height
            let xs = x(state.start, w), xe = x(state.end, w)
            ZStack(alignment: .topLeading) {
                // Thumbnails
                HStack(spacing: 0) {
                    if state.thumbnails.isEmpty {
                        Color.primary.opacity(0.08)
                    } else {
                        ForEach(Array(state.thumbnails.enumerated()), id: \.offset) { _, img in
                            Image(nsImage: img)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: w / CGFloat(state.thumbnails.count), height: h)
                                .clipped()
                        }
                    }
                }
                .frame(width: w, height: h)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                // What gets cut off
                Rectangle().fill(Color(nsColor: .windowBackgroundColor).opacity(0.72))
                    .frame(width: max(0, xs), height: h)
                Rectangle().fill(Color(nsColor: .windowBackgroundColor).opacity(0.72))
                    .frame(width: max(0, w - xe), height: h)
                    .offset(x: xe)

                // Yellow frame with grips
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.yellow, lineWidth: 3)
                    .frame(width: max(handle * 2, xe - xs), height: h)
                    .offset(x: min(xs, w - handle * 2))
                    .allowsHitTesting(false)

                // Playhead
                Rectangle().fill(Color.red)
                    .frame(width: 2, height: h)
                    .offset(x: min(max(0, x(state.playhead, w) - 1), w - 2))
                    .allowsHitTesting(false)

                grip(edge: .start, width: w, height: h)
                    .offset(x: min(xs, w - handle * 2))
                grip(edge: .end, width: w, height: h)
                    .offset(x: max(min(xs, w - handle * 2) + handle, xe - handle))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local).onChanged { v in
                onSeek(min(max(time(v.location.x, w), state.start), state.end))
            })
            .coordinateSpace(name: "strip")
        }
    }

    private func grip(edge: TrimEdge, width w: CGFloat, height h: CGFloat) -> some View {
        UnevenRoundedRectangle(cornerRadii: edge == .start
                               ? .init(topLeading: 10, bottomLeading: 10)
                               : .init(bottomTrailing: 10, topTrailing: 10), style: .continuous)
            .fill(Color.yellow)
            .frame(width: handle, height: h)
            .overlay(Capsule().fill(Color.black.opacity(0.45)).frame(width: 2, height: h * 0.4))
            .contentShape(Rectangle().inset(by: -6))
            .highPriorityGesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("strip")).onChanged { v in
                let base = dragBase ?? (edge == .start ? state.start : state.end)
                if dragBase == nil { dragBase = base }
                let t = base + Double(v.translation.width / w) * state.duration
                switch edge {
                case .start: state.start = min(max(0, t), max(0, state.end - TrimState.minLength))
                case .end: state.end = max(min(state.duration, t), min(state.duration, state.start + TrimState.minLength))
                }
                onRangeEdited(edge)
            }.onEnded { _ in dragBase = nil })
            .pointerStyle(.columnResize)
            .accessibilityLabel(edge == .start ? L("trim.start.handle") : L("trim.end.handle"))
    }

    private func x(_ t: Double, _ w: CGFloat) -> CGFloat {
        guard state.duration > 0 else { return 0 }
        return CGFloat(t / state.duration) * w
    }

    private func time(_ x: CGFloat, _ w: CGFloat) -> Double {
        guard w > 0 else { return 0 }
        return Double(min(max(0, x), w) / w) * state.duration
    }
}

// MARK: - Toast

private struct ToastView: View {
    @ObservedObject var state: TrimState

    var body: some View {
        ZStack(alignment: .top) {
            if let text = state.toast {
                Label {
                    Text(text).lineLimit(1).truncationMode(.middle)
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.white, .green)
                        .symbolEffect(.bounce.up, value: state.toastID)
                }
                .font(.body.weight(.semibold))
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .glassCapsule()
                .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                .id(state.toastID)
                .transition(.asymmetric(
                    insertion: .scale(scale: 0.5, anchor: .top).combined(with: .opacity).combined(with: .offset(y: -18)),
                    removal: .opacity.combined(with: .offset(y: -10))))
                .accessibilityAddTraits(.isStaticText)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
    }
}

/// Lets clicks through to the video underneath.
private final class PassThroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
