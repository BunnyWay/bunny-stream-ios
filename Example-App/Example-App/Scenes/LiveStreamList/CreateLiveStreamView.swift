import BunnyStreamAPI
import BunnyStreamPlayer
import PhotosUI
import SwiftUI
import UIKit

struct CreateLiveStreamView: View {
    let viewModel: LiveStreamListViewModel
    /// When set, the form edits this existing stream (PATCH, only the changed fields) instead of
    /// creating a new one.
    let editingStream: BunnyLiveStream?
    let onCreated: () async -> Void

    @State private var name: String = ""
    @State private var streamDescription: String = ""
    @State private var scheduleEnabled = false
    @State private var scheduledDate = Date().addingTimeInterval(3600)
    @State private var scheduledTimeZone: TimeZone = .current
    @State private var isPickingTimeZone = false
    @State private var enableCountdown = false
    @State private var endEnabled = false
    @State private var scheduledEndDate = Date().addingTimeInterval(2 * 3600)
    @State private var isChannel = false
    @State private var autoStart = false
    @State private var dvrEnabled = false
    @State private var dvrWindowSeconds = 3600
    @State private var recordVod = false
    @State private var isPublic = true
    @State private var trailerEnabled = false
    @State private var trailerVideoId = ""
    @State private var isPickingTrailer = false
    @State private var rtmpOutputs: [RTMPOutputEntry] = []
    @State private var thumbnailEnabled = false
    @State private var thumbnailUrl = ""
    @State private var thumbnailImageData: Data?
    @State private var thumbnailPickerItem: PhotosPickerItem?
    @State private var existingThumbnailURL: URL?
    @State private var isPickingGeneratedThumbnail = false
    @State private var isCreating = false
    @State private var errorMessage: String?
    @Environment(\.dismiss) private var dismiss

    private var isEditing: Bool { editingStream != nil }

    /// Scheduling only applies to streams that haven't started or ended yet.
    private var canSchedule: Bool {
        guard let stream = editingStream else { return true }
        return stream.status == .created || stream.status == .scheduled
    }

    /// Whether the stream has ever gone past "created/scheduled". The API refuses a type change
    /// from then on (and while an encoder is connected, which `.preview` covers).
    private var hasStarted: Bool {
        guard let stream = editingStream else { return false }
        if stream.startedAt != nil { return true }
        return ![.created, .scheduled, .unknown].contains(stream.status)
    }

    private var isEnded: Bool {
        guard let stream = editingStream else { return false }
        return stream.status == .ended || stream.status == .vodProcessing
    }

    /// The type is locked once the stream has started.
    private var canEditType: Bool { !hasStarted }

    /// Auto-start can't change while the stream runs, and is moot once it ended.
    private var canEditAutoStart: Bool { editingStream?.status != .running && !isEnded }

    /// The end time can be moved or removed until the stream has ended, also while it runs.
    private var canEditEnd: Bool { !isEnded }

    init(
        viewModel: LiveStreamListViewModel,
        editingStream: BunnyLiveStream? = nil,
        onCreated: @escaping () async -> Void
    ) {
        self.viewModel = viewModel
        self.editingStream = editingStream
        self.onCreated = onCreated

        guard let stream = editingStream else { return }
        _name = State(initialValue: stream.title ?? "")
        _streamDescription = State(initialValue: stream.description ?? "")
        if let scheduled = stream.scheduledStartTime {
            _scheduleEnabled = State(initialValue: true)
            _scheduledDate = State(initialValue: scheduled)
        }
        _enableCountdown = State(initialValue: stream.enableCountdown)
        if let end = stream.scheduledEndTime {
            _endEnabled = State(initialValue: true)
            _scheduledEndDate = State(initialValue: end)
        }
        _isChannel = State(initialValue: stream.streamType == .channel)
        _autoStart = State(initialValue: stream.autoStartOnIngestDetected ?? false)
        _dvrEnabled = State(initialValue: stream.dvrEnabled)
        if stream.dvrWindowSeconds > 0 {
            _dvrWindowSeconds = State(initialValue: stream.dvrWindowSeconds)
        }
        _recordVod = State(initialValue: stream.recordVod)
        _isPublic = State(initialValue: stream.isPublic)
        if let trailerId = stream.preStreamTrailerVideoId, !trailerId.isEmpty {
            _trailerEnabled = State(initialValue: true)
            _trailerVideoId = State(initialValue: trailerId)
        }
        do {
            let entries = stream.rtmpOutputs.compactMap { output -> RTMPOutputEntry? in
                let url = output.endpoint ?? ""
                let key = output.streamKey ?? ""
                guard !url.isEmpty || !key.isEmpty else { return nil }
                return RTMPOutputEntry(url: url, key: key)
            }
            _rtmpOutputs = State(initialValue: entries)
        }
    }

    /// Downscales an image to a reasonable thumbnail size and re-encodes it as JPEG so uploads
    /// stay well under Bunny's ~5 MB thumbnail limit.
    private static func downscaledJPEG(from data: Data, maxDimension: CGFloat = 1920, quality: CGFloat = 0.8) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        let longest = max(image.size.width, image.size.height)
        let scale = longest > maxDimension ? maxDimension / longest : 1
        let newSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: newSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
        return resized.jpegData(compressionQuality: quality)
    }

    /// Parses Bunny's timestamps. Handles ISO 8601 with a timezone AND the timezone-less form
    /// Bunny returns for scheduledStartTime (e.g. "2026-07-01T08:20:00"). The naive form is
    /// interpreted in the device time zone so the DatePicker shows the same wall-clock value.
    private static func parseDate(_ value: String) -> Date? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: value) { return date }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: value) { return date }
        for format in ["yyyy-MM-dd'T'HH:mm:ss.SSSSSSS", "yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd'T'HH:mm:ss"] {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = .current
            df.dateFormat = format
            if let date = df.date(from: value) { return date }
        }
        return nil
    }

    private let dvrWindowOptions: [(label: String, seconds: Int)] = [
        ("30 min", 1800),
        ("1 hour", 3600),
        ("2 hours", 7200),
        ("4 hours", 14400),
        ("8 hours", 28800),
        ("12 hours", 43200),
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section("Stream name") {
                    TextField("e.g. My Live Stream", text: $name)
                        .autocorrectionDisabled()
                }

                Section("Description") {
                    TextField("Optional description", text: $streamDescription, axis: .vertical)
                        .lineLimit(2...4)
                }

                Section {
                    Toggle("24/7 channel", isOn: $isChannel.animation())
                        .disabled(!canEditType)
                    Toggle("Start when the encoder connects", isOn: $autoStart)
                        .disabled(!canEditAutoStart)
                } header: {
                    Text("Type")
                } footer: {
                    Text(typeFooter)
                }

                if canSchedule {
                  Section {
                    Toggle("Schedule start time", isOn: $scheduleEnabled.animation())
                    if scheduleEnabled {
                        DatePicker(
                            "Start time",
                            selection: $scheduledDate,
                            in: Date()...,
                            displayedComponents: [.date, .hourAndMinute]
                        )
                        timeZoneRow
                        Toggle("Show countdown in player", isOn: $enableCountdown)
                    }
                  } footer: {
                    Text(scheduleEnabled
                        ? "Stream will start at \(scheduledStartDescription). It will appear as \"Upcoming\" in the dashboard."
                        : "Stream will appear as \"Created\" — start it manually via RTMP.")
                  }
                }

                if canEditEnd {
                    Section {
                        Toggle("Schedule end time", isOn: $endEnabled.animation())
                        if endEnabled {
                            DatePicker(
                                "End time",
                                selection: $scheduledEndDate,
                                in: Date()...,
                                displayedComponents: [.date, .hourAndMinute]
                            )
                            if !(canSchedule && scheduleEnabled) {
                                timeZoneRow
                            }
                        }
                    } footer: {
                        Text(endFooter)
                    }
                }

                Section {
                    Toggle("Pre-stream trailer", isOn: $trailerEnabled.animation())
                    if trailerEnabled {
                        Button {
                            isPickingTrailer = true
                        } label: {
                            HStack {
                                Text(trailerVideoId.isEmpty ? "Select video…" : trailerVideoId)
                                    .foregroundStyle(trailerVideoId.isEmpty ? .secondary : .primary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Trailer")
                } footer: {
                    if trailerEnabled {
                        Text("A VOD from your library will loop until the stream starts.")
                    }
                }

                Section {
                    Toggle("Offline thumbnail", isOn: $thumbnailEnabled.animation())
                    if thumbnailEnabled {
                        PhotosPicker(selection: $thumbnailPickerItem, matching: .images) {
                            Label(
                                thumbnailImageData == nil ? "Choose from Photos" : "Change photo",
                                systemImage: "photo"
                            )
                        }
                        TextField("…or paste an image URL", text: $thumbnailUrl)
                            .textContentType(.URL)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                        if isEditing {
                            Button {
                                isPickingGeneratedThumbnail = true
                            } label: {
                                Label("Browse generated thumbnails", systemImage: "square.grid.2x2")
                            }
                        }
                        thumbnailPreview
                    }
                } header: {
                    Text("Thumbnail")
                } footer: {
                    if thumbnailEnabled {
                        Text("Shown in the player before the stream starts or if it encounters issues.")
                    }
                }

                if isEditing {
                    Section("Visibility") {
                        Toggle("Public", isOn: $isPublic)
                    }
                }

                Section {
                    Toggle("DVR (viewers can rewind)", isOn: $dvrEnabled)
                    if dvrEnabled {
                        Picker("DVR window", selection: $dvrWindowSeconds) {
                            ForEach(dvrWindowOptions, id: \.seconds) { option in
                                Text(option.label).tag(option.seconds)
                            }
                        }
                    }
                    Toggle("Save as VOD after stream ends", isOn: $recordVod)
                        .disabled(isChannel)
                } header: {
                    Text("Recording")
                } footer: {
                    if dvrEnabled {
                        Text("Viewers can rewind up to \(dvrWindowOptions.first(where: { $0.seconds == dvrWindowSeconds })?.label ?? "") during the live stream.")
                    } else if isChannel {
                        Text("A 24/7 channel can't be saved as a VOD.")
                    }
                }

                Section {
                    ForEach($rtmpOutputs) { $output in
                        VStack(alignment: .leading, spacing: 6) {
                            TextField("Stream URL (rtmp://…)", text: $output.url)
                                .textContentType(.URL)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                                .keyboardType(.URL)
                            TextField("Stream Key", text: $output.key)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                                .font(.system(.body, design: .monospaced))
                        }
                        .padding(.vertical, 2)
                    }
                    .onDelete { rtmpOutputs.remove(atOffsets: $0) }
                    if rtmpOutputs.count < 4 {
                        Button {
                            rtmpOutputs.append(RTMPOutputEntry())
                        } label: {
                            Label("Add RTMP output", systemImage: "plus.circle")
                        }
                    }
                } header: {
                    Text("RTMP outputs")
                } footer: {
                    Text("Forward this live stream to up to 4 external RTMP destinations (YouTube, Twitch, etc.). Swipe a row to remove it.\n\n⚠️ RTMP output writes aren't enabled on the Bunny API yet (preview) — saving with outputs set currently returns a server error (HTTP 500). Reading already-configured outputs works.")
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }
            }
            .sheet(isPresented: $isPickingTrailer) {
                TrailerPickerView(viewModel: viewModel, selectedId: $trailerVideoId)
            }
            .sheet(isPresented: $isPickingGeneratedThumbnail) {
                if let stream = editingStream {
                    LiveThumbnailPickerView(viewModel: viewModel, stream: stream) { url in
                        thumbnailUrl = url
                        thumbnailImageData = nil
                        thumbnailPickerItem = nil
                    }
                }
            }
            .sheet(isPresented: $isPickingTimeZone) {
                TimezonePickerView(selected: $scheduledTimeZone)
            }
            .onChange(of: isChannel) { channel in
                // The API refuses VOD recording for a 24/7 channel.
                if channel { recordVod = false }
            }
            .onChange(of: thumbnailPickerItem) { item in
                Task {
                    guard let data = try? await item?.loadTransferable(type: Data.self) else { return }
                    // Downscale + JPEG-encode: keeps the upload well under Bunny's ~5 MB thumbnail
                    // limit (full-res iPhone photos exceed it) and normalizes HEIC to JPEG.
                    if let jpeg = Self.downscaledJPEG(from: data) {
                        thumbnailImageData = jpeg
                        thumbnailEnabled = true
                    } else {
                        viewModel.actionError = "Couldn't read the selected image."
                    }
                }
            }
            .task {
                guard isEditing, let stream = editingStream else { return }
                if let url = stream.offlineThumbnailUrl {
                    existingThumbnailURL = url
                    thumbnailEnabled = true
                }
            }
            .navigationTitle(isEditing ? "Edit Live Stream" : "New Live Stream")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isCreating {
                        ProgressView()
                    } else {
                        Button(isEditing ? "Save" : "Create") { Task { await save() } }
                            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                            .bold()
                    }
                }
            }
        }
    }

    /// Reinterprets the wall-clock value the user picked (displayed in the device time zone)
    /// as belonging to the selected time zone, yielding the correct absolute instant.
    private func resolvedInSelectedTimeZone(_ date: Date) -> Date {
        var deviceCalendar = Calendar(identifier: .gregorian)
        deviceCalendar.timeZone = .current
        let comps = deviceCalendar.dateComponents(
            [.year, .month, .day, .hour, .minute], from: date
        )
        var targetCalendar = Calendar(identifier: .gregorian)
        targetCalendar.timeZone = scheduledTimeZone
        return targetCalendar.date(from: comps) ?? date
    }

    private var resolvedScheduledStartTime: Date { resolvedInSelectedTimeZone(scheduledDate) }

    private var resolvedScheduledEndTime: Date { resolvedInSelectedTimeZone(scheduledEndDate) }

    private func describeInSelectedTimeZone(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.timeZone = scheduledTimeZone
        return formatter.string(from: date)
    }

    private var scheduledStartDescription: String { describeInSelectedTimeZone(resolvedScheduledStartTime) }

    private var timeZoneRow: some View {
        Button {
            isPickingTimeZone = true
        } label: {
            HStack {
                Text("Time zone")
                    .foregroundStyle(.primary)
                Spacer()
                Text(scheduledTimeZone.identifier.replacingOccurrences(of: "_", with: " "))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var typeFooter: String {
        var lines: [String] = []
        lines.append(isChannel
            ? "24/7: no publishing time limit and no 12-hour limit on the schedule, but no VOD recording."
            : "Event: a one-off broadcast. With both a start and an end, it may span at most 12 hours.")
        if autoStart {
            lines.append("Goes live as soon as the encoder sends video, unless a scheduled start is still ahead.")
        }
        if isEditing, !canEditType {
            lines.append("The type can't change once the stream has started.")
        }
        if isEditing, editingStream?.status == .running {
            lines.append("While the stream runs only the name, description and end time can change.")
        }
        return lines.joined(separator: "\n")
    }

    private var endFooter: String {
        if endEnabled {
            return "The stream stops by itself at \(describeInSelectedTimeZone(resolvedScheduledEndTime))."
        }
        if editingStream?.scheduledEndTime != nil {
            return "Saving removes the scheduled end. A running stream keeps going."
        }
        return "No scheduled end: the stream runs until it's stopped."
    }

    @ViewBuilder
    private var thumbnailPreview: some View {
        if let data = thumbnailImageData, let uiImage = UIImage(data: data) {
            Image(uiImage: uiImage)
                .resizable()
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        } else if let url = previewURL {
            RefererAsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                case .failure:
                    Label("Couldn't load image", systemImage: "photo")
                        .foregroundStyle(.secondary)
                        .font(.subheadline)
                case .empty:
                    ProgressView()
                        .frame(maxWidth: .infinity)
                @unknown default:
                    EmptyView()
                }
            }
        }
    }

    /// The image URL to preview: a typed URL takes precedence, otherwise the stream's current thumbnail.
    private var previewURL: URL? {
        let trimmed = thumbnailUrl.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { return URL(string: trimmed) }
        return existingThumbnailURL
    }

    /// Maps the RTMP output rows to API models, dropping rows where both fields are empty.
    private func mappedRtmpOutputs() -> [BunnyRtmpOutput] {
        rtmpOutputs.compactMap { entry in
            let url = entry.url.trimmingCharacters(in: .whitespaces)
            let key = entry.key.trimmingCharacters(in: .whitespaces)
            guard !url.isEmpty || !key.isEmpty else { return nil }
            return BunnyRtmpOutput(endpoint: url, streamKey: key)
        }
    }

    private func save() async {
        isCreating = true
        errorMessage = nil
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        let trimmedDescription = streamDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let outputs = mappedRtmpOutputs()
        do {
            let streamId: String
            if let editingStream {
                let form = LiveStreamEditForm(
                    title: trimmedName,
                    description: trimmedDescription,
                    canSchedule: canSchedule,
                    scheduledStartTime: scheduleEnabled ? resolvedScheduledStartTime : nil,
                    enableCountdown: enableCountdown,
                    canEditEnd: canEditEnd,
                    scheduledEndTime: endEnabled ? resolvedScheduledEndTime : nil,
                    dvrEnabled: dvrEnabled,
                    dvrWindowSeconds: dvrWindowSeconds,
                    recordVod: recordVod,
                    isPublic: isPublic,
                    trailerVideoId: trailerEnabled && !trailerVideoId.isEmpty ? trailerVideoId : nil,
                    outputs: outputs,
                    canEditType: canEditType,
                    streamType: isChannel ? .channel : .event,
                    canEditAutoStart: canEditAutoStart,
                    autoStart: autoStart
                )
                _ = try await viewModel.update(stream: editingStream, patch: form.patch(from: editingStream))
                streamId = editingStream.id ?? ""
            } else {
                let created = try await viewModel.create(
                    name: trimmedName,
                    description: trimmedDescription,
                    scheduledStartTime: (canSchedule && scheduleEnabled) ? resolvedScheduledStartTime : nil,
                    scheduledEndTime: endEnabled ? resolvedScheduledEndTime : nil,
                    enableCountdown: canSchedule && scheduleEnabled && enableCountdown,
                    dvrEnabled: dvrEnabled,
                    dvrWindowSeconds: dvrEnabled ? dvrWindowSeconds : nil,
                    recordVod: recordVod,
                    trailerVideoId: trailerEnabled ? trailerVideoId : nil,
                    rtmpOutputs: outputs,
                    streamType: isChannel ? .channel : .event,
                    autoStartOnIngestDetected: autoStart
                )
                streamId = created.id ?? ""
            }
            // Thumbnail is set via a separate endpoint (needs the stream id) — best-effort so it
            // doesn't block or duplicate the save if it fails.
            if !streamId.isEmpty {
                await applyThumbnail(streamId: streamId)
            }
            await onCreated()
            dismiss()
        } catch {
            if !outputs.isEmpty {
                // Sending rtmpOutputs currently fails server-side (HTTP 500) — the write path is a
                // Bunny preview feature that isn't enabled yet. The request body itself is spec-valid.
                errorMessage = "Couldn't save. RTMP output writes aren't enabled on the Bunny API yet — remove the outputs and try again.\n(\(error.localizedDescription))"
            } else {
                errorMessage = error.localizedDescription
            }
            isCreating = false
        }
    }

    private func applyThumbnail(streamId: String) async {
        do {
            if thumbnailEnabled {
                if let data = thumbnailImageData {
                    try await viewModel.setThumbnail(streamId: streamId, jpegData: data)
                } else {
                    let trimmed = thumbnailUrl.trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty {
                        try await viewModel.setThumbnail(streamId: streamId, url: trimmed)
                    }
                }
            } else if isEditing, existingThumbnailURL != nil {
                // Thumbnail was turned off while editing — remove it.
                try await viewModel.deleteThumbnail(streamId: streamId)
            }
        } catch {
            viewModel.actionError = "Stream saved, but the thumbnail couldn't be updated: \(error.localizedDescription)"
        }
    }
}

/// A single editable RTMP output row (Stream URL + Stream Key).
private struct RTMPOutputEntry: Identifiable {
    let id = UUID()
    var url: String = ""
    var key: String = ""
}

/// What the edit form holds, turned into a patch of only what changed against the stream it was
/// opened with. Editing a running stream then doesn't resend fields the server locks while it runs,
/// and a value the user cleared is removed instead of being left as it was.
struct LiveStreamEditForm {
    var title: String
    var description: String
    var canSchedule: Bool
    var scheduledStartTime: Date?
    var enableCountdown: Bool
    var canEditEnd: Bool
    var scheduledEndTime: Date?
    var dvrEnabled: Bool
    var dvrWindowSeconds: Int
    var recordVod: Bool
    var isPublic: Bool
    var trailerVideoId: String?
    var outputs: [BunnyRtmpOutput]
    var canEditType: Bool
    var streamType: BunnyLiveStreamType
    var canEditAutoStart: Bool
    var autoStart: Bool

    func patch(from stream: BunnyLiveStream) -> BunnyLiveStreamPatch {
        var patch = BunnyLiveStreamPatch()
        if title != (stream.title ?? "") {
            patch.title = title
        }
        patch.description = Self.change(from: stream.description, to: description.isEmpty ? nil : description)
        if canSchedule {
            patch.scheduledStartTime = Self.change(from: stream.scheduledStartTime, to: scheduledStartTime)
            // Removing the start turns the countdown off on the server, which refuses an explicit
            // `enableCountdown` in the same patch.
            if scheduledStartTime != nil, enableCountdown != stream.enableCountdown {
                patch.enableCountdown = enableCountdown
            }
        }
        if canEditEnd {
            patch.scheduledEndTime = Self.change(from: stream.scheduledEndTime, to: scheduledEndTime)
        }
        if dvrEnabled != stream.dvrEnabled {
            patch.dvrEnabled = dvrEnabled
        }
        if dvrEnabled, dvrWindowSeconds != stream.dvrWindowSeconds {
            patch.dvrWindowSeconds = dvrWindowSeconds
        }
        if recordVod != stream.recordVod {
            patch.recordVod = recordVod
        }
        if isPublic != stream.isPublic {
            patch.isPublic = isPublic
        }
        let storedTrailer = stream.preStreamTrailerVideoId.flatMap { $0.isEmpty ? nil : $0 }
        patch.preStreamTrailerVideoId = Self.change(from: storedTrailer, to: trailerVideoId)
        if Self.normalized(outputs) != Self.normalized(stream.rtmpOutputs) {
            patch.rtmpOutputs = outputs.isEmpty ? .removed : .set(outputs)
        }
        if canEditType, streamType != stream.streamType {
            patch.streamType = streamType
        }
        if canEditAutoStart, autoStart != (stream.autoStartOnIngestDetected ?? false) {
            patch.autoStartOnIngestDetected = autoStart
        }
        return patch
    }

    private static func change(from stored: String?, to value: String?) -> BunnyLiveStreamPatch.Field<String> {
        switch (stored.flatMap { $0.isEmpty ? nil : $0 }, value) {
        case (nil, nil): return .unchanged
        case (.some, nil): return .removed
        case (let old, .some(let new)): return old == new ? .unchanged : .set(new)
        }
    }

    /// The pickers work to the minute, so a time within a minute of the stored one is unchanged.
    private static func change(from stored: Date?, to value: Date?) -> BunnyLiveStreamPatch.Field<Date> {
        switch (stored, value) {
        case (nil, nil): return .unchanged
        case (.some, nil): return .removed
        case (let old, .some(let new)):
            if let old, abs(old.timeIntervalSince(new)) < 60 { return .unchanged }
            return .set(new)
        }
    }

    private static func normalized(_ outputs: [BunnyRtmpOutput]) -> [[String]] {
        outputs
            .map { [$0.endpoint ?? "", $0.streamKey ?? ""] }
            .filter { $0 != ["", ""] }
    }
}
