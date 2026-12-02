import AppKit
import AVKit
import SwiftUI
import Combine
import ClipKit

/// Window with the video and the system trimming bar (the same one QuickTime uses).
@MainActor
final class TrimWindowController: NSObject, NSWindowDelegate {
    private(set) var url: URL
    private let window: NSWindow
    private let playerView = AVPlayerView()
    private let state = TrimState()
    private var statusObserver: AnyCancellable?
    private var autoTrim: Bool
    /// Called with the old file and the one that now holds the recording (nil = moved to Trash).
    var onFileChanged: ((URL, URL?) -> Void)?
    var onClose: (() -> Void)?

    /// `announce`: message shown in a toast when the window opens (e.g. right after recording).
    init(url: URL, autoTrim: Bool, announce: String? = nil) {
        self.url = url
        self.autoTrim = autoTrim
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 600),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = false
        window.minSize = NSSize(width: 560, height: 400)
        window.delegate = self

        playerView.controlsStyle = .floating
        playerView.showsFullScreenToggleButton = true

        let bar = NSHostingView(rootView: TrimBar(state: state,
                                                  onTrash: { [weak self] in self?.trash() },
                                                  onReveal: { [weak self] in self?.reveal() },
                                                  onTrim: { [weak self] in self?.beginTrimming() },
                                                  onMute: { [weak self] in self?.removeSound() }))
        let root = NSView()
        playerView.translatesAutoresizingMaskIntoConstraints = false
        bar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(playerView)
        root.addSubview(bar)
        NSLayoutConstraint.activate([
            playerView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            playerView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            playerView.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            playerView.bottomAnchor.constraint(equalTo: bar.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: root.bottomAnchor)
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
        // Focus on the video (space plays it), not on the first button.
        window.makeFirstResponder(playerView)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.window.makeFirstResponder(self.playerView)
        }
    }

    private func load() {
        window.title = url.deletingPathExtension().lastPathComponent
        window.representedURL = url
        let item = AVPlayerItem(url: url)
        playerView.player = AVPlayer(playerItem: item)
        state.busy = false
        state.hasAudio = false
        Task { [weak self] in
            guard let self, let info = await RecordingInfo.load(self.url) else { return }
            let audio = await Finalizer.hasAudio(info.url)
            var text = LF("trim.info", Format.duration(info.duration), bytes(info.size))
            if !audio { text += " · " + L("trim.nosound") }
            self.state.info = text
            self.state.hasAudio = audio
        }
        statusObserver = item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self, status == .readyToPlay else { return }
                self.statusObserver = nil
                if self.autoTrim { self.beginTrimming() }
            }
    }

    private func beginTrimming() {
        guard !state.busy, playerView.canBeginTrimming else { return }
        autoTrim = false
        state.trimming = true
        playerView.beginTrimming { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                self.state.trimming = false
                if result == .okButton { self.applyTrim() }
            }
        }
    }

    private func applyTrim() {
        guard let item = playerView.player?.currentItem else { return }
        let duration = item.duration
        var start = item.reversePlaybackEndTime
        var end = item.forwardPlaybackEndTime
        if !start.isValid || start.isIndefinite { start = .zero }
        if !end.isValid || end.isIndefinite { end = duration }
        let range = CMTimeRange(start: start, end: end)
        // Nothing cut off – nothing to do.
        let tol = CMTime(value: 1, timescale: 20)
        if CMTimeCompare(start, tol) < 0 && duration.isValid && CMTimeCompare(CMTimeSubtract(duration, end), tol) < 0 {
            return
        }
        guard CMTimeCompare(range.duration, .zero) > 0 else { return }

        save(suffix: L("file.trimmed"), replacedToast: L("toast.trimmed"), errorTitle: L("error.trim")) { src, dst in
            try await Finalizer.trim(src: src, range: range, dst: dst)
        }
    }

    /// Saves the video without its sound tracks.
    private func removeSound() {
        guard !state.busy, state.hasAudio else { return }
        save(suffix: L("file.muted"), replacedToast: L("toast.muted"), errorTitle: L("error.save")) { src, dst in
            try await Finalizer.removeAudio(src: src, dst: dst)
        }
    }

    /// Runs `make` into a temporary file, then replaces the original or adds a copy
    /// (by the "Replace the original" checkbox), reloads the player and shows a toast.
    private func save(suffix: String, replacedToast: String, errorTitle: String,
                      make: @escaping (URL, URL) async throws -> Void) {
        let src = url
        let replace = Prefs.shared.replaceOnTrim
        let dir = src.deletingLastPathComponent()
        let tmp = dir.appendingPathComponent(".\(UUID().uuidString).mp4")
        state.busy = true
        Task { [weak self] in
            do {
                try await make(src, tmp)
                var result: URL
                if replace {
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
                showAlert(errorTitle, error.localizedDescription)
            }
        }
    }

    private func trash() {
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
        playerView.player?.pause()
        playerView.player = nil
        onClose?()
    }
}

@MainActor
final class TrimState: ObservableObject {
    @Published var info = ""
    @Published var busy = false
    @Published var trimming = false
    @Published var hasAudio = false
    @Published var toast: String?
    /// Changes on every toast, so the checkmark bounces even when the text repeats.
    @Published var toastID = 0
    private var toastTask: Task<Void, Never>?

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

private struct TrimBar: View {
    @ObservedObject var state: TrimState
    @ObservedObject var prefs = Prefs.shared
    let onTrash: () -> Void
    let onReveal: () -> Void
    let onTrim: () -> Void
    let onMute: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if state.busy {
                ProgressView().controlSize(.small)
                Text(L("trim.saving")).foregroundStyle(.secondary)
            } else if state.trimming {
                Text(L("trim.hint")).foregroundStyle(.secondary)
            } else {
                Text(state.info).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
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
            if !state.trimming {
                Button(action: onMute) {
                    Label(L("trim.mute"), systemImage: "speaker.slash")
                }
                .glassButton()
                .tint(.accentColor)
                .disabled(state.busy || !state.hasAudio)
                Button(L("trim.start"), action: onTrim)
                    .prominentGlassButton()
                    .disabled(state.busy)
            }
        }
        .font(.callout)
        .controlSize(.large)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}
