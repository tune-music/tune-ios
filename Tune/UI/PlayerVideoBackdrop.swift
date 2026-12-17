import AVFoundation
import Combine
import SwiftUI
import UIKit

struct PlayerVideoBackdropView: View {
    let videoURL: URL?
    let isPlaying: Bool
    let isEnabled: Bool
    let lyricsOpen: Bool
    @Binding var videoVisible: Bool

    @ObservedObject private var activity = AppActivity.shared
    @ObservedObject private var connectivity = Connectivity.shared
    @State private var activeURL: URL?
    @State private var readyToDisplay = false

    private var shouldShowVideo: Bool {
        isEnabled &&
        !connectivity.offline &&
        !Settings.offlineMode &&
        !ProcessInfo.processInfo.isLowPowerModeEnabled &&
        activity.active &&
        videoURL != nil
    }

    var body: some View {
        ZStack {
            if let activeURL {
                VideoLoopLayer(
                    url: activeURL,
                    playing: isPlaying && !lyricsOpen && activity.active,
                    onReadyChanged: { ready in
                        withAnimation(.easeInOut(duration: 0.35)) {
                            readyToDisplay = ready
                            videoVisible = ready
                        }
                    }
                )
                .opacity(readyToDisplay ? 1 : 0)
            }
            if readyToDisplay {
                LinearGradient(
                    colors: lyricsOpen
                        ? [Color.black.opacity(0.74), Color.black.opacity(0.68), Color.black.opacity(0.88)]
                        : [Color.black.opacity(0.55), Color.black.opacity(0.26), Color.black.opacity(0.84)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .task(id: "\(videoURL?.absoluteString ?? "")|\(shouldShowVideo)") {
            guard shouldShowVideo, let target = videoURL else {
                readyToDisplay = false
                videoVisible = false
                activeURL = nil
                return
            }
            if activeURL == target { return }
            readyToDisplay = false
            videoVisible = false
            activeURL = nil
            // Keep audio buffering priority before starting background video.
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled, shouldShowVideo else { return }
            activeURL = target
        }
        .onDisappear {
            readyToDisplay = false
            videoVisible = false
            activeURL = nil
        }
    }
}

private struct VideoLoopLayer: UIViewRepresentable {
    let url: URL
    let playing: Bool
    let onReadyChanged: (Bool) -> Void

    func makeUIView(context: Context) -> PlayerLayerContainer {
        let view = PlayerLayerContainer()
        view.onReadyChanged = onReadyChanged
        view.configure(url: url, playing: playing)
        return view
    }

    func updateUIView(_ uiView: PlayerLayerContainer, context: Context) {
        uiView.onReadyChanged = onReadyChanged
        uiView.configure(url: url, playing: playing)
    }

    static func dismantleUIView(_ uiView: PlayerLayerContainer, coordinator: ()) {
        uiView.teardown()
    }
}

private final class PlayerLayerContainer: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var onReadyChanged: ((Bool) -> Void)?
    private var queuePlayer: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var currentURL: URL?
    private var readyObservation: NSKeyValueObservation?
    private var statusObservation: NSKeyValueObservation?

    private var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        playerLayer.videoGravity = .resizeAspectFill
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(url: URL, playing: Bool) {
        if currentURL != url {
            teardown()
            currentURL = url
            let item = AVPlayerItem(url: url)
            let player = AVQueuePlayer()
            player.isMuted = true
            player.allowsExternalPlayback = false
            player.preventsDisplaySleepDuringVideoPlayback = false
            let looper = AVPlayerLooper(player: player, templateItem: item)
            self.queuePlayer = player
            self.looper = looper
            playerLayer.player = player

            readyObservation = playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.onReadyChanged?(layer.isReadyForDisplay)
                }
            }
            statusObservation = player.observe(\.status, options: [.new]) { [weak self] av, _ in
                if av.status == .failed {
                    Task { @MainActor [weak self] in
                        self?.onReadyChanged?(false)
                    }
                }
            }
        }
        if playing {
            queuePlayer?.play()
        } else {
            queuePlayer?.pause()
        }
    }

    func teardown() {
        readyObservation?.invalidate()
        readyObservation = nil
        statusObservation?.invalidate()
        statusObservation = nil
        queuePlayer?.pause()
        looper?.disableLooping()
        looper = nil
        queuePlayer = nil
        playerLayer.player = nil
        currentURL = nil
    }
}
