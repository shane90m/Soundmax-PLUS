import SwiftUI

/// Artwork, title, artist and the one status that is currently true.
struct NowPlayingView: View {
    @EnvironmentObject var router: GenreRouter
    @EnvironmentObject var eqModel: EQModel
    @EnvironmentObject var audioEngine: AudioEngine
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var loader = ArtworkLoader()

    private struct Status {
        var text: String
        var color: Color
        var symbol: String? = nil
        var pulsing = false
    }

    var body: some View {
        let status = currentStatus(FlowPalette(scheme))
        HStack(spacing: 13) {
            artwork
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(title)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .help(subtitle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)

            HStack(spacing: 6) {
                if status.pulsing {
                    PulseBars(moving: !reduceMotion)
                } else if let symbol = status.symbol {
                    Image(systemName: symbol)
                }
                Text(status.text)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundColor(status.color)
            .frame(maxWidth: 150, alignment: .trailing)
            .fixedSize(horizontal: true, vertical: false)
            .help(detail)
            .accessibilityElement(children: .combine)
        }
        .frame(minHeight: 49)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: router.track?.id)
    }

    private var title: String {
        guard let track = router.track, !track.title.isEmpty else { return "No track info" }
        return track.title
    }

    private var subtitle: String {
        guard let track = router.track else { return "System audio" }
        let parts = [track.artist, router.isMusic ? "Apple Music" : "Spotify", router.activity == .identifying ? "" : (router.activeCurve?.title ?? "")]
        let text = parts.filter { !$0.isEmpty }.joined(separator: " · ")
        return text.isEmpty ? "System audio" : text
    }

    /// The router's own wording, for anyone who wants the detail.
    private var detail: String {
        [router.status, router.adaptiveNote].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private var artwork: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9)
                .fill(FlowPalette(scheme).field)
            Image(systemName: "music.note")
                .font(.system(size: 18))
                .foregroundColor(.secondary)
            if let image = router.isMusic ? router.musicCover : loader.image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .id(ObjectIdentifier(image))
                    .transition(.opacity)
            }
        }
        .frame(width: 49, height: 49)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: loader.image.map(ObjectIdentifier.init))
        .onAppear { loadCover() }
        .onChange(of: router.track?.artworkURL) { _ in loadCover() }
        .onChange(of: router.track?.alternateURL) { _ in if loader.image == nil { loadCover() } }
        .accessibilityHidden(true)
    }
    private func loadCover() {
        let id = router.track?.id
        loader.load(router.track?.artworkURL, alternate:router.track?.alternateURL) { result in
            if id == router.track?.id { router.coverStatus = result }
        }
    }
    private func currentStatus(_ palette: FlowPalette) -> Status {
        let quiet = Color.secondary
        if let error = audioEngine.errorMessage {
            if error.hasPrefix("Waiting for output") { return Status(text: "Output unavailable", color: .red) }
            return Status(text: error, color: .red)
        }
        if !audioEngine.isRunning { return Status(text: "Processing stopped", color: quiet) }
        if !eqModel.isEnabled { return Status(text: "EQ off", color: quiet) }
        if audioEngine.waitingForAudio { return Status(text:"Waiting for audio",color:quiet) }
        if !router.enabled { return Status(text: "Manual EQ", color: quiet) }
        if router.adjustmentCleared {
            return Status(text: "Adjustment cleared", color: quiet, symbol: "arrow.uturn.backward")
        }
        if router.temporarilyAdjusted && router.activity != .identifying {
            return Status(text: "Temporarily adjusted", color: quiet, symbol: "slider.vertical.3")
        }
        if router.independent {
            if router.track == nil {return Status(text:"System audio",color:quiet)}
            if !router.adaptiveEnabled {return Status(text:"Learning off",color:quiet)}
            if router.activity == .fineTuning {return Status(text:"Recording analysed",color:palette.success)}
        }
        switch router.activity {
        case .identifying:
            return Status(text: "Identifying track…", color: palette.accent, pulsing: true)
        case .matching:
            return Status(text: "Matching EQ…", color: palette.accent, pulsing: true)
        case .learning:
            return Status(text: "Learning this track…", color: palette.accent, pulsing: true)
        case .fineTuning:
            return Status(text: "Fine-tuning EQ…", color: palette.accent, pulsing: true)
        case .remembered:
            return Status(text: "Remembered this track", color: palette.success, symbol: "checkmark")
        case .curveApplied:
            return Status(text: "\(router.activeCurve?.title ?? "Normal") EQ applied", color: palette.accent)
        case .systemAudio:
            return Status(text: "Adapting system audio", color: palette.accent)
        case .none:
            return Status(text: "Waiting for playback", color: quiet)
        }
    }
}

private struct PulseBars: View {
    let moving: Bool
    private let rest: [CGFloat] = [6, 13, 9, 5]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.12)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2) {
                ForEach(0..<4, id: \.self) { i in
                    Capsule()
                        .frame(width: 2, height: moving ? 3 + 10 * abs(CGFloat(sin(time * 3 + Double(i) * 1.7))) : rest[i])
                }
            }
            .frame(height: 15)
        }
        .accessibilityHidden(true)
    }
}
