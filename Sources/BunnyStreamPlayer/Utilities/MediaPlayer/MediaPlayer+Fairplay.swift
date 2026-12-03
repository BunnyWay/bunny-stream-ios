import Foundation

extension MediaPlayer {
  /// Creates a `MediaPlayer` instance configured with the specified video and FairPlay details.
  ///
  /// This factory method attempts to create a URL using the given `videoId` and `cdn`. If successful, it initializes
  /// a `FairPlayStreamHandler` with the `videoId` and `libraryId`, sets up the `MediaPlayer`, and associates the `FairPlayStreamHandler`
  /// with the `MediaPlayer`. If any step of the process fails, it returns `nil`.
  ///
  /// - Parameters:
  ///   - video: A `Video` for the video to be played.
  ///   - token: Optional embed-view token, required when the library enforces token authentication.
  ///   - expires: Expiration timestamp that `token` was signed with.
  ///   - headers: Optional HTTP headers (such as `Referer` or `User-Agent`) to inject into the underlying asset's network requests.
  ///   - cmcdSession: The CMCD session to report under; a new one for `video` when `nil`.
  ///
  /// - Returns: A `MediaPlayer` instance.
  ///
  /// Example Usage:
  /// ```
  /// let player = MediaPlayer.make(video: video)
  /// ```
  static func make(
    video: Video,
    token: String? = nil,
    expires: Int64? = nil,
    headers: [String: String]? = nil,
    cmcdSession: CMCDSession? = nil
  ) -> MediaPlayer {
    let url = URL(string: video.playlistUrl ?? "")!
    let fairPlayHandler = FairPlayStreamHandler(videoId: video.guid, libraryId: video.libraryId, token: token, expires: expires)
    let subtitlesProvider = MediaPlayerSubtitlesProvider(video: video)
    let cmcdSession = cmcdSession ?? CMCDSession(contentId: video.guid, streamType: .vod)
    // FairPlay/VOD can't inject per request, so the session header is built once, as `st=v`.
    let cmcdHeaders = CMCDHeaderBuilder.staticSessionHeaders(
      for: CMCDSession(contentId: cmcdSession.contentId, streamType: .vod, sessionId: cmcdSession.sessionId)
    )
    let mediaPlayer = MediaPlayer(
      url: url,
      fairPlayHandler: fairPlayHandler,
      subtitlesProvider: subtitlesProvider,
      // An integrator's own headers win over the CMCD ones on a clash.
      httpHeaders: cmcdHeaders.merging(headers ?? [:]) { _, custom in custom }
    )

    mediaPlayer.attachCMCDSession(cmcdSession, streamType: .vod)
    mediaPlayer.startCMCDEventReporting(pullZoneId: video.pullZoneId, videoLibraryId: video.libraryId)

    Task { try? await subtitlesProvider.loadSubtitles() }

    return mediaPlayer
  }
}
