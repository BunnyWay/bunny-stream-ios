# Changelog

All notable changes to Bunny Stream iOS are documented in this file. The format follows
[Keep a Changelog](https://keepachangelog.com/), and the project follows semantic versioning:

- `MAJOR` versions may include breaking API or behavior changes.
- `MINOR` versions add functionality in a backward-compatible way.
- `PATCH` versions include backward-compatible bug fixes and maintenance updates.

## [Unreleased]

### Added

- CMCD v2 event mode: with `CMCDConfiguration.isEventModeEnabled = true` the players send Common
  Media Client Data beacons to Bunny's collector:
  - play state changes (`ps`), debounced by 500 ms;
  - a heartbeat every 30 s (`t`), also while paused;
  - bitrate changes (`bc`);
  - fatal errors (`e`), with the error code (`ec`) and the HTTP status of a failed request (`rc`);
  - while a live stream has not started yet (countdown, trailer, offline), a `waiting` event
    every 30 s.

  A playback's beacons and its media requests share one session id. A live stream keeps one
  session from waiting through playback and the recording, including rebuilt players. Beacons are
  batched, retried when they fail, capped at 500 queued records and flushed when the app goes to
  the background. They carry the library's pull zone and library id. Off by default;
  `CMCDConfiguration.eventEndpoint` and `eventBasicAuth` point it at another collector, such as a
  staging one. Every record is logged under the `CMCDBeacon` category in Console.app. The
  behaviour matches the Android SDK.
- `pullZoneId` on `BunnyLiveStreamPlayData` and `LiveStreamPlayData`: the library's pull zone, as
  the `/play` endpoints return it.

- 24/7 live streams: `BunnyLiveStreamType.channel`, next to the default `.event`. Set it with
  `BunnyLiveStreamCreateRequest.streamType` and read it from `BunnyLiveStream.streamType`. A
  channel has no publishing time limit and no 12-hour limit on its schedule, but it can't record a
  VOD. A type the SDK doesn't know yet reads as `.event`.
- `BunnyLiveStreamCreateRequest.autoStartOnIngestDetected` and
  `BunnyLiveStream.autoStartOnIngestDetected`: the stream goes live as soon as the encoder sends
  video, without a `startLiveStream` call.
- `updateLiveStream(libraryId:streamId:patch:)` with a `BunnyLiveStreamPatch` changes only the
  fields you set and returns the updated stream. A field set to `.removed` is cleared, so you can
  now remove a scheduled start or end time (the end also while the stream is live), a description,
  a trailer or the outputs. It is a new requirement of `LiveStreamRepository`: a type of your own
  that conforms to the protocol, such as a test double, has to add it.
- The Example App's live stream editor has 24/7 and auto-start switches and an end time that can
  be set, moved and removed, also on a running stream. Saving sends only the fields that changed.

### Changed

- `updateLiveStream(libraryId:streamId:request:)` is deprecated in favour of the `patch:` version.
  It keeps working: it now sends the same non-nil fields through the API's `PATCH` call, because
  the `PUT` it used is deprecated in the Stream API.
- Live stream outputs are sent and read as `outputs`, which replaced the deprecated `rtmpOutputs`
  in the Stream API. Responses that only carry `rtmpOutputs` are still read.
  `BunnyLiveStream.rtmpOutputs` and the request properties keep their names.
- `BunnyLiveStreamError.message` now carries the server's reason when the response has one, for
  example why a patch was refused (such as the 12-hour limit for an event) or "The maximum of 3
  concurrent live streams was reached", including for statuses such as 400 that used to come back
  without a message. 401, 403 and 404 keep their generic wording. Calls made through
  `BunnyStreamAPI.client` directly are unchanged.
- CMCD on live manifest and segment requests carries three new keys, as the Android SDK sends
  them: `br`, the bitrate of the variant a video, init or audio segment belongs to, from its HLS
  master playlist; `d`, the duration of an audio or video segment, from its media playlist; and
  `mtp`, the throughput measured on the player's own segment downloads. `bl` and `mtp` are rounded
  to 100 ms and 100 kbps, as CTA-5004 requires. VOD keeps its static `CMCD-Session` header.

### Fixed

- Fix the playback speed menu ignoring the library's Player > Playback speed setting. It was
  hardcoded to 0.5x–2x; it now lists the speeds the `/play` endpoint returns, as the web embed
  does (e.g. including 4x when enabled), and falls back to 0.5x–2x when the setting is missing.
- Fix the Quality menu playing a lower rendition than the one selected (e.g. 1080p played 720p).
  Each entry capped the bitrate at a fixed per-resolution value that sat below the peak bandwidth
  Bunny measures per video. Caps are now derived from the stream's own variants. 1440p and 2160p
  renditions are now listed instead of being dropped. Switching to a lower quality mid-playback
  still takes effect only after AVPlayer plays out what it has already buffered.
- Fix FairPlay playback freezing at 0:00 for videos whose key ID contains `/` in base64. The
  content ID was read from the `skd://` URI's host, which stops at the first `/`, so the license
  was requested for a truncated ID. The whole URI payload is now decoded, including URL-safe
  base64 and unpadded IDs, and an unrecognised key URI is logged instead of failing silently.
- Fix the package not resolving when pinned to an exact version: TUSKit, Kingfisher and
  SwiftSubtitles were branch dependencies, which SwiftPM rejects under a version pin. They now use
  version ranges (`from: "3.4.3"`, `from: "8.2.0"` and `from: "1.8.2"`).
- Fix live CMCD values that Bunny's CDN analytics reads from the `CMCD` query parameter:
  - CMCD on media requests is now CMCD v1, which is what Bunny's CDN reads: the `v=2` key is
    gone. CMCD v2 is reserved for event mode.
  - Live streams with a DVR window sent `st=e`, which the CDN rejects. They now send `st=l`.
  - `su` was set only until the first segment arrived. It now marks requests made before playback
    starts and while playback waits for data after a seek or a stall.
  - `bs` was sent on every request, manifests included, whenever AVPlayer's buffer was empty, so
    the initial load also counted as a stall. It is now sent once, on the first video segment
    requested after a stall that happens once playback has started.
- The User-Agent now names the OS version and device model, e.g.
  `bunny-stream-ios/1.0.0 (mobile; iOS 18.1; iPhone15,2)`.

## [1.0.0] - Unreleased

The first tagged release of Bunny Stream iOS. Until now the package could only be consumed from a
branch or a commit SHA; from this release on, `.upToNextMajor(from: "1.0.0")` resolves.

Headline addition: live streaming across the SDK — playback, broadcasting from the device camera,
and live stream management.

### Added

- **Live playback** — `BunnyStreamLivePlayer`, a self-driving SwiftUI view that polls the stream
  and swaps between states on its own: countdown for a scheduled stream, looping muted pre-stream
  trailer, live playback with DVR seeking and jump-to-live, offline before the start and after the
  end, and the recording once a finished stream is converted to a VOD.
  - `onStateChange` reports what the player is showing as a `BunnyLiveStreamPlaybackState`
    (`loading`, `playing(isVodRecording:)`, `countdown(until:title:)`,
    `trailer(vodId:scheduledStart:title:)`, `offline(message:)`, `failed(message:)`).
  - `onPlaybackError` reports poll failures, including transient ones the player recovers from;
    `BunnyLiveStreamError.isPermanent` tells a dead end from a hiccup.
  - Live player appearance follows the library's player settings from the Bunny dashboard —
    accent color, font, UI language, control list, heatmap and compact controls.
- **Live broadcasting from the device camera** — `BunnyStreamCameraUploadView(liveStream:...)`
  publishes to an existing live stream's RTMP ingest, starting and stopping the stream server-side.
  - `BunnyBroadcastController` drives and observes the broadcast from outside the view:
    `startBroadcast()`, `stopBroadcast()`, `rotateCamera()`, `toggleMute()`, plus published
    `state`, `elapsedTime`, `isMuted`, `cameraPosition`, `primaryIngestLive`, `backupIngestLive`
    and an `onEvent` callback.
  - Primary/backup ingest failover with proactive reconnect, and ingest badges in the built-in UI.
  - `BroadcastQuality` encoder presets: `.sd480`, `.hd720`, `.fullHd1080`, `.fullHd1080p60`.
- **Live stream management** — `BunnyStreamAPI.liveStreams`, a `LiveStreamRepository` over the
  Manage Live Streams API speaking domain types rather than generated ones: list, get, create,
  update, delete, start, stop, regenerate stream key, fetch play data, ingest status, and
  thumbnails (set from URL, upload, list, delete).
  - Domain models: `BunnyLiveStream`, `BunnyLiveStreamStatus` (0–7), `BunnyLiveStreamList`,
    `BunnyLiveStreamPlayData`, `BunnyLiveStreamIngestStatus`, `BunnyLiveStreamThumbnail`,
    `BunnyRtmpOutput`, `BunnyImageFormat`, `BunnyLiveStreamCreateRequest`,
    `BunnyLiveStreamUpdateRequest`, `BunnyTimestamp`.
  - `BunnyLiveStreamError` — one error type for every repository method, carrying `kind`,
    `statusCode` and `message`, with `isPermanent` so poll loops can branch on it instead of
    matching status codes. Conforms to `LocalizedError`.
  - RTMP outputs (restreaming to third-party destinations) on create and update.
- **Picture in Picture** for on-demand and live playback, with a control-bar button and
  customizable `pictureInPicture` / `pictureInPictureActive` icons in `PlayerIcons`.
- **Client-side watermark** — `PlayerWatermark`, rendered over on-demand and live video.
- `headers` on `BunnyStreamPlayer`, applied to manifest and segment requests — lets a library with
  "Block direct URL file access" enabled play by supplying an allowed `Referer`.
- **Programmatic player control** — `BunnyStreamPlayerController`, an `@MainActor`
  `ObservableObject` that attaches to `BunnyStreamPlayer` and drives playback from outside the
  view: `play()`, `pause()`, `seek(to:)`, `setVolume(_:)`, `mute()`, `unmute()` and
  `setPlaybackRate(_:)`.
  - Published `snapshot` (`BunnyStreamPlaybackSnapshot`) exposes `state`
    (`BunnyStreamPlaybackState`), `position`, `duration`, `volume`, `isMuted`, `playbackRate`
    and `videoSize`, alongside callbacks `onReady`, `onStateChange`, `onProgress`,
    `onBufferingChange`, `onPlay`, `onPause`, `onEnd`, `onVolumeChange`,
    `onPlaybackRateChange`, `onVideoSizeChange` and `onError`.
  - Commands issued before the controller attaches are queued and applied in order once the
    video loads; `dispose()` detaches and ignores further commands.
  - `BunnyStreamPlayer` gains `controller:`, `autoPlay:` and `controlsEnabled:` init
    parameters — all optional and defaulting to previous behavior. Hiding the built-in
    controls enables headless/embedded use cases such as React Native bridging.
- `BunnyStreamLivePlayer` gains `controlsEnabled:` to hide native transport controls while
  preserving live video and state overlays.
- HTTP 403 handling in the player: geo-blocking, referrer protection and token failures all surface
  as a generic "Video is not available" with no retry, in all 31 supported languages. The cause is
  deliberately not distinguished for viewers.
- `SDKInfo` — the User-Agent sent on every SDK HTTP request: the platform's default User-Agent,
  then `bunny-stream-ios/<version> (<device type>)` (`mobile`, `tablet`, `tv` or `desktop`), with
  optional thread-safe integrator name/version configuration appended for wrapper diagnostics.
- Live-stream overlay strings (`LiveStream.strings`) across all 31 supported languages.
- Example App: live stream demo covering creation, scheduling, stream settings, broadcasting and
  playback.

### Changed

- `VideoPlayerConfigLoader.loadVideoThumbnail(libraryId:videoId:token:expires:)` gained an
  `accessKey:` parameter. It has a default value, so existing call sites keep compiling.
- On-demand playback no longer autoplays; the viewer starts it.

### Fixed

- Fix FairPlay license requests failing with HTTP 500 by sending the raw SPC with
  `Content-Type: application/octet-stream`.
- Fix FairPlay DRM endpoints — the deprecated license URL is replaced by
  `/FairPlay/{libraryId}/license`.
- Fix an endless spinner shown after a video upload completed.
- Fix thumbnail generation, and default thumbnail loading.
- Fix font customization parsing for dashboard-configured player fonts.
- Fix time zone handling in the scheduled-stream countdown.

## Release Notes Guidance

`[1.0.0]` stays marked `Unreleased` until the tag is cut; at that point its heading takes the
release date. After that, new work goes into a fresh `[Unreleased]` section above it.

When preparing a release, move relevant items from `[Unreleased]` into a new version section:

```markdown
## [1.1.0] - 2026-06-05

### Added

- Add ...

### Fixed

- Fix ...
```

For SDK users, call out:

- public API changes,
- migration steps,
- dependency upgrades that may affect apps,
- SwiftPM, Xcode, or minimum platform changes,
- playback, upload, background upload, camera, live streaming, AirPlay, or FairPlay behavior changes,
- security fixes.
