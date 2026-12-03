import AVFoundation
import BunnyStreamAPI
#if canImport(UIKit)
import UIKit
#endif

@MainActor
final class LivePlaybackController: ObservableObject {
    enum State {
        case loading
        case playable(MediaPlayer, Video)
        case countdown(until: Date, thumbnailUrl: URL?, title: String?)
        case trailer(vodId: String, scheduledStart: Date?, statusMessage: LiveStreamMessage?, title: String?)
        case offline(message: LiveStreamMessage, thumbnailUrl: URL?)
        case error(message: LiveStreamMessage, thumbnailUrl: URL?)
    }

    @Published private(set) var state: State = .loading {
        didSet { notifyStateChangeIfNeeded() }
    }
    /// Player UI customization (font, primary color, controls…) from the /play endpoint, once loaded.
    @Published private(set) var customization: LiveStreamPlayData.PlayerCustomization?
    var userWantsPlay = false

    /// Called whenever a poll fails, including transient failures the loop recovers from.
    /// Set by ``BunnyStreamLivePlayer`` from its `onPlaybackError` parameter.
    var onPlaybackError: ((Error) -> Void)?
    /// Called when the publicly visible state changes. Set by ``BunnyStreamLivePlayer``.
    var onStateChange: ((BunnyLiveStreamPlaybackState) -> Void)? {
        didSet { lastPublishedState = nil; notifyStateChangeIfNeeded() }
    }

    /// The last value handed to ``onStateChange``, so internal churn that doesn't change the
    /// public state (a rebuilt player for the same URL, say) doesn't spam the observer.
    private var lastPublishedState: BunnyLiveStreamPlaybackState?

    /// Whether what's playing is a finished stream's recording rather than the live edge.
    /// The distinction comes from the resolved display state, not from the player.
    private var isPlayingVodRecording = false

    private let api: BunnyStreamAPI
    private let liveStreams: DefaultLiveStreamRepository
    private let accessKey: String
    private let libraryId: Int
    private let streamId: String
    private let token: String?
    private let expires: Int64?
    private let playDataLoader: LiveStreamPlayDataLoader

    /// One CMCD session per viewing: the countdown, the live edge and the recording share its `sid`.
    /// Replaced on ``stop()`` so the next ``start()`` reports as a new session.
    private(set) var cmcdSession: CMCDSession

    /// The library's pull zone from the last `/play`, for CMCD event-mode beacons.
    private var pullZoneId: Int64?
    /// Set once the waiting screen has asked `/play` for the pull zone, so a failed or empty answer
    /// is not retried on every 5 s poll. Cleared on ``stop()``.
    private var hasRequestedPullZoneId = false

    /// CMCD `ce` "waiting" records while the stream has not started (offline, countdown, trailer).
    private lazy var cmcdWaiting = CMCDWaitingReporter { [weak self] record, _ in
        guard let self else { return }
        CMCDEventReporter.reporter(pullZoneId: pullZoneId, videoLibraryId: libraryId)?.enqueue(record)
    }

    private var pollTask: Task<Void, Never>?
    private var isStopped = false

    private var stallObserver: NSObjectProtocol?
    private var failureObserver: NSObjectProtocol?
    private var itemStatusObserver: NSKeyValueObservation?
    private var lifecycleObservers: [NSObjectProtocol] = []

    init(
        bunnyStreamAPI: BunnyStreamAPI,
        accessKey: String,
        libraryId: Int,
        streamId: String,
        token: String? = nil,
        expires: Int64? = nil
    ) {
        self.api = bunnyStreamAPI
        self.liveStreams = DefaultLiveStreamRepository(bunnyStreamAPI: bunnyStreamAPI)
        self.accessKey = accessKey
        self.libraryId = libraryId
        self.streamId = streamId
        self.token = token
        self.expires = expires
        self.playDataLoader = LiveStreamPlayDataLoader(bunnyStreamAPI: bunnyStreamAPI)
        self.cmcdSession = CMCDSession(contentId: streamId, streamType: .live)
    }

    deinit {
        pollTask?.cancel()
    }

    func start() {
        isStopped = false
        configureAudioSession()
        observeLifecycle()
        firePoll()
    }

    /// Activates the `.playback` audio session so audio keeps playing under the silent switch and,
    /// crucially, so Picture in Picture can start (`isPictureInPicturePossible` requires it). The
    /// VOD player does the same; the live path previously skipped it.
    private func configureAudioSession() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [])
        try? session.setActive(true)
        #endif
    }

    func stop() {
        isStopped = true
        pollTask?.cancel()
        pollTask = nil
        removeItemObservers()
        teardownCurrentPlayer()
        cmcdWaiting.stop()
        lifecycleObservers.forEach(NotificationCenter.default.removeObserver)
        lifecycleObservers = []
        state = .loading
        hasRequestedPullZoneId = false
        cmcdSession = CMCDSession(contentId: streamId, streamType: .live)
    }
}

// MARK: - Polling loop

private extension LivePlaybackController {
    static let pollInterval: UInt64 = 5_000_000_000 // 5s in nanoseconds

    func firePoll() {
        guard !isStopped else { return }
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.executePoll()
                guard !Task.isCancelled, self?.isStopped != true else { break }
                try? await Task.sleep(nanoseconds: Self.pollInterval)
            }
        }
    }

    func executePoll() async {
        guard !isStopped else { return }
        do {
            let stream = try await liveStreams.getLiveStream(libraryId: libraryId, streamId: streamId)
            guard !Task.isCancelled else { return }
            let displayState = resolveDisplayState(from: stream)
            await MainActor.run { [weak self] in self?.apply(displayState: displayState) }
        } catch let error as BunnyLiveStreamError where error.isPermanent {
            // 401/403/404/410 and malformed requests — retrying can't help, so stop the loop.
            // Any 403 reads as a generic "not available" to viewers — see `VideoPlayerError.notAvailable`.
            let message: LiveStreamMessage = error.statusCode == 403 ? .notAvailable : .error
            await MainActor.run { [weak self] in
                self?.isStopped = true
                self?.state = .error(message: message, thumbnailUrl: nil)
                self?.onPlaybackError?(error)
            }
        } catch {
            // Transient (5xx, network) — loop continues after sleep.
            await MainActor.run { [weak self] in self?.onPlaybackError?(error) }
        }
    }
}

// MARK: - Public state

extension LivePlaybackController {
    /// The current state, reduced to what ``BunnyLiveStreamPlaybackState`` exposes.
    var publicState: BunnyLiveStreamPlaybackState {
        switch state {
        case .loading:
            return .loading
        case .playable:
            return .playing(isVodRecording: isPlayingVodRecording)
        case .countdown(let until, _, let title):
            return .countdown(until: until, title: title)
        case .trailer(let vodId, let scheduledStart, _, let title):
            return .trailer(vodId: vodId, scheduledStart: scheduledStart, title: title)
        // Observers get a ready-to-display string, already in the language the dashboard pinned.
        case .offline(let message, _):
            return .offline(message: message.localized(languageCode: customization?.uiLanguage))
        case .error(let message, _):
            return .failed(message: message.localized(languageCode: customization?.uiLanguage))
        }
    }

    private func notifyStateChangeIfNeeded() {
        guard let onStateChange else { return }
        let current = publicState
        guard current != lastPublishedState else { return }
        lastPublishedState = current
        onStateChange(current)
    }
}

// MARK: - State application

private extension LivePlaybackController {
    func apply(displayState: LiveStreamDisplayState) {
        updateCMCDWaiting(for: displayState)
        switch displayState {
        case .playable(let url, let isVodRecording):
            handlePlayable(url: url, isVodRecording: isVodRecording)
        case .countdown(let date, let thumbnailUrl, let title):
            teardownCurrentPlayer()
            state = .countdown(until: date, thumbnailUrl: thumbnailUrl, title: title)
        case .trailer(let vodId, let scheduledStart, let statusMessage, let title):
            teardownCurrentPlayer()
            state = .trailer(vodId: vodId, scheduledStart: scheduledStart, statusMessage: statusMessage, title: title)
        case .offline(let message, let thumbnailUrl):
            teardownCurrentPlayer()
            state = .offline(message: message, thumbnailUrl: thumbnailUrl)
        case .error(let message, let thumbnailUrl):
            isStopped = true
            teardownCurrentPlayer()
            state = .error(message: message, thumbnailUrl: thumbnailUrl)
        }
    }

    /// Reports the stream as waiting while it has not started: offline because it is not active yet,
    /// counting down, or showing its trailer. An ended or failed stream is not waiting.
    func updateCMCDWaiting(for displayState: LiveStreamDisplayState) {
        let isWaiting: Bool
        switch displayState {
        case .countdown, .trailer: isWaiting = true
        case .offline(let message, _): isWaiting = message == .notActive
        case .playable, .error: isWaiting = false
        }
        guard isWaiting, CMCDConfiguration.isEventModeEnabled else { return cmcdWaiting.stop() }
        fetchPullZoneIdIfNeeded()
        cmcdWaiting.setWaiting(true, session: cmcdSession)
    }

    /// `/play` is otherwise loaded only once the stream plays, but waiting beacons need the pull
    /// zone too. Best effort, one attempt per viewing: without it the collector still gets the
    /// library, and the player's own `/play` fills it in once the stream starts.
    func fetchPullZoneIdIfNeeded() {
        guard pullZoneId == nil, !hasRequestedPullZoneId else { return }
        hasRequestedPullZoneId = true
        Task { [weak self] in
            guard let self else { return }
            let playData = try? await playDataLoader.load(libraryId: libraryId, streamId: streamId, token: token, expires: expires)
            if pullZoneId == nil { pullZoneId = playData?.pullZoneId }
        }
    }

    func handlePlayable(url: URL, isVodRecording: Bool) {
        // Recorded vs live edge: the player can't tell them apart, so keep it from the
        // display state for `publicState` to report.
        isPlayingVodRecording = isVodRecording

        // Don't restart if already playing the same URL — unless the player item has failed.
        if case .playable(let existing, _) = state {
            let existingURL = existing.sourceURL ?? (existing.currentItem?.asset as? AVURLAsset)?.url
            let itemFailed = existing.currentItem?.status == .failed
            if existingURL == url && !itemFailed { return }
        }

        if isVodRecording {
            loadRecordingPlayer(fallbackURL: url)
        } else {
            // Fetch /play for HLS URL + DVR seekable window.
            // Don't change state yet — current state (trailer/countdown) stays visible until player is ready.
            Task { [weak self] in
                guard let self else { return }
                let player: MediaPlayer
                var loadedCustomization: LiveStreamPlayData.PlayerCustomization?
                do {
                    let playData = try await playDataLoader.load(
                        libraryId: libraryId,
                        streamId: streamId,
                        token: token,
                        expires: expires
                    )
                    loadedCustomization = playData.customization
                    pullZoneId = playData.pullZoneId ?? pullZoneId
                    player = MediaPlayer.makeLive(
                        url: playData.playbackURL,
                        seekableWindowSeconds: playData.seekableWindow,
                        cmcdSession: cmcdSession,
                        pullZoneId: pullZoneId,
                        videoLibraryId: libraryId
                    )
                } catch VideoPlayerError.notAvailable {
                    // Refused (403), not merely unavailable — the fallback URL would be refused too.
                    if !isStopped { settleOnNotAvailable() }
                    return
                } catch {
                    player = MediaPlayer.makeLive(
                        url: url,
                        seekableWindowSeconds: 0,
                        cmcdSession: cmcdSession,
                        pullZoneId: pullZoneId,
                        videoLibraryId: libraryId
                    )
                }
                observeItem(player)
                if userWantsPlay { player.play() }
                await MainActor.run { [weak self] in
                    // Stopped meanwhile: this player is never shown, so it must not report either.
                    guard let self, !self.isStopped else { return player.stopCMCDEventReporting() }
                    self.teardownCurrentPlayer()
                    if let loadedCustomization { self.customization = loadedCustomization }
                    // Live has no named renditions from /play, so only "Auto" is offered.
                    self.state = .playable(player, Self.liveStubVideo(streamId: self.streamId, libraryId: self.libraryId))
                }
            }
        }
    }

    /// Builds a VOD player for an ended live stream's recording.
    ///
    /// The recording is a regular VOD once the stream ends, so it plays through the same path as
    /// any other VOD — `/videos/{guid}/play` → `Video` → `MediaPlayer.make` — which sets up
    /// FairPlay, CMCD (`.vod`) and finite/scrubbable playback. The live `playbackUrlHls` points at
    /// the (now-dead) live edge, so it's used only as a fallback while the recording config isn't
    /// available yet. Once the recording player is up, polling stops — the ended state is terminal.
    func loadRecordingPlayer(fallbackURL: URL) {
        Task { [weak self] in
            guard let self else { return }
            let player: MediaPlayer
            let video: Video
            do {
                let config = try await VideoPlayerConfigLoader().load(libraryId: libraryId, videoId: streamId, accessKey: accessKey, token: token, expires: expires)
                // The real Video carries the recording's resolutions/captions so the quality menu
                // offers actual renditions instead of only "Auto".
                video = Video(response: config)
                player = MediaPlayer.make(video: video, token: token, expires: expires, cmcdSession: cmcdSession)
            } catch VideoPlayerError.notAvailable {
                // Refused (403) — the fallback URL would be refused too.
                if !isStopped { settleOnNotAvailable() }
                return
            } catch {
                video = Self.liveStubVideo(streamId: streamId, libraryId: libraryId)
                player = MediaPlayer(
                    liveURL: fallbackURL,
                    cmcdSession: cmcdSession,
                    streamType: .vod
                )
                player.startCMCDEventReporting(pullZoneId: pullZoneId, videoLibraryId: libraryId)
            }
            observeItem(player)
            if userWantsPlay { player.play() }
            await MainActor.run { [weak self] in
                // Stopped meanwhile: this player is never shown, so it must not report either.
                guard let self, !self.isStopped else { return player.stopCMCDEventReporting() }
                self.teardownCurrentPlayer()
                self.state = .playable(player, video)
                // The recording is static — stop the 5s poll. Player-failure recovery still re-polls.
                self.pollTask?.cancel()
                self.pollTask = nil
            }
        }
    }

    /// Minimal `Video` for players without a fetched VOD config (live edge, or recording fallback).
    /// Only "Auto" quality is offered since no named renditions are known.
    static func liveStubVideo(streamId: String, libraryId: Int) -> Video {
        Video(
            guid: streamId,
            chaptersList: nil,
            moments: [],
            thumbnailCount: 0,
            width: 0,
            height: 0,
            length: 0,
            captions: [],
            libraryId: libraryId,
            resolutions: [.auto],
            seekPath: nil,
            playlistUrl: nil
        )
    }

    func teardownCurrentPlayer() {
        guard case .playable(let player, _) = state else { return }
        player.pause()
        player.stopCMCDEventReporting()
        removeItemObservers()
    }
}

// MARK: - Player item observation

private extension LivePlaybackController {
    func observeItem(_ player: MediaPlayer) {
        removeItemObservers()
        let center = NotificationCenter.default
        stallObserver = center.addObserver(
            forName: AVPlayerItem.playbackStalledNotification,
            object: player.currentItem,
            queue: .main
        ) {
            [weak self] _ in MainActor.assumeIsolated {
                self?.handlePlayerFailure()
            }
        }

        failureObserver = center.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification,
            object: player.currentItem,
            queue: .main
        ) {
            [weak self] _ in MainActor.assumeIsolated {
                self?.handlePlayerFailure()
            }
        }

        itemStatusObserver = player.currentItem?.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor [weak self] in self?.handlePlayerFailure() }
        }

        // Telling a DNS-level country block apart from an outage needs a host lookup, which
        // lands after `handlePlayerFailure` has already decided the failure looked transient
        // and resumed polling. This is the verdict arriving late; stop for good.
        player.onBlockedByDNS = { [weak self] in
            MainActor.assumeIsolated { self?.settleOnNotAvailable() }
        }
    }

    func handlePlayerFailure() {
        removeItemObservers()
        // A 403 is final: polling can't lift geo-blocking or a rejected token, and the API keeps
        // reporting "running", so re-polling would only rebuild the same refused player forever.
        // Anything else — stalls, 404s while the encoder reconnects, network — keeps recovering.
        if case .playable(let player, _) = state, player.isRefusedAsForbidden {
            settleOnNotAvailable()
            return
        }
        firePoll()
    }

    /// Stops for good on "Video is not available" — the same generic wording as VOD, whatever
    /// caused the 403.
    func settleOnNotAvailable() {
        isStopped = true
        pollTask?.cancel()
        pollTask = nil
        teardownCurrentPlayer()
        state = .error(message: .notAvailable, thumbnailUrl: nil)
        // Reported as a permanent error, as the `onPlaybackError` contract asks integrators to check.
        onPlaybackError?(BunnyLiveStreamError(kind: .unauthorized, statusCode: 403))
    }

    func removeItemObservers() {
        stallObserver.map(NotificationCenter.default.removeObserver)
        failureObserver.map(NotificationCenter.default.removeObserver)
        stallObserver = nil
        failureObserver = nil
        itemStatusObserver = nil
    }
}

// MARK: - App lifecycle

private extension LivePlaybackController {
    func observeLifecycle() {
        lifecycleObservers.forEach(NotificationCenter.default.removeObserver)
        lifecycleObservers = []
        #if canImport(UIKit)
        let center = NotificationCenter.default
        
        lifecycleObservers = [
            center.addObserver(
                forName: UIApplication.willResignActiveNotification,
                object: nil, queue: .main
            ) {
                [weak self] _ in MainActor.assumeIsolated {
                    self?.pollTask?.cancel()
                    self?.pollTask = nil
                }
            },
            center.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil, queue: .main
            ) {
                [weak self] _ in MainActor.assumeIsolated {
                    self?.firePoll()
                }
            }
        ]
        #endif
    }
}
