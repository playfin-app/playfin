import SwiftUI

/// Ratings row (user rating, critics), shared by the movie and series detail pages.
struct DetailRatingsRow: View {
    let movie: Movie

    var body: some View {
        HStack(spacing: 18) {
            // Community rating (a single one: the server does not state its source)
            if let score = movie.communityRating, score > 0 {
                HStack(spacing: 4) {
                    Image(systemName: "star.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.Colors.rating)
                    Text(String(format: "%.1f", score))
                        .font(.caption.bold())
                        .foregroundStyle(Theme.Colors.textPrimary)
                    Text("/10")
                        .font(.caption2)
                        .foregroundStyle(Theme.Colors.textTertiary)
                }
            }

            // Rotten Tomatoes (Critics 🍅) only if provided by the server
            if let critic = movie.criticRating, critic > 0 {
                HStack(spacing: 8) {
                    Text("ROTTEN TOMATOES")
                        .font(.caption.bold())
                        .foregroundStyle(Theme.Colors.textSecondary)

                    HStack(spacing: 3) {
                        Text("🍅")
                        Text("\(Int(critic))%")
                            .font(.caption.bold())
                            .foregroundStyle(Theme.Colors.textPrimary)
                    }
                }
            }
        }
    }
}

/// Bottom of a page, built just after the page has opened: the opening only has the top to build, and stays smooth.
struct AfterPageChange<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var isShown = false

    var body: some View {
        if isShown {
            content.transition(.opacity)
        } else {
            Color.clear.frame(height: 1).task {
                guard (try? await Task.sleep(for: .milliseconds(320))) != nil else { return }
                withAnimation(Theme.Motion.fade) { isShown = true }
            }
        }
    }
}

/// "Cast & Crew" section (round avatars), shared by the detail pages. A person opens their page.
/// A `Shelf` like every other row of the app: arrows when it overflows, mouse wheel scrolls sideways.
struct CastCrewSection: View {
    let movie: Movie

    var body: some View {
        if !movie.starringActors.isEmpty {
            Shelf(title: tr("Cast & Crew"), titleColor: Theme.Colors.textPrimary, isLazy: true) {
                ForEach(movie.starringActors, id: \.castId) { person in
                    CastAvatar(person: person)
                }
            }
            // The page's margin is given back to the row: it scrolls from edge to edge, like the episodes.
            .padding(.horizontal, -Theme.Spacing.screenMargin)
            .padding(.top, 10)
        }
    }
}

/// A round avatar with the name and the role; a click shows everything the person appears in.
private struct CastAvatar: View {
    @Environment(AppModel.self) private var model
    let person: Person

    var body: some View {
        RouteLink(value: Route.person(id: person.id ?? "", name: person.name)) {
            PersonAvatar(name: person.name, role: person.role, url: person.id.flatMap { model.personImageURL($0, height: 240) })
        }
        .buttonStyle(CardButtonStyle())
        .disabled(person.id == nil)
        .help("See everything \(person.name) appears in")
    }
}

/// Someone's picture, name and role.
struct PersonAvatar: View {
    let name: String
    let role: String?
    let url: URL?

    var body: some View {
        VStack(spacing: 8) {
            AsyncArtwork(url: url, contentMode: .fill) {
                Circle()
                    .fill(Theme.Colors.surface)
                    .overlay(Image(systemName: "person.fill").font(.title2).foregroundStyle(Theme.Colors.textTertiary))
            }
            .frame(width: 100, height: 100)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(Theme.Colors.hairline, lineWidth: 0.8))

            VStack(spacing: 3) {
                Text(name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(1)
                if let role, !role.isEmpty {
                    Text(role)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .lineLimit(1)
                }
            }
            .frame(width: 124)
        }
        .contentShape(Rectangle())
    }
}

/// Small round button of the detail pages (watched / unwatched, restart…).
struct DetailCircleButton: View {
    let systemName: String
    var tint: Color = Theme.Colors.textPrimary
    /// Short word under the circle ("Audio", "Download"…): what the icon does, without hovering it.
    var caption: String?
    let help: String
    let action: () -> Void

    static let diameter: CGFloat = 42

    var body: some View {
        let isCustomTint = tint != Theme.Colors.textPrimary && tint != .white
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: systemName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint == .white ? Theme.Colors.textPrimary : tint)
                    .frame(width: Self.diameter, height: Self.diameter)
                    .background(
                        CinemaGlassCircle(
                            tint: isCustomTint ? tint.opacity(0.24) : nil,
                            borderOpacity: isCustomTint ? 0.55 : 0.30,
                            shadowRadius: 8
                        )
                    )
                if let caption {
                    Text(caption)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
        .help(help)
        .accessibilityLabel(help)
        // Lined up by the centre of the circle (not of circle + word): level with the Play button.
        .alignmentGuide(VerticalAlignment.center) { _ in Self.diameter / 2 }
    }
}

extension Person {
    /// Stable identifier for SwiftUI: two actors can have the same name.
    var castId: String { id ?? "\(name)|\(role ?? "")" }
}

/// Background of the detail pages (movie, series): full-bleed background image, vertical gradient to the app background and
/// horizontal gradient that darkens the left so the text stays readable on any image.
struct DetailBackdrop: View {
    @Environment(AppModel.self) private var model
    let item: Movie

    var body: some View { BackdropPicture(url: model.imageURL(item, .backdrop, height: 1080), blurHash: item.backdropBlurHash) }
}

/// The picture itself, also for a title that the library does not have.
struct BackdropPicture: View {
    @Environment(\.colorScheme) private var colorScheme
    let url: URL?
    let blurHash: String?

    var body: some View {
        ZStack(alignment: .top) {
            Theme.Colors.background
            AsyncArtwork(
                url: url,
                blurHash: blurHash,
                targetBlurHashSize: CGSize(width: 64, height: 36),
                contentMode: .fill
            ) {
                Theme.Colors.background
            }
            .frame(maxWidth: .infinity)
            .clipped()
            .overlay(alignment: .top) {
                if colorScheme == .dark {
                    LinearGradient(
                        colors: [Color.black.opacity(0.32), .clear],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: 100)
                }
            }
            .overlay {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: Theme.Colors.background.opacity(0.28), location: 0.38),
                        .init(color: Theme.Colors.background.opacity(0.84), location: 0.72),
                        .init(color: Theme.Colors.background, location: 1.0)
                    ],
                    startPoint: .top, endPoint: .bottom
                )
            }
            .overlay {
                LinearGradient(
                    stops: [
                        .init(color: Theme.Colors.background.opacity(0.9), location: 0.0),
                        .init(color: Theme.Colors.background.opacity(0.55), location: 0.4),
                        .init(color: .clear, location: 0.75)
                    ],
                    startPoint: .leading, endPoint: .trailing
                )
            }
            .allowsHitTesting(false)
        }
        .ignoresSafeArea()
    }
}

/// Summary limited to a few lines, with "Read more" when it does not fit (the rest of the page stays visible).
struct ExpandableOverview: View {
    let text: String
    var lineLimit = 4
    var maxWidth: CGFloat = 720
    @State private var isExpanded = false
    /// The whole text is taller than the allowed lines (measured: a character count missed short texts
    /// cut by a narrow column, and offered "Read more" on long ones that fit).
    @State private var isTruncated = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            styled(Text(text))
                .lineLimit(isExpanded ? nil : lineLimit)
                .frame(maxWidth: maxWidth, alignment: .leading)
                .background { if !isExpanded { truncationProbe } }
            if isTruncated || isExpanded {
                Button(isExpanded ? "Show less" : "Read more") {
                    withAnimation(Theme.Motion.standard) { isExpanded.toggle() }
                }
                .buttonStyle(.plain)
                .font(.callout.weight(.semibold))
                .foregroundStyle(Theme.Colors.textPrimary)
            }
        }
    }

    private func styled(_ text: Text) -> some View {
        text
            .font(.body)
            .lineSpacing(4)
            .foregroundStyle(Theme.Colors.textPrimary.opacity(0.9))
    }

    /// Invisible copy of the whole text at the same width: taller than the shown one = cut.
    private var truncationProbe: some View {
        GeometryReader { shown in
            styled(Text(text))
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: shown.size.width, alignment: .leading)
                .hidden()
                .background(GeometryReader { full in
                    let truncated = full.size.height > shown.size.height + 1
                    Color.clear.onChange(of: truncated, initial: true) { _, value in isTruncated = value }
                })
        }
    }
}

/// Thin-bordered pill ("1080p FHD", "Direct play"…) of the Movie · Genre · Rating row.
struct FormatBadge: View {
    let text: String
    var tint: Color = Theme.Colors.textPrimary
    var help: String?

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(tint.opacity(0.88))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4).fill(tint.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(tint.opacity(0.24), lineWidth: 0.8))
            .help(help ?? "")
    }
}

/// Line under the summary, as on Plex: "Mar 27, 2008 · 1 hr 26 min · Direct play".
/// "Direct play" (or the reason it is not possible) appears once the file of `fileItemId` is known.
struct DetailInfoLine: View {
    @Environment(AppModel.self) private var model
    let parts: [String]
    let fileItemId: String?
    @State private var info: MediaInfo?

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                if index > 0 { separator }
                Text(part)
            }
            if let info {
                let support = playbackSupport(info: info)
                if !parts.isEmpty { separator }
                if support.directPlay {
                    Text("Direct play").help("The file plays as it is, without conversion by the server.")
                } else {
                    Text("Conversion needed")
                        .foregroundStyle(Theme.Colors.error)
                        .help(MediaInfoText.notes(support).joined(separator: "\n"))
                }
                // Picture and sound of the file, as on the box: "Dolby Vision", "Dolby Atmos · 7.1".
                if let quality = MediaInfoText.quality(info) {
                    FormatBadge(text: quality, help: info.videoBitDepth.map { tr("\($0)-bit colour") })
                }
                if let audio = MediaInfoText.mainAudio(info) {
                    FormatBadge(text: audio)
                }
                // Something to know (Dolby Vision profile 5, AV1…) even when the file plays directly.
                if support.directPlay, !support.notes.isEmpty {
                    Image(systemName: "info.circle")
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .help(MediaInfoText.notes(support).joined(separator: "\n"))
                        .accessibilityLabel(MediaInfoText.notes(support).joined(separator: ". "))
                }
            }
        }
        .font(.callout)
        .foregroundStyle(Theme.Colors.textSecondary)
        .lineLimit(1)
        .task(id: fileItemId) {
            info = nil
            guard let fileItemId else { return }
            info = await model.mediaInfo(for: fileItemId)
        }
    }

    private var separator: some View { Text("·").foregroundStyle(Theme.Colors.textTertiary) }
}

/// "Directed by … / Starring …", right-aligned at the right edge of the page, level with the buttons.
struct DetailCredits: View {
    let item: Movie

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if let directors = item.directorsText {
                CreditLine(title: tr("Directed by"), names: directors)
            } else if let actors = item.starringText {
                CreditLine(title: tr("Starring"), names: actors, lineLimit: 2)
            }
        }
        .frame(maxWidth: 320, alignment: .trailing)
    }
}

/// "Directed by", and who did.
struct CreditLine: View {
    let title: String
    let names: String
    var lineLimit = 1

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.Colors.textTertiary)
            Text(names)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Theme.Colors.textPrimary)
                .lineLimit(lineLimit)
        }
        .multilineTextAlignment(.trailing)
    }
}

/// Above the title, so that the picture behind it can be seen: the same place for a film, a series and an episode.
struct DetailTopSpace: View {
    static func height(in page: CGFloat) -> CGFloat { max(90, page * 0.33) + 24 }

    var body: some View {
        Color.clear.frame(height: 1).containerRelativeFrame(.vertical) { height, _ in Self.height(in: height) }
    }
}

/// Tracks chosen on the detail page before starting playback. Nothing chosen: the player chooses by itself.
struct DetailTrackSelection: Equatable {
    var audioId: Int?
    var subtitleId: Int?
    var subtitlesOff = false
    private var preference = TrackPreference()

    /// What the player must apply; `nil` if nothing was chosen.
    var forPlayback: TrackPreference? {
        audioId != nil || subtitleId != nil || subtitlesOff ? preference : nil
    }

    mutating func chooseAudio(_ track: TrackItem) {
        audioId = track.id
        preference.audioLanguage = TrackGrouping.languageCode(track.language)
        preference.audioKind = TrackGrouping.kind(of: track).rawValue
    }

    mutating func chooseSubtitle(_ track: TrackItem) {
        subtitleId = track.id
        subtitlesOff = false
        preference.subtitleLanguage = TrackGrouping.languageCode(track.language)
        preference.subtitleKind = TrackGrouping.kind(of: track).rawValue
        preference.subtitleTitle = track.title
        preference.subtitlesOff = false
    }

    mutating func disableSubtitles() {
        subtitleId = nil
        subtitlesOff = true
        preference.subtitleLanguage = nil
        preference.subtitleKind = nil
        preference.subtitleTitle = nil
        preference.subtitlesOff = true
    }
}

/// Two round buttons, Audio and Subtitles, next to the play button: they open the same window as the player.
/// Always present (greyed out until the file is known) so that the other buttons do not move.
struct DetailTrackButtons: View {
    @Environment(AppModel.self) private var model
    let itemId: String
    /// File chosen on the page: its tracks are not those of the others.
    var versionId: String?
    @Binding var selection: DetailTrackSelection
    @State private var info: MediaInfo?
    @State private var openKind: TrackMenu.Kind?
    @State private var search = SubtitleSearch()
    @State private var isSearching = false

    private var searchAccess: AppModel.SubtitleSearchAccess { model.subtitleSearchAccess(for: model.movie(id: itemId)) }

    var body: some View {
        HStack(spacing: 14) {
            DetailCircleButton(
                systemName: "waveform", tint: selection.audioId != nil ? Theme.Colors.accent : Theme.Colors.textPrimary,
                caption: tr("Audio"), help: tr("Audio track")
            ) { toggle(.audio) }
            .disabled(audioTracks.isEmpty)
            .popover(isPresented: isOpen(.audio), arrowEdge: .bottom) {
                TrackPopover(
                    kind: .audio, groups: groups(for: audioTracks, system: .audio), isActive: true,
                    onSelect: { id in
                        if let track = audioTracks.first(where: { $0.id == id }) { selection.chooseAudio(track) }
                        openKind = nil
                    },
                    onDisable: nil
                )
            }

            DetailCircleButton(
                systemName: selection.subtitleId != nil ? "captions.bubble.fill" : "captions.bubble",
                tint: selection.subtitleId != nil || selection.subtitlesOff ? Theme.Colors.accent : Theme.Colors.textPrimary,
                caption: tr("Subtitles"), help: tr("Subtitles")
            ) { toggle(.subtitles) }
            .disabled(subtitleTracks.isEmpty && searchAccess == .unavailable)
            .popover(isPresented: isOpen(.subtitles), arrowEdge: .bottom) {
                VStack(spacing: 0) {
                    TrackPopover(
                        kind: .subtitles, groups: groups(for: subtitleTracks, system: .subtitles),
                        isActive: !selection.subtitlesOff,
                        onSelect: { id in
                            if let track = subtitleTracks.first(where: { $0.id == id }) { selection.chooseSubtitle(track) }
                            openKind = nil
                        },
                        onDisable: {
                            selection.disableSubtitles()
                            openKind = nil
                        }
                    )
                    FindSubtitlesButton(access: searchAccess) {
                        openKind = nil
                        isSearching = true
                    }
                }
            }
        }
        .sheet(isPresented: $isSearching) {
            let preferred = preferredLanguages(.subtitles)
            SubtitleSearchSheet(
                target: SubtitleTarget(itemId: itemId, versionId: playedVersion), preferredLanguages: preferred,
                language: search.language ?? preferred.first ?? "en", search: search, onClose: { isSearching = false },
                onAdded: { added in Task { await choose(added) } }
            )
        }
        // A stack is lined up by its middle: by the circles here (not circles + words), like a single button.
        .alignmentGuide(VerticalAlignment.center) { _ in DetailCircleButton.diameter / 2 }
        .task(id: fileKey) { info = await model.mediaInfo(for: itemId, versionId: versionId) }
        // May subtitles be looked for? Asked again once the server is back.
        .task(id: model.isServerUnreachable) { await model.loadListRights() }
        // Another item (next episode…) or another file has other tracks: the previous choice no longer applies to it.
        .onChange(of: fileKey) { _, _ in
            selection = DetailTrackSelection()
            search = SubtitleSearch()
        }
    }

    /// The file that these tracks belong to: also the one downloaded, or remembered from the last time.
    private var playedVersion: String? { model.playedVersion(of: itemId, chosen: versionId) }
    private var fileKey: [String] { [itemId, playedVersion ?? ""] }

    /// Those just added are the ones wanted: the file is described again, then they are chosen for the next playback.
    private func choose(_ added: ExternalSubtitle) async {
        let file = fileKey
        let described = await model.mediaInfo(for: itemId, versionId: versionId)
        guard file == fileKey, let described else { return }
        info = described
        let language = TrackGrouping.languageCode(added.language)
        guard let track = subtitleTracks.last(where: { $0.isExternal && TrackGrouping.languageCode($0.language) == language }) else { return }
        selection.chooseSubtitle(track)
    }

    private func toggle(_ kind: TrackMenu.Kind) { openKind = openKind == kind ? nil : kind }

    private func isOpen(_ kind: TrackMenu.Kind) -> Binding<Bool> {
        Binding(get: { openKind == kind }, set: { if !$0, openKind == kind { openKind = nil } })
    }

    /// The tracks of the file, numbered as in the player (1, 2, 3… per kind of track).
    private var audioTracks: [TrackItem] { tracks(info?.audio ?? [], type: "audio", selectedId: selection.audioId) }
    private var subtitleTracks: [TrackItem] { tracks(info?.subtitles ?? [], type: "sub", selectedId: selection.subtitleId) }

    private func tracks(_ streams: [StreamInfo], type: String, selectedId: Int?) -> [TrackItem] {
        streams.enumerated().map { index, stream in
            TrackItem(
                id: index + 1, type: type, title: stream.title ?? "", language: stream.language,
                isSelected: index + 1 == selectedId, codec: stream.codec, channels: stream.channels.map { Int($0) },
                isDefault: stream.isDefault, isExternal: stream.isExternal
            )
        }
    }

    private func groups(for tracks: [TrackItem], system kind: TrackMenu.Kind) -> [LanguageGroup] {
        TrackGrouping.groups(tracks, preferred: preferredLanguages(kind))
    }

    private func preferredLanguages(_ kind: TrackMenu.Kind) -> [String] {
        let setting = kind == .audio ? model.settings.values.audioLanguage : model.settings.values.subtitleLanguage
        return TrackGrouping.preferredLanguages(setting: setting, system: PlayerOptions.systemLanguageCodes())
    }
}

/// "About" section (between the episodes and the cast): information, file and languages.
/// `fileItemId`: the item whose file is read (for a series, the episode that will be played).
struct DetailAboutSection: View {
    @Environment(AppModel.self) private var model
    let item: Movie
    var fileItemId: String?
    /// File chosen on the page, for an item that has several.
    var versionId: String?
    @State private var info: MediaInfo?
    /// Collapsed at first: a click on the title (or the arrow) unfolds it.
    @State private var isExpanded = false

    var body: some View {
        let columns = [
            AboutColumn(title: tr("Information"), rows: informationRows),
            AboutColumn(title: tr("File"), rows: fileRows),
            AboutColumn(title: tr("Languages"), rows: languageRows)
        ].filter { !$0.rows.isEmpty }

        Group {
            if !columns.isEmpty {
                content(columns)
            } else {
                // An invisible point keeps the view alive: without it, `.task` would never start.
                Color.clear.frame(width: 0, height: 0)
            }
        }
        // Outside the `if`: the file must be read even when the other columns are empty.
        .task(id: [fileItemId, versionId]) {
            guard let fileItemId else { return }
            info = await model.mediaInfo(for: fileItemId, versionId: versionId)
        }
    }

    @ViewBuilder
    private func content(_ columns: [AboutColumn]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Divider().overlay(Theme.Colors.hairline)

            Button {
                withAnimation(Theme.Motion.standard) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text("About")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.Colors.textSecondary)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.Colors.textTertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("About")
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")

            if isExpanded {
                HStack(alignment: .top, spacing: 48) {
                    ForEach(columns, id: \.title) { column in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(column.title.uppercased())
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Theme.Colors.textTertiary)
                            ForEach(column.rows, id: \.label) { row in
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(row.label).font(.caption).foregroundStyle(Theme.Colors.textSecondary)
                                    Text(row.value).font(.subheadline).foregroundStyle(Theme.Colors.textPrimary).lineLimit(2)
                                }
                            }
                        }
                        .frame(width: 210, alignment: .leading)
                    }
                    Spacer(minLength: 0)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.top, 8)
    }

    private struct AboutRow { let label: String; let value: String }
    private struct AboutColumn { let title: String; let rows: [AboutRow] }

    private var informationRows: [AboutRow] {
        var rows: [AboutRow] = []
        if !item.formattedReleaseDate.isEmpty { rows.append(AboutRow(label: tr("Released"), value: item.formattedReleaseDate)) }
        if let duration = item.formattedDuration { rows.append(AboutRow(label: tr("Duration"), value: duration)) }
        if let rating = item.officialRating, !rating.isEmpty { rows.append(AboutRow(label: tr("Rating"), value: rating)) }
        if !item.genres.isEmpty { rows.append(AboutRow(label: tr("Genres"), value: item.genres.joined(separator: ", "))) }
        return rows
    }

    private var fileRows: [AboutRow] {
        guard let info else { return [] }
        var rows: [AboutRow] = []
        if let container = info.container, !container.isEmpty { rows.append(AboutRow(label: tr("Container"), value: container.uppercased())) }
        let video = [
            info.videoCodec?.uppercased(),
            formatResolutionTier(width: info.width.map { Int($0) }, height: info.height.map { Int($0) }),
            MediaInfoText.quality(info)
        ].compactMap { $0 }.filter { !$0.isEmpty }
        if !video.isEmpty { rows.append(AboutRow(label: tr("Video"), value: video.joined(separator: " · "))) }
        if let sound = MediaInfoText.audioFormats(info) { rows.append(AboutRow(label: tr("Sound"), value: sound)) }
        return rows
    }

    private var languageRows: [AboutRow] {
        guard let info else { return [] }
        var rows: [AboutRow] = []
        if let audio = MediaInfoText.languages(info.audio) { rows.append(AboutRow(label: tr("Audio"), value: audio)) }
        if let subtitles = MediaInfoText.languages(info.subtitles) { rows.append(AboutRow(label: tr("Subtitles"), value: subtitles)) }
        return rows
    }
}

/// Texts taken from a file description (pure functions, tested).
enum MediaInfoText {
    /// "French, English, German (+2)": distinct languages, in the file's order, named in English.
    static func languages(_ streams: [StreamInfo], locale: Locale = TrackGrouping.interfaceLocale, limit: Int = 4) -> String? {
        var names: [String] = []
        for stream in streams {
            let name = TrackGrouping.name(forLanguage: TrackGrouping.languageCode(stream.language), locale: locale)
            if !names.contains(name) { names.append(name) }
        }
        guard !names.isEmpty else { return nil }
        let shown = names.prefix(limit).joined(separator: ", ")
        return names.count > limit ? "\(shown) (+\(names.count - limit))" : shown
    }

    /// "HDR10", "HDR10+", "Dolby Vision", "HLG" (the resolution is already shown by the 4K / 1080p badge).
    static func quality(_ info: MediaInfo) -> String? {
        videoRangeLabel(info: info)
    }

    /// The track played by default (otherwise the first one): its format and channels, "Dolby Atmos · 7.1".
    static func mainAudio(_ info: MediaInfo) -> String? {
        guard let track = info.audio.first(where: \.isDefault) ?? info.audio.first else { return nil }
        return audio(track)
    }

    /// "Dolby Atmos · 7.1", "AAC · Stereo".
    static func audio(_ track: StreamInfo) -> String {
        [audioFormatLabel(stream: track), audioChannelsLabel(stream: track).map(channels)].compactMap { $0 }.joined(separator: " · ")
    }

    /// "Stereo", "Mono" and "4 ch" are words of the core: "5.1" is the same in every language.
    private static func channels(_ label: String) -> String {
        switch label {
        case "Stereo": tr("Stereo")
        case "Mono": tr("Mono")
        default: label.hasSuffix(" ch") ? Int(label.dropLast(3)).map { tr("\($0) channels") } ?? label : label
        }
    }

    /// What to know about how the file will play.
    static func notes(_ support: PlaybackSupport) -> [String] {
        support.notes.map { note in
            switch note {
            case .unknownVideo(let codec): tr("Unsupported video codec: \(codec)")
            case .noPlayableSound: tr("No playable audio track")
            case .unknownSubtitles(1): tr("1 subtitle track in an unsupported format")
            case .unknownSubtitles(let count): tr("\(count) subtitle tracks in an unsupported format")
            case .av1: tr("AV1: hardware decoding only on M3 chips and newer")
            case .dolbyVisionOnly: tr("Dolby Vision profile 5 (no HDR10 base): the colours may look wrong with this player")
            case .dolbyVisionBase: tr("Dolby Vision: played as its HDR10 / HLG / SDR base")
            }
        }
    }

    /// Every sound format of the file, without repeats: "Dolby Atmos · 7.1, AAC · Stereo".
    static func audioFormats(_ info: MediaInfo, limit: Int = 3) -> String? {
        var formats: [String] = []
        for track in info.audio where !formats.contains(audio(track)) { formats.append(audio(track)) }
        guard !formats.isEmpty else { return nil }
        let shown = formats.prefix(limit).joined(separator: ", ")
        return formats.count > limit ? "\(shown) (+\(formats.count - limit))" : shown
    }
}
