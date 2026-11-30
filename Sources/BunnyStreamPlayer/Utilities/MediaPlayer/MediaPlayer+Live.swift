import AVFoundation

extension MediaPlayer {
  /// - Parameter cmcdSession: The session to report under; pass the caller's to keep its `sid`.
  static func makeLive(url: URL, seekableWindowSeconds: Double, cmcdSession: CMCDSession) -> MediaPlayer {
    let streamType: CMCDSession.StreamType = seekableWindowSeconds > 0 ? .event : .live
    let player = MediaPlayer(liveURL: url, cmcdSession: cmcdSession, streamType: streamType)
    player.kind = seekableWindowSeconds > 0 ? .event : .live
    // Reset playbackInterval now that kind is set so duration returns .infinity for .live
    player.playbackInterval = (0, player.duration)
    return player
  }

  static func makeLive(url: URL, seekableWindowSeconds: Double, contentId: String) -> MediaPlayer {
    makeLive(
      url: url,
      seekableWindowSeconds: seekableWindowSeconds,
      cmcdSession: CMCDSession(contentId: contentId, streamType: .live)
    )
  }

  var isAtLiveEdge: Bool {
      guard let range = currentItem?.seekableTimeRanges.last?.timeRangeValue else {
          return true
      }
      
    return abs(currentTimeSeconds - range.end.seconds) < 3.0
  }

  func snapToLiveEdge(toleranceSeconds: Double = 2.0) {
      guard let range = currentItem?.seekableTimeRanges.last?.timeRangeValue else {
          return
      }
      
    seek(
      to: range.end,
      toleranceBefore: CMTimeMakeWithSeconds(toleranceSeconds, preferredTimescale: 1),
      toleranceAfter: .zero
    )
  }
}
