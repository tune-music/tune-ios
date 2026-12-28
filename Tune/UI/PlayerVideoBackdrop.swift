import AVFoundation
import Combine
import SwiftUI
import UIKit

enum VideoTimelineSync {
    static func targetPosition(audioSeconds: Double, videoDuration: Double) -> Double {
        guard videoDuration.isFinite, videoDuration > 0, audioSeconds.isFinite else { return 0 }
        let clamped = max(0, audioSeconds)
        return clamped.truncatingRemainder(dividingBy: videoDuration)
    }

    static func circularDrift(actual: Double, target: Double, videoDuration: Double) -> Double {
        guard videoDuration.isFinite, videoDuration > 0, actual.isFinite, target.isFinite else { return 0 }
        var a = actual.truncatingRemainder(dividingBy: videoDuration)
        if a < 0 { a += videoDuration }
        var t = target.truncatingRemainder(dividingBy: videoDuration)
        if t < 0 { t += videoDuration }
        let raw = abs(a - t)
        return min(raw, videoDuration - raw)
    }
}

struct PlayerVideoBackdropView: View {
    let videoURL: URL?
    let isPlaying: Bool
    let isEnabled: Bool
    let lyricsOpen: Bool
    let playbackRate: Float
    let seekRevision: Int
    let positionProvider: () -> Double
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
                    playing: isPlaying && activity.active,
                    playbackRate: playbackRate,
                    seekRevision: seekRevision,
                    positionProvider: positionProvider,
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
                .animation(.easeInOut(duration: 0.28), value: lyricsOpen)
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
    let playbackRate: Float
    let seekRevision: Int
    let positionProvider: () -> Double
    let onReadyChanged: (Bool) -> Void

    func makeUIView(context: Context) -> PlayerLayerContainer {
        let view = PlayerLayerContainer()
        view.onReadyChanged = onReadyChanged
        view.configure(
            url: url,
            playing: playing,
            playbackRate: playbackRate,
            seekRevision: seekRevision,
            positionProvider: positionProvider
        )
        return view
    }

    func updateUIView(_ uiView: PlayerLayerContainer, context: Context) {
        uiView.onReadyChanged = onReadyChanged
        uiView.configure(
            url: url,
            playing: playing,
            playbackRate: playbackRate,
            seekRevision: seekRevision,
            positionProvider: positionProvider
        )
    }

    static func dismantleUIView(_ uiView: PlayerLayerContainer, coordinator: ()) {
        uiView.teardown()
    }
}

private final class PlayerLayerContainer: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var onReadyChanged: ((Bool) -> Void)?
    private var positionProvider: (() -> Double)?
    private var playbackRate: Float = 1.0
    private var lastSeekRevision: Int = 0
    private var wasPlaying = false
    private var initialSynced = false
    private var isSeeking = false
    private var layerReady = false
    private var lastSyncTime = Date.distantPast

    private var queuePlayer: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var currentURL: URL?
    private var readyObservation: NSKeyValueObservation?
    private var statusObservation: NSKeyValueObservation?
    private var currentItemObservation: NSKeyValueObservation?
    private var itemStatusObservation: NSKeyValueObservation?
    private var periodicTimeObserver: Any?

    private var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        playerLayer.videoGravity = .resizeAspectFill
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        url: URL,
        playing: Bool,
        playbackRate: Float,
        seekRevision: Int,
        positionProvider: @escaping () -> Double
    ) {
        let clampedRate = min(max(playbackRate, 0.5), 2.0)
        self.positionProvider = positionProvider
        self.playbackRate = clampedRate

        if currentURL != url {
            teardown()
            currentURL = url
            lastSeekRevision = seekRevision
            wasPlaying = playing

            let item = AVPlayerItem(url: url)
            let player = AVQueuePlayer()
            player.isMuted = true
            player.allowsExternalPlayback = false
            player.preventsDisplaySleepDuringVideoPlayback = false
            player.defaultRate = clampedRate
            let looper = AVPlayerLooper(player: player, templateItem: item)
            self.queuePlayer = player
            self.looper = looper
            playerLayer.player = player

            readyObservation = playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.layerReady = layer.isReadyForDisplay
                    if self.layerReady {
                        self.performInitialSyncIfNeeded()
                    }
                    self.notifyReadyIfNeeded()
                }
            }
            statusObservation = player.observe(\.status, options: [.new]) { [weak self] av, _ in
                if av.status == .failed {
                    Task { @MainActor [weak self] in
                        self?.onReadyChanged?(false)
                    }
                }
            }
            currentItemObservation = player.observe(\.currentItem, options: [.initial, .new]) { [weak self] av, _ in
                let item = av.currentItem
                Task { @MainActor [weak self] in
                    self?.observeCurrentItem(item)
                }
            }
            periodicTimeObserver = player.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 1.0, preferredTimescale: 600),
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.syncTimeline(force: false)
                }
            }
        } else {
            let seekChanged = seekRevision != lastSeekRevision
            let resumedPlaying = playing && !wasPlaying
            lastSeekRevision = seekRevision
            wasPlaying = playing
            if seekChanged || resumedPlaying {
                syncTimeline(force: true)
            }
        }

        if let player = queuePlayer {
            player.defaultRate = clampedRate
            if playing {
                player.play()
                if player.rate > 0, abs(player.rate - clampedRate) > 0.01 {
                    player.rate = clampedRate
                }
            } else {
                player.pause()
            }
        }
    }

    private func observeCurrentItem(_ item: AVPlayerItem?) {
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        guard let item else { return }
        itemStatusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] playerItem, _ in
            if playerItem.status == .readyToPlay {
                Task { @MainActor [weak self] in
                    self?.performInitialSyncIfNeeded()
                }
            } else if playerItem.status == .failed {
                Task { @MainActor [weak self] in
                    self?.onReadyChanged?(false)
                }
            }
        }
    }

    @MainActor
    private func performInitialSyncIfNeeded() {
        guard !initialSynced, let player = queuePlayer, let item = player.currentItem, item.status == .readyToPlay else {
            return
        }
        initialSynced = true
        let dur = item.duration.seconds
        guard dur.isFinite, dur > 0.25 else {
            notifyReadyIfNeeded()
            return
        }
        let target = VideoTimelineSync.targetPosition(audioSeconds: positionProvider?() ?? 0, videoDuration: dur)
        guard target > 0.12 else {
            notifyReadyIfNeeded()
            return
        }
        isSeeking = true
        lastSyncTime = Date()
        let tolerance = CMTime(seconds: 0.25, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSeeking = false
                self.notifyReadyIfNeeded()
            }
        }
    }

    @MainActor
    private func notifyReadyIfNeeded() {
        onReadyChanged?(layerReady && initialSynced && !isSeeking)
    }

    @MainActor
    private func syncTimeline(force: Bool) {
        guard initialSynced, !isSeeking, let player = queuePlayer, let item = player.currentItem, item.status == .readyToPlay else {
            return
        }
        let dur = item.duration.seconds
        guard dur.isFinite, dur > 0.25 else { return }
        let target = VideoTimelineSync.targetPosition(audioSeconds: positionProvider?() ?? 0, videoDuration: dur)
        let current = item.currentTime().seconds
        let actual = current.isFinite ? current : 0
        let drift = VideoTimelineSync.circularDrift(actual: actual, target: target, videoDuration: dur)
        let now = Date()
        let threshold: Double = force ? 0.15 : 0.65
        let cooldown: Double = force ? 0.12 : 0.8
        guard drift > threshold, now.timeIntervalSince(lastSyncTime) >= cooldown else { return }
        lastSyncTime = now
        isSeeking = true
        let tolerance = CMTime(seconds: 0.25, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isSeeking = false
            }
        }
    }

    func teardown() {
        if let observer = periodicTimeObserver {
            queuePlayer?.removeTimeObserver(observer)
            periodicTimeObserver = nil
        }
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        currentItemObservation?.invalidate()
        currentItemObservation = nil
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
        initialSynced = false
        isSeeking = false
        layerReady = false
    }
}
