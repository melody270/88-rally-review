import CryptoKit
import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

extension AnalysisRange {
    static let editingSpan: Double = 60

    // Work in displayed seconds so excluded stretches never take up editing space.
    func editingWindow(around playhead: Double, span: Double = AnalysisRange.editingSpan) -> AnalysisRange {
        guard span > 0, duration > span else { return self }
        let left = max(start, min(end - span, playhead - span / 2))
        return AnalysisRange(start: left, end: left + span)
    }
}

// A rally keeps its project ID when a split, insertion or removal changes its
// number. Rebuild only the shifted rows, including their labels and gap actions.
struct RallyListRow: Identifiable {
    struct ID: Hashable {
        let rallyID: UUID
        let number: Int
    }

    let rally: Rally
    let number: Int
    var id: ID { ID(rallyID: rally.id, number: number) }

    // Keys in available are the first rally of each actionable, adjacent pair.
    // A pointer only borrows the controls. It never selects a rally or changes playback.
    static func toolAnchor(in rows: [Self], available: Set<UUID>, selected: UUID?,
                           activeAfter: Int?, hovered: ID?) -> UUID? {
        guard !available.isEmpty else { return nil }
        if let hovered, available.contains(hovered.rallyID), rows.contains(where: { $0.id == hovered }) {
            return hovered.rallyID
        }
        if let activeAfter {
            return rows.first { $0.number == activeAfter && available.contains($0.rally.id) }?.rally.id
        }
        guard let selected, let index = rows.firstIndex(where: { $0.rally.id == selected }) else { return nil }
        if available.contains(selected) { return selected }
        guard index > 0, rows[index - 1].number + 1 == rows[index].number else { return nil }
        let previous = rows[index - 1].rally.id
        return available.contains(previous) ? previous : nil
    }

    static func neighbor(in clips: [Rally], selected: UUID?, previous: Bool) -> Rally? {
        guard let index = clips.firstIndex(where: { $0.id == selected }) else {
            return previous ? clips.last : clips.first
        }
        let target = index + (previous ? -1 : 1)
        return clips.indices.contains(target) ? clips[target] : nil
    }

    // Number the full game before filtering or sorting highlights.
    static func numbered(_ rallies: [Rally]) -> [Self] {
        rallies.enumerated().map { Self(rally: $0.element, number: $0.offset + 1) }
    }
}

// A list can span games while the timeline and editing tools still follow one game.
// Resolve service and local numbering before any column filter hides a point.
struct RallyListScope {
    let rows: [RallyListRow]
    let turns: [UUID: Scoreboard.ServiceTurn]

    init(board: Scoreboard, rallies: [Rally], gameIDs: Set<Double>?) {
        let groups = Dictionary(grouping: rallies) { board.gameID(at: $0.pointTime) }
        var localRows: [RallyListRow] = []
        var service: [UUID: Scoreboard.ServiceTurn] = [:]
        for game in board.games where gameIDs?.contains(game.id) ?? true {
            guard let clips = groups[game.id] else { continue }
            if gameIDs != nil { localRows += RallyListRow.numbered(clips) }
            service.merge(board.serviceTurns(in: clips)) { first, _ in first }
        }
        rows = gameIDs == nil ? RallyListRow.numbered(rallies) : localRows
        turns = service
    }
}

// Keep the list in the same player order as the two scoring buttons. The
// video strip may switch ends, and a filter may hide earlier scoring rallies.
struct RallyListScores {
    private let board: Scoreboard
    private let game: GameMark
    private let changes: [ScoreCue]

    init(board: Scoreboard, rallies: [Rally], game: GameMark) {
        self.board = board
        self.game = game
        let ids = Set(rallies.lazy.filter { !$0.excludedAsDuplicate && !board.isNonPoint($0) }.map(\.id))
        changes = board.confirmedGameScores(for: ids)
    }

    func points(before boundary: Double, in source: GameMark? = nil) -> GamePoints? {
        let game = source ?? self.game
        let end = board.games.first { $0.start > game.start }?.start ?? .infinity
        let total = changes.last { $0.time < min(boundary, end) }?.score ?? board.initialScore
        guard board.format.pointTarget != nil else { return GamePoints(left: total.left, right: total.right) }
        let local = board.segmentPoints(total, in: game, changes: changes)
        return local.left >= 0 && local.right >= 0 ? local : nil
    }

    func after(_ clip: Rally) -> GamePoints? {
        guard !clip.excludedAsDuplicate, !board.isNonPoint(clip),
              board.award(for: clip)?.automatic == false || board.hasManualPoint(in: clip) else { return nil }
        return points(before: clip.end, in: board.games.last { $0.start <= clip.pointTime })
    }
}

// Transient gesture state. Keep the unsnapped cursor separate so a slow drag
// can leave a nearby event, and a vertical movement never changes the time.
struct JunctionMotion {
    let origin: Double
    let limits: ClosedRange<Double>
    let scale: Double // points per second
    private var lastX: Double = 0
    private var raw: Double
    private(set) var time: Double
    private(set) var divisor = 1.0
    private(set) var event: TimelineEvent.Kind?

    init(origin: Double, limits: ClosedRange<Double>, scale: Double) {
        self.origin = origin
        self.limits = limits
        self.scale = scale
        raw = origin
        time = origin
    }

    mutating func drag(x: Double, down: Double, snap: Bool, events: [TimelineEvent]) {
        guard x.isFinite, down.isFinite, scale > 0 else { return }
        divisor = min(12, 1 + max(0, down - 8) / 20)
        guard x != lastX, lastX != 0 || abs(x) >= 3 else { return }
        if divisor > 1 && event != nil { raw = time }
        let delta = (x - lastX) / (scale * divisor)
        lastX = x
        raw = min(limits.upperBound, max(limits.lowerBound, raw + delta))
        event = nil
        time = raw
        guard snap, divisor == 1, abs(raw - origin) > 0.000001 else { return }
        var distance = min(0.10, 6 / scale)
        for candidate in events {
            let gap = abs(candidate.time - raw)
            guard gap <= distance, limits.contains(candidate.time),
                  candidate.status != .excluded, candidate.status != .uncertain else { continue }
            switch candidate.kind {
            case .strike, .bounce, .tableExit, .long, .net, .doubleBounce, .serve, .toss:
                distance = gap
                event = candidate.kind
                time = candidate.time
            default: continue
            }
        }
    }

    func stepped(_ frames: Int, by step: Double) -> Double {
        min(limits.upperBound, max(limits.lowerBound, origin + Double(frames) * step))
    }

    static func wheelDelta(horizontal: Double, vertical: Double, inverted: Bool) -> Double? {
        guard horizontal.isFinite, abs(horizontal) > abs(vertical) else { return nil }
        return inverted ? horizontal : -horizontal
    }
}

@MainActor
private final class SavePanelName: NSObject, NSOpenSavePanelDelegate {
    private let preferred: String
    private var suggested: String

    init(_ preferred: String) {
        self.preferred = preferred.replacingOccurrences(of: "/", with: "／")
        suggested = self.preferred
    }

    func offerName(for panel: NSSavePanel, in directory: URL?) {
        suggested = availableName(in: directory)
        panel.nameFieldStringValue = suggested
    }

    func panel(_ sender: Any, didChangeToDirectoryURL url: URL?) {
        guard let panel = sender as? NSSavePanel, matchesSuggestion(panel.nameFieldStringValue) else { return }
        offerName(for: panel, in: url)
    }

    func panel(_ sender: Any, userEnteredFilename filename: String, confirmed: Bool) -> String? {
        guard confirmed, let panel = sender as? NSSavePanel, matchesSuggestion(filename) else { return filename }
        let name = availableName(in: panel.directoryURL)
        return filename == suggested ? name : (name as NSString).deletingPathExtension
    }

    private func matchesSuggestion(_ filename: String) -> Bool {
        filename == suggested || filename == (suggested as NSString).deletingPathExtension
    }

    private func availableName(in directory: URL?) -> String {
        guard let directory else { return preferred }
        let path = preferred as NSString
        let stem = path.deletingPathExtension
        let suffix = path.pathExtension.isEmpty ? "" : "." + path.pathExtension
        var name = preferred
        var index = 2
        while FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) {
            name = "\(stem)-\(index)\(suffix)"
            index += 1
        }
        return name
    }
}

extension NSSavePanel {
    func begin(suggesting filename: String, completion: @escaping (NSApplication.ModalResponse) -> Void) {
        let naming = SavePanelName(filename)
        delegate = naming
        naming.offerName(for: self, in: directoryURL)
        begin { [naming] response in
            withExtendedLifetime(naming) { completion(response) }
        }
    }
}

enum EditorPane: String, Hashable, Codable {
    case scope, rallies, scoreboard, analysis, gameHighlights
}

enum ClipMode: String, Hashable, Codable {
    case highlights = "精彩球"
    case allRallies = "每个回合"
}

enum HighlightScope: String, CaseIterable {
    case all = "全部精彩球"
    case exceptional = "非常精彩"

    var label: String { self == .all ? "★ 全部精彩球" : "★★ 只导出非常精彩" }
}

enum ExportMode: Equatable {
    case combined, separate, original, highQualityBoard, analysisVideo
    case sourceRanges
    case highlights(HighlightScope, scoreboard: Bool, analysis: Bool)
    case share(scoreboard: Bool, analysis: Bool, game: Double? = nil)

    static let checkedShare = Self.share(scoreboard: true, analysis: true)

    var gameID: Double? {
        if case .share(_, _, let game) = self { return game }
        return nil
    }

    var includesAnalysis: Bool {
        if case .highlights(_, _, let analysis) = self { return analysis }
        if case .share(_, let analysis, _) = self { return analysis }
        return self == .analysisVideo
    }
}

struct ClipCropDraft: Identifiable, Equatable, Sendable {
    var id: UUID
    let source: URL
    let turns: Int
    var range: AnalysisRange
    var crop: FrameCrop
    var leveling = VideoLeveling()
    var caption: ClipCaption?
    var exportLimits: AnalysisRange?
    var clipSpeed: ClipSpeed = .normal
    var outputDuration: Double { range.duration / clipSpeed.rawValue }
}

struct HighlightLibraryClip: Identifiable {
    struct ID: Hashable {
        let source: URL
        let start: Double
        let end: Double
    }

    let clip: ClipCropDraft
    let project: String
    let recordedAt: Date?
    let mark: String

    var id: ID { ID(source: clip.source, start: clip.range.start, end: clip.range.end) }
    var timelineDate: Date { recordedAt?.addingTimeInterval(clip.range.start) ?? .distantFuture }
}

enum CroppedClipFormat: String, Sendable {
    case gif = "GIF"
    case mp4 = "MP4"
}

struct ScoreExportReview {
    let mode: ExportMode
    let clips: [Rally]
    let notice: String
}

struct ServeLibrarySample: Identifiable {
    let id: UUID
    let server: String
    let receiver: String
    let project: String
    let source: URL
    let start: Double
    let end: Double
    let turns: Int
    let note: ServeReceiveNote?
    let popupLoss: Bool
    let serverSource: String
    var serverSide: MatchSide? = nil
    var leveling = VideoLeveling()
}

struct ServeStudyWindow: Codable, Equatable {
    var range: AnalysisRange
    var crop: FrameCrop
}

struct ServeStudySettings: Codable, Equatable {
    static let maxClips = 4
    static let speeds: [Float] = [0.25, 0.5, 0.75, 1, 1.5, 2]
    var selected: [UUID] = []
    var windows: [UUID: ServeStudyWindow] = [:]
    var speed: Float = 1
}

struct ServeReviewGroup: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var rallies: [UUID]
}

struct ServeStudyClip: Identifiable {
    let sample: ServeLibrarySample
    let game: Int
    let number: Int
    let navigationStart: Double
    let crop: FrameCrop
    var id: UUID { sample.id }
    var span: AnalysisRange { AnalysisRange(start: sample.start, end: sample.end) }

    func draft(_ saved: ServeStudyWindow?) -> ClipCropDraft {
        let fallback = AnalysisRange(start: span.start, end: min(span.end, span.start + 6))
        let range = saved.map { AnalysisRange(start: max(span.start, $0.range.start), end: min(span.end, $0.range.end)) }
        let bounded = range.flatMap { $0.duration >= min(AnalysisRange.minimumLength, span.duration) ? $0 : nil }
        let crop = saved.map(\.crop).flatMap { FrameCrop.valid($0.rect) ? $0 : nil } ?? self.crop
        return ClipCropDraft(id: id, source: sample.source, turns: sample.turns, range: bounded ?? fallback,
                             crop: crop, leveling: sample.leveling)
    }
}

struct TechniqueMontageItem: Identifiable, Codable, Equatable {
    let id: UUID
    var range: AnalysisRange? = nil
    // Legacy entries use the rally ID directly. Copies always point to the
    // original rally, even when the user duplicates or removes another copy.
    var sourceID: UUID?
    var speed: ClipSpeed?
    var originalID: UUID { sourceID ?? id }
}

struct TechniqueMontageCandidate: Identifiable {
    let draft: ClipCropDraft
    let game: Int
    let number: Int
    let won: Bool?
    let technique: StrokeReview?
    var id: UUID { draft.id }
    var limits: AnalysisRange { draft.exportLimits ?? draft.range }

    func duplicate(_ item: TechniqueMontageItem, replay: Bool = false) -> TechniqueMontageItem {
        let clip = draft(for: item)
        let range = replay ? AnalysisRange(start: max(clip.range.start, clip.range.end - 3), end: clip.range.end) : clip.range
        return TechniqueMontageItem(id: UUID(), range: range, sourceID: id, speed: replay ? .half : clip.clipSpeed)
    }

    func split(_ item: TechniqueMontageItem, at time: Double) -> (TechniqueMontageItem, TechniqueMontageItem)? {
        let range = draft(for: item).range
        guard time - range.start >= AnalysisRange.minimumLength,
              range.end - time >= AnalysisRange.minimumLength else { return nil }
        var first = item
        var second = duplicate(item)
        first.range = AnalysisRange(start: range.start, end: time)
        second.range = AnalysisRange(start: time, end: range.end)
        return (first, second)
    }

    func draft(for item: TechniqueMontageItem) -> ClipCropDraft {
        var result = draft
        result.id = item.id
        result.clipSpeed = item.speed ?? draft.clipSpeed
        if let saved = item.range {
            let start = max(limits.start, saved.start), end = min(limits.end, saved.end)
            if end - start >= min(AnalysisRange.minimumLength, draft.range.duration) {
                result.range = AnalysisRange(start: start, end: end)
            }
        }
        return result
    }
}

enum CalibrationAction {
    case cutRallies, quickHighlights, supplementOpening, scorePoints, reviewRallies, reviewCoverage, indexFullHighlights, matchReview, timelineEvents
}

enum StudioPage: Int, CaseIterable, Codable {
    case importVideo = 1
    case selectRanges, cropFrame, markGames, editor
}

extension UTType {
    static let rallyProject = UTType(exportedAs: "local.rallystudio.project", conformingTo: .json)
}

struct GameAudit {
    static let longGapSeconds = 8.0

    // Deleting candidates is already a review decision. Never combine them
    // into a new long "missing rally" alert. Keep genuinely unexamined gaps.
    static func uncheckedParts(of gap: AnalysisRange, excluding dismissed: [AnalysisRange],
                               minimum: Double) -> [AnalysisRange] {
        var cursor = gap.start
        var parts: [AnalysisRange] = []
        func append(until end: Double) {
            let threshold = cursor == gap.start ? minimum : longGapSeconds
            if end - cursor >= threshold { parts.append(AnalysisRange(start: cursor, end: end)) }
        }
        for window in dismissed.sorted(by: { $0.start < $1.start }) where window.end > cursor && window.start < gap.end {
            append(until: window.start)
            cursor = max(cursor, window.end)
        }
        append(until: gap.end)
        return parts
    }

    static func canDiscardCandidate(_ clip: Rally, board: Scoreboard) -> Bool {
        !clip.keepsTimingOnAnalysis && !clip.excludedAsDuplicate && !board.isReviewed(clip) &&
            !board.hasManualPoint(in: clip) && clip.starRating == nil && clip.labelColor == nil &&
            clip.highlightReview == nil && clip.clipSpeed == nil && clip.framing == nil && clip.serverOverride == nil &&
            clip.serveReceiveNote == nil && clip.lossStage == nil
    }

    static func canGroup(_ first: Rally, _ next: Rally, board: Scoreboard) -> Bool {
        first.id != next.id && first.start < next.start && abs(next.start - first.end) <= 0.35 &&
            board.gameID(at: first.pointTime) == board.gameID(at: next.pointTime) &&
            canDiscardCandidate(first, board: board) && canDiscardCandidate(next, board: board) &&
            !board.hasManualPoint(from: first.start, to: next.end)
    }

    // Use the original flights, not just the count of crossing markers. A single
    // path can produce markers in both directions near the net.
    static func consolidate(_ cuts: [Rally], scopes: [AnalysisRange], events: [TimelineEvent],
                            flights: [EndingFlight], blocked: [AnalysisRange],
                            coordinated: [AnalysisRange] = [], reaches: [AnalysisRange] = [],
                            individual: [AnalysisRange] = []) -> [Rally] {
        guard !flights.isEmpty, !events.isEmpty else { return cuts }
        let paths = flights.sorted { $0.start < $1.start }
        let observations = events.filter { $0.status == .observed }.sorted { $0.time < $1.time }
        var result: [Rally] = []
        let ordered = cuts.sorted { $0.start < $1.start }
        for (index, original) in ordered.enumerated() {
            var clip = original
            guard !clip.keepsTimingOnAnalysis, !clip.excludedAsDuplicate, !clip.visualVerified,
                  var proof = clip.reconstruction, proof.serviceStartRepair == nil,
                  !blocked.contains(where: { $0.start < clip.end && clip.start < $0.end }),
                  let scope = scopes.first(where: { $0.start <= clip.start && clip.end <= $0.end }) else {
                result.append(clip)
                continue
            }
            let local = observations[observations.firstIndex(atOrAfter: clip.start, by: \.time)...]
                .prefix { $0.time < clip.end }
            let tracks = paths[paths.firstIndex(atOrAfter: clip.start - 1, by: \.start)...]
                .prefix { $0.start < clip.end }.filter { $0.end > clip.start }
            if clip.softAudioRecovery == true, clip.motionEnd != nil, clip.impulseCount == 0,
               clip.detectedImpacts.isEmpty, clip.lastImpact == nil, proof.qualification == nil,
               tracks.isEmpty, !local.isEmpty, local.allSatisfy({ [.toss, .strike, .activity, .pause].contains($0.kind) }),
               paths.first!.start < clip.start, paths.last!.end > clip.end {
                continue
            }
            let previous = index > 0 && ordered[index - 1].start >= scope.start ? ordered[index - 1] : nil
            let next = index + 1 < ordered.count && ordered[index + 1].end <= scope.end ? ordered[index + 1] : nil
            let returned = hasReturn(in: clip, flights: tracks)
            if !returned, isBetweenPoints(clip, proof: proof, previous: previous, next: next, local: local, tracks: tracks) {
                // Removing a handoff must not allow reaction padding to put it
                // back into the previous point. Weak trailing sound is not a cut.
                if proof.qualification != nil, let prior = result.last, prior.id == previous?.id,
                   !prior.keepsTimingOnAnalysis, !prior.visualVerified, !prior.excludedAsDuplicate,
                   prior.reconstruction?.reactionEndLimit == nil, prior.end <= clip.start,
                   !blocked.contains(where: { $0.start < prior.end && prior.start < $0.end }) {
                    result[result.count - 1].reconstruction?.reactionEndLimit = clip.start
                }
                continue
            }
            if let start = visualLeadIn(clip, proof: proof, local: local, tracks: tracks) {
                clip.start = start
                proof.cutNotes = (proof.cutNotes ?? []) + ["原检测起点早于交手，按球路和发球准备收紧入点。"]
            } else if returned, let start = earlierServe(clip, proof: proof, lower: previous?.end ?? scope.start,
                                                         observations: observations, paths: paths, blocked: blocked) {
                clip.start = start
                proof.cutNotes = (proof.cutNotes ?? []) + ["声音入点前已有球路过网，已补回发球准备。"]
            }
            clip.reconstruction = proof
            if proof.hasExchange == true, !returned, proof.qualification?.sources.first?.kind == .crossing,
               proof.endingReview == nil, proof.continuation == nil {
                proof.requiresReview = true
                proof.cutNotes = (proof.cutNotes ?? []) + ["过网方向有变化，但主桌轨迹未连成往返，请核对是否为递球。"]
                clip.reconstruction = proof
            }
            guard let head = result.last, var combined = head.reconstruction, scope.start <= head.start,
                  canJoin(head, clip, returned: returned, tracks: tracks, paths: paths,
                          observations: observations, blocked: blocked, coordinated: reaches.isEmpty ? [] : coordinated) else {
                result.append(clip)
                continue
            }
            // Joined cuts are deliberately excluded from the phase pass.
            // Check a long second half before joining so pickup time cannot
            // bypass the normal out-point check. The seam stays fixed.
            if clip.duration >= 7, !coordinated.isEmpty || !reaches.isEmpty,
               observations[observations.firstIndex(atOrAfter: clip.start - 0.35, by: \.time)...]
                    .prefix(while: { $0.time <= clip.start }).contains(where: { $0.kind == .net }),
               let checked = RallyPhaseReview.refine([clip], scopes: [.init(start: clip.start, end: clip.end)],
                    observations: observations, paths: paths, blocked: blocked, movement: coordinated + reaches).first,
               checked.start == clip.start, checked.end < clip.end, let revised = checked.reconstruction {
                clip = checked
                proof = revised
            }
            result.removeLast()
            var joined = head
            let detail = "相邻检测片段之间没有新发球，已接回同一段。请检查交界处。"
            let decision = RallyDecision(time: clip.start, title: "接回相邻片段", detail: detail)
            combined.joinedAt = clip.start
            combined.outcome = proof.outcome
            combined.last = proof.last
            combined.end = proof.end
            combined.requiresReview = true
            combined.hasExchange = combined.hasExchange == true || proof.hasExchange == true
            combined.nextService = proof.nextService
            combined.reactionEndLimit = proof.reactionEndLimit
            combined.decisions = (combined.decisions ?? []) + [decision] + (proof.decisions ?? [])
            combined.cutNotes = (combined.cutNotes ?? []) + [detail] + (proof.cutNotes ?? [])
            combined.proposedRange = AnalysisRange(start: head.start, end: clip.end)
            joined.reconstruction = combined
            joined.end = clip.end
            joined.motionEnd = clip.pointTime
            joined.reactionStart = clip.endWithoutReaction
            joined.detectedImpacts = Array(Set(head.detectedImpacts + clip.detectedImpacts)).sorted()
            joined.impulseCount = joined.detectedImpacts.count
            joined.lastImpact = joined.detectedImpacts.last
            result.append(joined)
        }
        guard !coordinated.isEmpty || !reaches.isEmpty else { return result }
        let checked = verifyMovement(result, original: cuts, scopes: scopes, observations: observations,
                                     paths: paths, blocked: blocked, coordinated: coordinated)
        let recovered = recoverExchanges(checked, original: cuts, scopes: scopes, observations: observations, paths: paths,
                                blocked: blocked, coordinated: coordinated, reaches: reaches)
        let refined = RallyPhaseReview.refine(recovered, scopes: scopes, observations: observations, paths: paths,
                                              blocked: blocked, movement: coordinated + reaches)
        return reviewBrokenTracks(refined, original: cuts, scopes: scopes, observations: observations,
                                  paths: paths, blocked: blocked, coordinated: coordinated, reaches: reaches,
                                  individual: individual)
    }

    // In a lunge or a run off camera both players stop moving together
    // before the action has settled. Require a strong movement ending at
    // the cut and one short, separate response. Never chain further motion.
    static func followThrough(after last: Double, before limit: Double, motion: [AnalysisRange]) -> Double? {
        guard motion.contains(where: { (0...0.6).contains(last - $0.end) }) else { return nil }
        return motion.first {
            (0.3...1.4).contains($0.start - last) && $0.duration >= 0.8 &&
                $0.end - last <= 3 && $0.end < limit
        }?.end
    }

    // Only the live part of a candidate can establish a return. In a crowded
    // view, a later reset can produce motion and even tracks in both directions.
    static func lacksReturnEvidence(_ proof: RallyExplanation, events: [TimelineEvent],
                                    flights: [EndingFlight], motion: [AnalysisRange]) -> Bool {
        guard proof.requiresReview == true, proof.last > proof.first else { return false }
        let play = (proof.first - 0.2)...(proof.last + 0.2)
        let cues = events.filter { play.contains($0.time) }
        guard !cues.contains(where: { [.serve, .net, .long, .tableExit, .doubleBounce, .serviceLet].contains($0.kind) })
        else { return false }
        let passes = cues.filter { $0.kind == .crossing }
        let directions = Set(passes.compactMap(\.side))
        let tracks = flights.filter { $0.start <= play.upperBound && play.lowerBound <= $0.end }
        let contacts = cues.filter { $0.kind == .strike }
        guard Set(contacts.compactMap(\.side)).count < 2 else { return false }

        // A crossing reversal before either player responds, without a
        // corresponding return path, often comes from the neighbouring table.
        if directions.count == 2, proof.hasExchange == true,
           !motion.contains(where: { $0.start <= play.upperBound && play.lowerBound <= $0.end }),
           !cues.contains(where: { $0.kind == .bounce }),
           Set(tracks.map(\.from)).count <= 1 {
            return !passes.contains { pass in
                tracks.contains { $0.from == pass.side && $0.start - 0.15 <= pass.time && pass.time <= $0.end + 0.15 }
            }
        }

        // A gap recovery pairs a pass with a later reverse track. After a
        // long break a short glint alone is insufficient to prove the reply.
        guard proof.qualification == nil, proof.hasExchange != true, directions.count == 1,
              let lead = tracks.first, lead.from == directions.first,
              let reply = tracks.first(where: { $0.from != lead.from && $0.start >= lead.end }),
              reply.start - lead.end > 0.5, reply.end - reply.start < 0.25,
              abs(reply.end - proof.last) < 0.1 else { return false }
        return !cues.contains { event in
            switch event.kind {
            case .strike: return event.side == reply.from && abs(event.time - reply.start) <= 0.25
            case .impact, .softImpact, .bounce: return abs(event.time - reply.start) <= 0.25
            default: return false
            }
        }
    }

    // In crowded views, crossing markers alone can both split an occluded
    // return and promote activity on another table. Estimate coverage within
    // each game, never across camera changes or user-selected ranges.
    private static func reviewBrokenTracks(_ cuts: [Rally], original: [Rally], scopes: [AnalysisRange],
                                            observations: [TimelineEvent], paths: [EndingFlight],
                                            blocked: [AnalysisRange], coordinated: [AnalysisRange],
                                            reaches: [AnalysisRange], individual: [AnalysisRange]) -> [Rally] {
        guard !coordinated.isEmpty, !reaches.isEmpty else { return cuts }
        var result = cuts
        for scope in scopes {
            let events = observations[observations.firstIndex(atOrAfter: scope.start, by: \.time)...]
                .prefix { $0.time < scope.end }
            let passes = events.filter { $0.kind == .crossing }
            guard passes.count >= 20 else { continue }
            let tracks = paths[paths.firstIndex(atOrAfter: scope.start, by: \.start)...]
                .prefix { $0.start < scope.end }.filter { $0.end <= scope.end }
            guard !tracks.isEmpty, !ExchangeCutReview.hasFlightSupport(passes, tracks: tracks) else { continue }
            let outer = coordinated.filter { scope.start <= $0.start && $0.end <= scope.end }
            let inner = reaches.filter { scope.start <= $0.start && $0.end <= scope.end }.sorted { $0.start < $1.start }
            guard !outer.isEmpty, !inner.isEmpty else { continue }
            let fences = blocked + events.filter { $0.kind == .serviceLet }.map { AnalysisRange(start: $0.time, end: $0.time.nextUp) }
            func fenced(_ a: Double, _ b: Double) -> Bool {
                fences.contains { $0.start < b && a < $0.end }
            }
            func nearby(_ a: Double, _ b: Double) -> [TimelineEvent] {
                Array(observations[observations.firstIndex(atOrAfter: max(a, scope.start), by: \.time)...]
                    .prefix { $0.time < min(b, scope.end) })
            }
            func shared(_ bout: AnalysisRange) -> Double {
                outer.reduce(0) { $0 + max(0, min(bout.end, $1.end) - max(bout.start, $1.start)) }
            }
            func editable(_ cut: Rally, allowLimit: Bool = false) -> Bool {
                guard scope.start <= cut.start, cut.end <= scope.end, !cut.keepsTimingOnAnalysis,
                      !cut.visualVerified, !cut.excludedAsDuplicate, !fenced(cut.start, cut.end),
                      let p = cut.reconstruction else { return false }
                return p.serviceStartRepair == nil && p.endingReview == nil && p.joinedAt == nil &&
                    p.continuation == nil && p.nextService == nil && (allowLimit || p.reactionEndLimit == nil)
            }
            let stops: Set<TimelineEvent.Kind> = [.serve, .serviceLet, .net, .tableExit, .long, .doubleBounce, .pause]
            var revised: [Rally] = []
            for cut in result {
                guard editable(cut, allowLimit: true), let proof = cut.reconstruction else { revised.append(cut); continue }
                let local = nearby(cut.start, cut.end)
                let flights = tracks.filter { cut.start <= $0.start && $0.start < cut.end }
                let kinds = Set(local.map(\.kind))
                let crossings = local.filter { $0.kind == .crossing }
                if cut.impulseCount == 0, proof.reactionEndLimit == nil,
                   lacksReturnEvidence(proof, events: local, flights: flights, motion: inner + outer) { continue }
                // A protected point prevents the normal audio-lead repair
                // below. Do not leave its detached audio as a separate rally
                // when the only crossing disagrees with the tracked direction.
                if cut.impulseCount > 0, proof.qualification == nil, proof.hasExchange != true,
                   crossings.count == 1, let direction = crossings.first?.side,
                   !flights.isEmpty, flights.allSatisfy({ $0.from != direction }),
                   kinds.isDisjoint(with: stops), !kinds.contains(.bounce),
                   !inner.contains(where: { cut.start < $0.end && $0.start < cut.end }),
                   !outer.contains(where: { cut.start < $0.end && $0.start < cut.end }),
                   blocked.contains(where: { $0.duration >= 1 && (0...1.5).contains($0.start - cut.end) }) {
                    continue
                }
                let silent = kinds.isDisjoint(with: [.impact, .net, .long, .tableExit, .doubleBounce])
                let oneWay = Set(flights.map(\.from)).count == 1
                // Successive markers can come from the same ball. Require
                // corroboration before accepting pickup or adjacent-table noise.
                if cut.impulseCount == 0, silent, !kinds.contains(.serve),
                   Set(local.filter { $0.kind == .toss }.compactMap(\.side)).count == 2,
                   local.count(where: { $0.kind == .strike }) <= 1,
                   !outer.contains(where: { $0.start < cut.end && cut.start < $0.end }) { continue }
                if cut.impulseCount == 0, silent, !crossings.isEmpty, !containsReturn(flights) {
                    // A completely untracked, quiet lead may still connect to
                    // an audible return in the next clip. Keep it for the seam check.
                    if !flights.isEmpty, kinds.isDisjoint(with: [.strike, .softImpact]),
                       proof.hasExchange != true || kinds.isDisjoint(with: [.serve, .toss]) { continue }
                    if oneWay, !kinds.contains(.bounce), let first = flights.first, let pass = crossings.last,
                       first.start > pass.time + 0.4, pass.time - crossings[0].time >= 0.35 { continue }
                    if !kinds.contains(.serve), !kinds.contains(.bounce), kinds.contains(.toss),
                       !inner.contains(where: { $0.start < cut.end && $0.end > cut.start && shared($0) > 0 }),
                       Set(local.filter { $0.kind == .strike }.compactMap(\.side)).count == 1 { continue }
                }
                guard proof.reactionEndLimit == nil else { revised.append(cut); continue }

                // A small gap in ball tracking is not a pause when both
                // movement detectors bridge it and the return is audible.
                if let head = revised.last, editable(head), (0...1).contains(cut.start - head.end),
                   head.duration + cut.duration <= 12, !fenced(head.start, cut.end),
                   let bridge = inner.first(where: { $0.start <= head.end + 0.2 && $0.end >= cut.start + 0.4 && shared($0) >= 1 }),
                   outer.contains(where: { $0.start <= head.end + 0.2 && $0.end >= cut.start + 0.3 }),
                   !tracks.contains(where: { head.start <= $0.start && $0.start < cut.end }),
                   let previous = nearby(head.start, head.end).last(where: { $0.kind == .crossing }),
                   let next = local.first(where: { $0.kind == .crossing }), next.time - previous.time <= 3.2,
                   !nearby(previous.time, next.time).contains(where: { stops.contains($0.kind) || $0.kind == .toss }),
                   let hit = local.first(where: { $0.kind == .strike && $0.time <= bridge.end }),
                   let sound = local.first(where: { [.impact, .softImpact].contains($0.kind) && abs($0.time - hit.time) <= 0.25 }) {
                    var joined = head
                    let lead = nearby(head.start, previous.time).first { [.strike, .impact, .softImpact].contains($0.kind) }
                    if let lead, !nearby(head.start, lead.time).contains(where: { [.serve, .toss].contains($0.kind) }) {
                        joined.start = max(head.start, lead.time - 0.8)
                    }
                    let note = "断轨前后双方动作连续，击球与声音吻合，未见重新发球"
                    let decision = RallyDecision(time: cut.start, title: "断轨接回", detail: note,
                                                 sources: [previous.id, sound.id, hit.id, next.id])
                    joined.end = cut.end
                    joined.motionEnd = cut.pointTime
                    joined.reactionStart = cut.endWithoutReaction
                    joined.detectedImpacts = (head.detectedImpacts + cut.detectedImpacts).filter { $0 >= joined.start }
                    joined.impulseCount = joined.detectedImpacts.count
                    joined.lastImpact = joined.detectedImpacts.last
                    joined.reconstruction = RallyExplanation(existence: note, start: "首个有效动作前", end: proof.end,
                        outcome: "待判分", transitions: [note], first: lead?.time ?? previous.time, last: proof.last,
                        requiresReview: true, decisions: [decision], joinedAt: cut.start)
                    revised[revised.count - 1] = joined
                    continue
                }
                var clip = cut
                // Remove a disconnected audio lead only when a fresh toss
                // starts the sustained exchange and no earlier return was seen.
                if cut.duration >= 10, let bout = inner.last(where: {
                    $0.start > cut.start + 5 && $0.start < cut.pointTime && cut.pointTime <= $0.end && shared($0) >= 2
                }), let toss = local.last(where: { $0.kind == .toss && (0...1.5).contains(bout.start - $0.time) }),
                   let first = flights.first(where: { $0.start >= toss.time }), first.start - toss.time <= 2,
                   let prior = flights.last(where: { $0.start < toss.time }), toss.time - prior.end >= 3,
                   !containsReturn(flights.filter { $0.start < toss.time }),
                   !inner.contains(where: { $0.start < toss.time && cut.start < $0.end && shared($0) >= 1.5 }),
                   local.contains(where: { $0.kind == .bounce && $0.time > first.start }) {
                    clip.start = max(cut.start, toss.time - 0.8)
                    clip.detectedImpacts = cut.detectedImpacts.filter { $0 >= clip.start }
                    clip.impulseCount = clip.detectedImpacts.count
                    clip.lastImpact = clip.detectedImpacts.last
                    let note = "前段声音与主桌球路断开，从重新抛球前开始"
                    clip.reconstruction = RallyExplanation(existence: proof.existence, start: note, end: proof.end,
                        outcome: proof.outcome, transitions: [note], first: toss.time, last: proof.last, requiresReview: true,
                        decisions: [.init(time: toss.time, title: "复查起点", detail: note, sources: [toss.id])],
                        hasExchange: proof.hasExchange)
                }
                revised.append(clip)
            }
            let occupied = original + result
            result = revised

            func appendCandidate(start: Double, anchor: Double, last: Double, end: Double, reason: String,
                                 checkFinish: Bool) {
                let sources = nearby(start, end).map(\.id)
                let decision = RallyDecision(time: anchor, title: "断轨复查", detail: reason, sources: sources)
                let limit = fences.filter { $0.start >= end }.map(\.start).min() ?? scope.end
                var proof = RallyExplanation(existence: reason, start: "双方迎球前预留准备时间", end: "最后一段声画证据后",
                    outcome: "待判分", transitions: [reason], first: sources.first?.time ?? anchor, last: last,
                    requiresReview: true, decisions: [decision], reactionEndLimit: min(scope.end, limit))
                if checkFinish, !individual.isEmpty {
                    let nearbyEvents = nearby(last, last + 4)
                    let nextPlay = nearbyEvents.first {
                        [.serve, .serviceLet, .crossing, .pause, .net, .long, .tableExit].contains($0.kind)
                    }?.time ?? scope.end
                    let nextFlight = tracks.first { $0.start > last }?.start ?? scope.end
                    let boundary = min(scope.end, limit, nextPlay, nextFlight)
                    if let tail = followThrough(after: last, before: boundary, motion: individual) {
                        proof.followThroughEnd = tail
                        proof.reactionEndLimit = boundary
                        proof.cutNotes = ["双方动作减弱后仍有单侧动作，保留收尾画面，记分点不变。"]
                    }
                }
                result.append(Rally(start: start, end: end, score: 0, impulseCount: 0, isHighlightCandidate: false,
                                    included: false, motionEnd: last, reconstruction: proof))
            }

            // With one player obscured the outer zones can stay quiet. Look
            // for an ordered impact -> pass -> landing -> exit on this table,
            // or a rapid two-sided exchange just after a lone audio fragment.
            for bout in inner where shared(bout) == 0 {
                let local = nearby(bout.start - 2, bout.end + 1)
                let passes = local.filter { $0.kind == .crossing && (bout.duration < 1.5 || $0.time >= bout.start) }
                guard let pass = passes.first, let final = passes.last, final.time > pass.time else { continue }
                let start: Double, last: Double, reason: String
                var displaced: UUID?
                if bout.duration >= 1.5, pass.side != nil, pass.side == final.side,
                   let sound = local.last(where: { $0.kind == .impact && (0...1).contains(pass.time - $0.time) }),
                   let landing = local.first(where: { $0.kind == .bounce && $0.side == final.side?.opposite &&
                       (0...0.45).contains($0.time - final.time) }),
                   let exit = local.first(where: { $0.kind == .tableExit && (0...0.25).contains($0.time - landing.time) }),
                   let echo = local.first(where: { $0.kind == .softImpact && (0.2...0.8).contains($0.time - exit.time) }) {
                    start = max(scope.start, sound.time - 1.1)
                    last = echo.time
                    reason = "靠台动作与击球声、过网、对侧落台及出台顺序吻合"
                } else {
                    let hits = local.filter { $0.kind == .strike }
                    guard let first = hits.first, let finalHit = hits.last, first.time < pass.time,
                          finalHit.time >= bout.start, finalHit.time - first.time >= 1.2,
                          zip(hits, hits.dropFirst()).count(where: { $0.side != nil && $1.side == $0.side?.opposite && $1.time - $0.time >= 0.12 }) >= 2,
                          local.contains(where: { $0.kind == .softImpact && abs($0.time - first.time) < 0.2 }),
                          let prior = result.lazy.filter({ $0.end < first.time }).max(by: { $0.end < $1.end }),
                          editable(prior),
                          (0...1.5).contains(first.time - prior.end), prior.impulseCount > 0,
                          prior.reconstruction?.qualification == nil, prior.reconstruction?.hasExchange != true,
                          !inner.contains(where: { $0.start < prior.end && prior.start < $0.end }),
                          !outer.contains(where: { $0.start < prior.end && prior.start < $0.end }),
                          nearby(prior.start, first.time).count(where: { $0.kind == .crossing }) <= 1,
                          !nearby(prior.start, finalHit.time).contains(where: { stops.contains($0.kind) }) else { continue }
                    start = max(prior.start, first.time - 1.1)
                    last = finalHit.time
                    displaced = prior.id
                    reason = "声音候选没有双方动作，后方出现迎球和交替击球"
                }
                let end = min(scope.end, last + 0.65)
                guard end - start >= 2.5, !fenced(start, end),
                      !occupied.contains(where: { $0.id != displaced && $0.start < end && start < $0.end }),
                      !result.contains(where: { $0.id != displaced && $0.start < end && start < $0.end }) else { continue }
                if let displaced { result.removeAll { $0.id == displaced } }
                appendCandidate(start: start, anchor: bout.start, last: last, end: end, reason: reason,
                                checkFinish: displaced == nil)
            }
            result.sort { $0.start < $1.start }

            // Check the two movement windows independently before joining them.
            // An excluded crossing, repeated sound alone or players walking
            // around the table cannot satisfy both halves.
            for (index, bout) in inner.enumerated() where bout.duration >= 1 {
                let overlap = shared(bout)
                guard overlap >= 0.5 else { continue }
                // Even when the preceding candidate was rejected, do not
                // let preparation padding overlap it and veto this exchange.
                let previousEnd = max(result.lazy.map(\.end).filter { $0 <= bout.start }.max() ?? scope.start,
                                      occupied.lazy.map(\.end).filter { $0 <= bout.start }.max() ?? scope.start)
                let start = max(scope.start, previousEnd, bout.start - 1.8)
                guard !result.contains(where: { $0.start < bout.end && start < $0.end }),
                      !occupied.contains(where: { $0.start < bout.end && start < $0.end }) else { continue }
                let a = nearby(start, bout.end + 0.25)
                let kinds = Set(a.map(\.kind))
                let crosses = kinds.contains(.crossing)
                let loud = a.count { $0.kind == .impact }
                let tracked = tracks.contains { $0.start >= start && $0.start <= bout.end + 0.25 }
                let hit = kinds.contains(.strike)
                let landing = kinds.contains(.bounce)
                var last = bout.end
                var reason: String?
                if crosses, loud > 0 || tracked && landing || a.count(where: { $0.kind == .strike }) >= 2,
                   index + 1 < inner.count {
                    let tail = inner[index + 1]
                    if (0...2.4).contains(tail.start - bout.end), shared(tail) >= 0.7,
                       !result.contains(where: { $0.start < tail.end && bout.end < $0.end }),
                       !occupied.contains(where: { $0.start < tail.end && bout.end < $0.end }),
                       !nearby(bout.start, tail.start).contains(where: { stops.contains($0.kind) }),
                       !nearby(bout.end, tail.start).contains(where: { stops.contains($0.kind) || $0.kind == .toss }) {
                        let b = nearby(max(bout.end, tail.start - 1), tail.end + 0.25)
                        let markers = Set(b.map(\.kind))
                        let hits = b.filter { $0.kind == .strike }
                        let returnTrack = tracks.contains { $0.start >= max(bout.end, tail.start - 1) && $0.start <= tail.end }
                        if !hits.isEmpty, markers.isDisjoint(with: stops),
                           markers.contains(.impact) && markers.contains(.crossing) ||
                            markers.contains(.bounce) && returnTrack ||
                            hits.count >= 3 && Set(hits.compactMap(\.side)).count == 2 && markers.contains(.softImpact) {
                            last = tail.end
                            reason = "过网后双方再次迎球，后段击球有声画佐证"
                        }
                    }
                }
                if reason == nil {
                    if overlap >= 2, crosses && loud > 0 || tracked && hit && kinds.contains(.softImpact) {
                        if let ongoing = outer.first(where: { $0.start < bout.end && $0.end > bout.end }) {
                            last = min(ongoing.end, bout.end + 0.8)
                        }
                        reason = "双方持续迎球，主桌动作与球路、声音相互印证"
                    } else if overlap >= 1, hit,
                              // Do not borrow a pair of impacts from the preparation window.
                              a.count(where: { $0.kind == .impact && $0.time >= bout.start - 0.4 }) >= 2,
                              let pass = nearby(bout.end, bout.end + 1.5).first(where: { $0.kind == .crossing }) {
                        last = pass.time
                        reason = "连续击球声与迎球动作后出现过网"
                    } else if overlap >= 1.5, crosses, tracked, kinds.contains(.softImpact),
                              let bounce = nearby(bout.end, bout.end + 1.1).first(where: { $0.kind == .bounce }) {
                        last = bounce.time
                        reason = "过网与双方迎球后出现落台和主桌球路"
                    }
                }
                guard let reason else { continue }
                let end = min(scope.end, last + 0.65)
                guard !fenced(start, end), end - start >= 2.5,
                      !occupied.contains(where: { $0.start < end && start < $0.end }),
                      !result.contains(where: { $0.start < end && start < $0.end }) else { continue }
                appendCandidate(start: start, anchor: bout.start, last: last, end: end, reason: reason,
                                checkFinish: !crosses && !landing)
            }
            result.sort { $0.start < $1.start }
            let edges = MotionBoundaries(events: Array(events), tracks: tracks, outer: outer, inner: inner,
                                         individual: individual.filter { scope.start <= $0.start && $0.end <= scope.end })
            let snapshot = result
            for i in snapshot.indices {
                let clip = snapshot[i]
                guard scope.start <= clip.start, clip.end <= scope.end, !fenced(clip.start, clip.end) else { continue }
                let previous = i > 0 ? snapshot[i - 1].end : scope.start
                let next = i + 1 < snapshot.count ? snapshot[i + 1].start : scope.end
                let floor = fences.lazy.map(\.end).filter { $0 <= clip.start }.max() ?? scope.start
                let ceiling = fences.lazy.map(\.start).filter { $0 >= clip.end }.min() ?? scope.end
                let bounds = AnalysisRange(start: max(scope.start, previous, floor), end: min(scope.end, next, ceiling))
                result[i] = edges.refine(clip, within: bounds)
            }
        }
        return result
    }

    // Work from observed play, not pairs of existing cuts. Otherwise the opening
    // and final gaps, and games with too few long returns, are never examined.
    private static func recoverExchanges(_ checked: [Rally], original: [Rally], scopes: [AnalysisRange],
                                         observations: [TimelineEvent], paths: [EndingFlight], blocked: [AnalysisRange],
                                         coordinated: [AnalysisRange], reaches: [AnalysisRange]) -> [Rally] {
        var result = checked
        var removed = Set<UUID>()
        for scope in scopes {
            let active = coordinated.filter { scope.start <= $0.start && $0.end <= scope.end }
            let inside = reaches.filter { scope.start <= $0.start && $0.end <= scope.end }
            let events = observations[observations.firstIndex(atOrAfter: scope.start, by: \.time)...]
                .prefix { $0.time < scope.end }
            let tracks = paths[paths.firstIndex(atOrAfter: scope.start, by: \.start)...]
                .prefix { $0.start < scope.end }.filter { $0.end <= scope.end }
            func protected(_ start: Double, _ end: Double) -> Bool {
                blocked.contains { $0.start < end && start < $0.end } ||
                    events.contains { $0.kind == .serviceLet && start <= $0.time && $0.time < end }
            }
            // The outer detector is the primary witness. A player reaching in
            // over the far edge needs independent evidence of a ball on this table.
            for (intervals, inward) in [(active, false), (inside, true)] {
                for bout in intervals {
                    let lo = bout.start - 0.7, hi = bout.end + 0.55
                    guard !result.contains(where: { $0.start < hi && lo < $0.end }) else { continue }
                    let local = events.filter { lo <= $0.time && $0.time < hi }
                    let group = tracks.filter { $0.start >= lo && $0.start < hi && $0.end - $0.start >= 0.15 }
                    guard let reason = exchangeReason(bout, inward: inward, tracks: group, events: local) else { continue }
                    let start = max(scope.start, bout.start - (inward ? 1.1 : 1.85))
                    let last = max(bout.end, group.last?.end ?? bout.end)
                    let end = min(scope.end, last + 0.65)
                    guard end - start >= 2.5, !protected(start, end),
                          !result.contains(where: { $0.start < end && start < $0.end }) else { continue }
                    // A rejected audio fragment may overlap the next exchange.
                    // Only override this veto for three alternating flights with
                    // a real stroke, a landing and activity at both ends.
                    let rejected = original.filter { $0.start < end && start < $0.end }
                    if !rejected.isEmpty {
                        guard !inward, rejected.allSatisfy({ !$0.keepsTimingOnAnalysis && !$0.excludedAsDuplicate &&
                            !$0.visualVerified && $0.reconstruction?.serviceStartRepair == nil }),
                            group.count >= 3, let first = group.first, let lastPass = group.last,
                            zip(group, group.dropFirst()).allSatisfy({ isReturn($0, $1) }),
                            local.contains(where: { $0.kind == .strike && abs($0.time - first.start) < 0.35 }),
                            local.contains(where: { $0.kind == .bounce && $0.side == lastPass.from.opposite &&
                                (-0.2...0.4).contains($0.time - lastPass.end) }),
                            !local.contains(where: { first.start < $0.time && $0.time < lastPass.start &&
                                [.net, .long, .tableExit, .pause, .serve].contains($0.kind) }) else { continue }
                    }
                    let proof = RallyExplanation(existence: reason, start: "双方动作前预留准备时间", end: "主桌动作减弱",
                        outcome: "待判分", transitions: [reason], first: min(bout.start, group.first?.start ?? bout.start),
                        last: last, requiresReview: true, hasExchange: containsReturn(group),
                        reactionEndLimit: min(scope.end, blocked.filter { $0.start >= end }.map(\.start).min() ?? scope.end))
                    result.append(Rally(start: start, end: end, score: 0, impulseCount: 0, isHighlightCandidate: false,
                                        included: false, motionEnd: last, reconstruction: proof))
                }
            }
            // On an oblique view the first visible crossing is often already
            // the return. Use an earlier verified exchange to restore the lead-in.
            guard !inside.isEmpty else { continue }
            let game = checked.filter { scope.start <= $0.start && $0.end <= scope.end }
            // Calibrate on independent returns, not how many cuts remain.
            // Confirming a rally removes it from the candidate list on rescans.
            let calibrated = active.lazy.filter { bout in
                containsReturn(tracks.filter { bout.start - 0.7 <= $0.start && $0.start <= bout.end + 0.55 })
            }.prefix(4).count == 4
            for i in result.indices {
                let clip = result[i]
                guard game.contains(where: { $0.id == clip.id }), !clip.keepsTimingOnAnalysis,
                      !clip.excludedAsDuplicate, !clip.visualVerified, var proof = clip.reconstruction,
                      proof.serviceStartRepair == nil, proof.joinedAt == nil, !protected(clip.start, clip.end) else { continue }
                guard let bout = active.first(where: { $0.start <= proof.first + 0.5 && $0.end >= proof.first - 0.4 }) else {
                    // Two crossing labels can be generated by the same handoff.
                    // Never suppress a terminal event, sound-supported or reviewed clip.
                    let passes = events.filter { clip.start <= $0.time && $0.time < clip.end && $0.kind == .crossing }
                    let conflict = zip(passes, passes.dropFirst()).contains { a, b in
                        a.side != nil && b.side != nil && a.side != b.side && b.time - a.time < 0.08
                    }
                    if calibrated, conflict, passes.count >= 3,
                       proof.requiresReview == true, clip.impulseCount == 0, clip.lastImpact == nil,
                       !active.contains(where: { $0.start < clip.end && clip.start < $0.end }),
                       !hasReturn(in: clip, flights: tracks),
                       !inside.contains(where: { $0.duration >= 1.0 && $0.start < clip.end && clip.start < $0.end }),
                       !events.contains(where: { clip.start <= $0.time && $0.time < clip.end &&
                           [.serve, .impact, .net, .long, .tableExit, .serviceLet, .doubleBounce].contains($0.kind) }) {
                        removed.insert(clip.id)
                    }
                    continue
                }
                let group = tracks.filter { $0.start >= bout.start - 0.7 && $0.end <= clip.end }
                // A short loss of the ball need not end the point. Require
                // another crossing, a stroke and continued play at both ends.
                if proof.requiresReview == true, proof.endingReview == nil, proof.continuation == nil,
                   group.count >= 2, proof.last <= bout.end, bout.end - proof.last <= 0.85,
                   let tail = active.first(where: { $0.start > bout.end && $0.start - bout.end <= 0.75 }),
                   tail.duration <= 2.5, tail.end > clip.end, tail.end < (proof.nextService ?? scope.end),
                   tail.end < (proof.reactionEndLimit ?? scope.end), !protected(clip.end, tail.end),
                   !original.contains(where: { $0.id != clip.id && $0.start < tail.end && clip.end < $0.end }),
                   !result.contains(where: { $0.id != clip.id && $0.start < tail.end && clip.end < $0.end }) {
                    let rest = events.filter { proof.last < $0.time && $0.time <= tail.end }
                    if rest.contains(where: { $0.kind == .crossing && $0.time >= tail.start }),
                       rest.contains(where: { $0.kind == .strike && $0.time >= tail.start }),
                       !rest.contains(where: { [.serve, .toss, .net, .tableExit, .long, .doubleBounce].contains($0.kind) }) {
                        proof.end = "短暂断轨后双方仍在击球，延至最后一次交手"
                        proof.last = tail.end
                        result[i].motionEnd = tail.end
                        result[i].end = tail.end
                        result[i].reactionStart = nil
                        result[i].reconstruction = proof
                    }
                }
                guard proof.first - bout.start >= 0.8, containsReturn(group) else { continue }
                let start = max(scope.start, min(bout.start, group[0].start) - 1.85)
                guard start < clip.start, !protected(start, clip.end),
                      !result.contains(where: { $0.id != clip.id && $0.start < clip.start && start < $0.end }) else { continue }
                proof.cutNotes = (proof.cutNotes ?? []) + ["首个过网前已有双方动作和反向球路，补回发球准备"]
                proof.proposedRange = AnalysisRange(start: start, end: result[i].end)
                result[i].start = start
                result[i].reconstruction = proof
            }
        }
        return result.filter { !removed.contains($0.id) }.sorted { $0.start < $1.start }
    }

    // A short overlapping fragment may appear between the outgoing flight
    // and the true return. It must neither count as a return nor hide it.
    private static func containsReturn(_ tracks: [EndingFlight]) -> Bool {
        for (index, first) in tracks.enumerated() {
            let following = tracks.dropFirst(index + 1).prefix { $0.start <= first.start + 1.25 }
            if following.contains(where: { isReturn(first, $0) }) { return true }
        }
        return false
    }

    private static func exchangeReason(_ bout: AnalysisRange, inward: Bool, tracks: [EndingFlight],
                                       events: [TimelineEvent]) -> String? {
        let kinds = Set(events.map(\.kind))
        let crossing = events.filter { $0.kind == .crossing }
        if inward {
            guard bout.duration >= 1.25, !tracks.isEmpty else { return nil }
            if let first = crossing.first, let last = crossing.last, last.time - first.time >= 0.35,
               kinds.contains(.strike) { return "靠台接球，连续过网并伴随击球" }
            if let hit = events.first(where: { $0.kind == .impact }),
               tracks.contains(where: { abs($0.end - hit.time) <= 0.25 }),
               events.contains(where: { $0.kind == .softImpact && (0.25...1.6).contains($0.time - hit.time) }) {
                return "靠台动作与主桌球路、连续声音吻合"
            }
            return nil
        }
        let landing = kinds.contains(.bounce) || kinds.contains(.tableExit)
        if containsReturn(tracks),
           kinds.contains(.strike) || landing || kinds.contains(.impact) { return "双方动作与反向球路吻合" }
        if landing, kinds.contains(.strike), tracks.count >= 2,
           let first = crossing.first, let last = crossing.last, last.time - first.time > 0.35 {
            return "击球与多次过网、落台吻合"
        }
        if tracks.contains(where: { $0.end - $0.start >= 0.26 }),
           kinds.contains(.strike) && landing { return "主桌击球后落台或出台" }
        if bout.duration >= 1.5, let impact = events.first(where: { $0.kind == .impact }) {
            let bounces = events.filter { $0.kind == .bounce }
            let timedFlight = tracks.contains { abs($0.start - impact.time) <= 0.3 && $0.end - $0.start >= 0.25 }
            if timedFlight, (kinds.contains(.strike) && !crossing.isEmpty) || bounces.count >= 2 {
                return "双方动作与主桌球路、击球声吻合"
            }
            if !crossing.isEmpty, let first = bounces.first, let last = bounces.last,
               last.time - first.time >= 0.45, abs(last.time - impact.time) <= 0.25 {
                return "过网前后落台，末次落台与声音吻合"
            }
        }
        if bout.duration >= 1.2, landing, !crossing.isEmpty,
           kinds.contains(.impact) || kinds.contains(.softImpact),
           !tracks.isEmpty || kinds.contains(.tableExit) { return "双方动作、过网落台与声音吻合" }
        return nil
    }

    private static func verifyMovement(_ result: [Rally], original cuts: [Rally], scopes: [AnalysisRange],
                                       observations: [TimelineEvent], paths: [EndingFlight],
                                       blocked: [AnalysisRange], coordinated: [AnalysisRange]) -> [Rally] {
        // Evaluate each game independently. Never learn the camera's response
        // from another game, and never fill the space of a discarded candidate.
        var discard = Set<UUID>()
        var additions: [Rally] = []
        for scope in scopes {
            let activity = coordinated.filter { scope.start <= $0.start && $0.end <= scope.end }
            let game = result.filter { scope.start <= $0.start && $0.end <= scope.end }
            guard !activity.isEmpty, !game.isEmpty else { continue }
            let flights = paths[paths.firstIndex(atOrAfter: scope.start, by: \.start)...]
                .prefix { $0.start < scope.end }
            let events = observations[observations.firstIndex(atOrAfter: scope.start, by: \.time)...]
                .prefix { $0.time < scope.end }
            let checks = game.map { clip -> (returned: Bool, support: Double, paths: Int) in
                let tracks = flights.filter { clip.start <= $0.start && $0.end <= clip.end }
                let first = clip.reconstruction?.first ?? clip.start
                let last = clip.reconstruction?.last ?? clip.end
                let support = activity.reduce(0.0) { best, bout in
                    max(best, min(last + 0.45, bout.end) - max(first - 0.35, bout.start))
                }
                return (hasReturn(in: clip, flights: tracks), support, tracks.count)
            }
            // Weak motion means little if the camera cannot see both players.
            // Calibrate against points with independently tracked returns.
            let references = checks.filter { $0.returned }
            guard references.count >= 4,
                  references.filter({ $0.support >= 0.55 }).count * 5 >= references.count * 4 else { continue }
            for (i, clip) in game.enumerated() {
                let check = checks[i]
                guard !check.returned, !clip.keepsTimingOnAnalysis, !clip.visualVerified,
                      !clip.excludedAsDuplicate, let proof = clip.reconstruction,
                      proof.serviceStartRepair == nil, proof.recoveredReturn != true, proof.joinedAt == nil,
                      proof.endingReview == nil, proof.continuation == nil,
                      !blocked.contains(where: { $0.start < clip.end && clip.start < $0.end }),
                      !events.contains(where: { clip.start <= $0.time && $0.time < clip.end &&
                          [.net, .long, .tableExit, .doubleBounce, .serviceLet].contains($0.kind) })
                else { continue }
                // A short return may have only one visible flight. Independent
                // activity and a landing protect that point even without audio.
                if check.support >= 0.55 && check.paths > 0 {
                    let markers = events.filter { clip.start <= $0.time && $0.time < clip.end }
                    if markers.contains(where: { $0.kind == .activity }) &&
                        markers.contains(where: { $0.kind == .bounce }) { continue }
                }
                let close = (i > 0 && clip.start - game[i - 1].end <= 1.25) ||
                    (i + 1 < game.count && game[i + 1].start - clip.end <= 1.25)
                let brief = proof.last - proof.first <= 1.5 && clip.duration <= 3.5
                let silent = clip.impulseCount == 0 && clip.lastImpact == nil && clip.detectedImpacts.isEmpty
                // An isolated audio tail, or a short one-way pass with no
                // simultaneous response. Keep independent short serves.
                let soundTail = check.paths == 0 && (check.support < 0.55 || (close && check.support < 1.7))
                let pass = silent && check.paths <= 2 && ((brief && check.support < 1.35) ||
                    (close && check.support < 0.55 && proof.last - proof.first > 2))
                let isolated = check.paths <= 1 && check.support < 0.55 && close && proof.last - proof.first > 2
                if soundTail || pass || isolated { discard.insert(clip.id) }
            }
            for (left, right) in zip(game, game.dropFirst()) where right.start - left.end >= 4 {
                let gap = AnalysisRange(start: left.end, end: right.start)
                let tracks = flights.filter { gap.start <= $0.start && $0.end <= gap.end && $0.end - $0.start >= 0.16 }
                guard !tracks.isEmpty else { continue }
                let local = events.filter { gap.start <= $0.time && $0.time < gap.end }
                for bout in activity where bout.start >= gap.start && bout.end <= gap.end && bout.duration >= 1.0 {
                    let group = tracks.filter { $0.start >= bout.start - 0.4 && $0.start <= bout.end + 0.55 }
                    guard let first = group.first, let last = group.last,
                          local.contains(where: { $0.kind == .toss && (-1.6...0.35).contains($0.time - first.start) })
                    else { continue }
                    let alternating = group.count >= 3 && zip(group, group.dropFirst()).allSatisfy(isReturn)
                    let short = group.count == 1 && first.end - first.start >= 0.4 &&
                        local.contains { $0.kind == .crossing && first.start <= $0.time && $0.time <= first.end } &&
                        local.contains { $0.kind == .bounce && abs($0.time - first.end) <= 0.25 } &&
                        local.contains { $0.kind == .pause && (0...0.6).contains($0.time - bout.end) } &&
                        local.contains { $0.kind == .softImpact && (0...1.5).contains($0.time - bout.end) }
                    guard alternating || short else { continue }
                    let start = max(gap.start, min(first.start, bout.start) - 1.5)
                    let end = min(gap.end, max(last.end, bout.end) + 0.65)
                    guard end - start >= 2.5,
                          !blocked.contains(where: { $0.start < end && start < $0.end }),
                          !cuts.contains(where: { $0.start < end && start < $0.end }),
                          !additions.contains(where: { $0.start < end && start < $0.end }),
                          !local.contains(where: { start <= $0.time && $0.time < end && $0.kind == .serviceLet })
                    else { continue }
                    let reason = alternating ? "双方连续动作，球路两次换向" : "双方连续动作，过网落台后停拍"
                    let proof = RallyExplanation(existence: reason, start: "抛球准备", end: "双方活动减弱",
                        outcome: "待判分", transitions: [reason], first: first.start, last: last.end,
                        requiresReview: true, hasExchange: alternating, reactionEndLimit: gap.end)
                    additions.append(Rally(start: start, end: end, score: 0, impulseCount: 0,
                        isHighlightCandidate: false, included: false, motionEnd: max(last.end, bout.end),
                        reconstruction: proof))
                }
            }
        }
        return (result.filter { !discard.contains($0.id) } + additions).sorted { $0.start < $1.start }
    }

    // A crossing marker alone is not a return. During a handoff the detector
    // sometimes pairs two markers from a one-way pass, or starts its pair
    // after a table exit. Require independent evidence before removing either.
    private static func looksLikeHandoff(_ clip: Rally, proof: RallyExplanation, next: Rally,
                                         local: ArraySlice<TimelineEvent>, tracks: [EndingFlight]) -> Bool {
        guard let sources = proof.qualification?.sources, let first = sources.first,
              let side = first.side, let last = sources.last, last.kind == .crossing,
              !local.contains(where: { [.net, .long, .doubleBounce, .serviceLet, .activity].contains($0.kind) })
        else { return false }
        let passes = local.filter { $0.kind == .crossing }
        let gap = next.start - proof.last
        let silent = clip.impulseCount == 0 && clip.detectedImpacts.isEmpty && clip.lastImpact == nil
        if first.kind == .crossing, proof.hasExchange == true, last.side == side.opposite {
            guard !local.contains(where: { $0.kind == .serve || ($0.kind == .impact && $0.time <= last.time + 0.8) }),
                  !tracks.contains(where: { $0.from == side.opposite && $0.start <= last.time + 0.15 && $0.end >= first.time })
            else { return false }
            // Both markers are after an exit, without a new outgoing flight.
            if local.contains(where: { $0.kind == .tableExit && (0...0.5).contains(first.time - $0.time) }),
               !tracks.contains(where: { $0.from == side && $0.end >= first.time - 0.3 }),
               !local.contains(where: { $0.kind == .impact || $0.kind == .serve }) {
                return true
            }
            // A bounce at the first crossing, then a direction flip without
            // a return path or a second landing, just before the next rally.
            let landings = local.filter { $0.kind == .bounce }
            return silent && passes.count == 2 && (0...1.5).contains(gap) &&
                landings.count == 1 && abs(landings[0].time - first.time) < 0.1 &&
                !tracks.isEmpty && tracks.allSatisfy { $0.from == side && $0.end <= last.time + 0.1 }
        }
        guard silent, proof.requiresReview == true, proof.hasExchange != true, passes.count == 1,
              last.side == side, !local.contains(where: { [.impact, .bounce, .tableExit].contains($0.kind) })
        else { return false }
        if first.kind == .toss {
            return (0...1.55).contains(gap) && tracks.count <= 1 && tracks.allSatisfy { $0.end - $0.start < 0.30 } &&
                !local.contains { $0.kind == .serve }
        }
        // Slow single pass well after a tentative serve, with no contact,
        // bounce or ending cue. A fast or audible short serve stays intact.
        guard first.kind == .serve, last.time - first.time >= 0.85,
              tracks.count == 1, let path = tracks.first, path.from == side,
              path.start - first.time >= 0.5, path.end - path.start >= 0.6,
              path.start <= last.time, last.time <= path.end else { return false }
        return !local.contains { $0.kind == .softImpact || ($0.kind == .serve && $0.id != first) }
    }

    private static func isBetweenPoints(_ clip: Rally, proof: RallyExplanation, previous: Rally?, next: Rally?,
                                        local: ArraySlice<TimelineEvent>, tracks: [EndingFlight]) -> Bool {
        guard !local.isEmpty, proof.endingReview == nil, proof.continuation == nil,
              proof.recoveredReturn != true, proof.joinedAt == nil else { return false }
        if let next, next.reconstruction?.hasExchange == true,
           looksLikeHandoff(clip, proof: proof, next: next, local: local, tracks: tracks) {
            return true
        }
        guard !local.contains(where: { [.impact, .bounce, .serve, .net, .long, .tableExit, .doubleBounce, .serviceLet].contains($0.kind) })
        else { return false }
        let passes = local.filter { $0.kind == .crossing }
        if clip.softAudioRecovery == true, proof.qualification == nil, clip.motionEnd == nil,
           let previous, previous.reconstruction?.hasExchange == true,
           (0...0.2).contains(clip.start - previous.end), clip.start - previous.pointTime <= 0.45,
           passes.isEmpty, local.contains(where: { $0.kind == .softImpact }),
           tracks.allSatisfy({ $0.end <= clip.start + 1 }), Set(tracks.map(\.from)).count <= 1 {
            return true
        }
        guard clip.impulseCount == 0, clip.detectedImpacts.isEmpty, clip.lastImpact == nil,
              let source = proof.qualification?.sources.first else { return false }
        return source.kind == .crossing && proof.hasExchange == true && tracks.isEmpty &&
            proof.last - proof.first <= 0.45 && passes.count >= 2 &&
            !local.contains { $0.kind == .softImpact || $0.kind == .activity }
    }

    // A wide audio proposal can precede the exchange by several seconds. Use the
    // visual lead-in, retaining an earlier tracked path or sound-backed toss.
    private static func visualLeadIn(_ clip: Rally, proof: RallyExplanation,
                                     local: ArraySlice<TimelineEvent>, tracks: [EndingFlight]) -> Double? {
        guard proof.hasExchange == true, proof.first - clip.start > 2,
              let proposed = proof.proposedRange, proposed.start > clip.start,
              proof.recoveredReturn != true, proof.continuation == nil, !tracks.isEmpty else { return nil }
        var start = min(proposed.start, proof.first - 1.25)
        if let flight = tracks.first { start = min(start, flight.start - 0.55) }
        for cue in local.prefix(while: { $0.time < proof.first }) {
            if [.serve, .crossing, .bounce, .net, .tableExit, .long].contains(cue.kind) {
                start = min(start, cue.time - 0.55)
            } else if cue.kind == .toss, proof.first - cue.time <= 2.25,
                      clip.detectedImpacts.contains(where: { abs($0 - cue.time) <= 0.12 }) {
                start = min(start, cue.time - 0.35)
            }
        }
        return start > clip.start && start < clip.pointTime ? start : nil
    }

    // Audio fallback can start on the return. Require a real path through the
    // earlier marker, linked to the same exchange, with no reset in between.
    private static func earlierServe(_ clip: Rally, proof: RallyExplanation, lower: Double,
                                     observations: [TimelineEvent], paths: [EndingFlight],
                                     blocked: [AnalysisRange]) -> Double? {
        guard clip.softAudioRecovery == true, proof.qualification == nil, clip.motionEnd == nil,
              clip.start > lower, clip.impulseCount >= 2 else { return nil }
        let floor = max(lower, clip.start - 2)
        let cues = observations[observations.firstIndex(atOrAfter: floor, by: \.time)...]
            .prefix { $0.time <= min(clip.endWithoutReaction, clip.start + 1.5) }
        guard let pass = cues.last(where: { $0.time < clip.start && $0.kind == .crossing }),
              let side = pass.side,
              let flight = paths[paths.firstIndex(atOrAfter: floor, by: \.start)...]
                .prefix(while: { $0.start <= pass.time }).last(where: {
                    $0.from == side && $0.end >= pass.time && $0.end - $0.start >= 0.25
                }),
              let next = cues.first(where: { $0.time >= clip.start && $0.kind == .crossing }),
              next.time - flight.end <= 1.6,
              cues.contains(where: { $0.kind == .bounce && $0.time >= clip.start }),
              !cues.contains(where: { $0.time >= flight.start && $0.time <= next.time &&
                  [.pause, .serve, .net, .tableExit, .long, .doubleBounce, .serviceLet].contains($0.kind) })
        else { return nil }
        let start = max(lower, flight.start - 0.65)
        guard !blocked.contains(where: { $0.start < clip.start && start < $0.end }) else { return nil }
        return start
    }

    private static func canJoin(_ head: Rally, _ tail: Rally, returned: Bool, tracks: [EndingFlight],
                                paths: [EndingFlight],
                                observations: [TimelineEvent], blocked: [AnalysisRange], coordinated: [AnalysisRange]) -> Bool {
        guard !head.keepsTimingOnAnalysis, !head.excludedAsDuplicate, !head.visualVerified,
              let a = head.reconstruction, let b = tail.reconstruction, a.joinedAt == nil,
              a.nextService == nil, a.reactionEndLimit == nil, a.serviceStartRepair == nil,
              a.endingReview == nil, b.endingReview == nil, a.continuation == nil, b.continuation == nil,
              (-0.01...0.75).contains(tail.start - head.end),
              !blocked.contains(where: { $0.start < tail.end && head.start < $0.end })
        else { return false }
        let seam = tail.start
        let nearby = observations[observations.firstIndex(atOrAfter: seam - 0.9, by: \.time)...]
            .prefix { $0.time <= min(tail.end, max(seam + 1.6, b.first)) }
        // A projected exit is disproved when the ball returns and is hit
        // back again immediately. Never bridge a pause, let or new service.
        if head.duration < 2.5, tail.duration < 2.5, tail.start - head.end <= 0.05,
           !nearby.contains(where: { [.serve, .toss, .pause, .net, .long, .doubleBounce, .serviceLet].contains($0.kind) }),
           let prior = paths.last(where: { $0.start >= head.start && $0.end <= seam }),
           let first = tracks.first(where: { $0.start >= seam }), isReturn(prior, first),
           first.start - prior.end < 0.25,
           tracks.contains(where: { isReturn(first, $0) }),
           nearby.contains(where: { $0.kind == .strike && $0.time >= first.start }) {
            return true
        }
        // A net *candidate* immediately followed by a landing and a
        // tracked return can be a missed crossing. A fresh toss, actual
        // stoppage or second terminal signal still breaks the exchange.
        if a.hasExchange == true, b.hasExchange == true, tail.start - head.end <= 0.12,
           abs(a.last - seam) <= 0.25, abs(b.first - seam) <= 0.25,
           let net = nearby.last(where: { $0.kind == .net }), let side = net.side,
           (0...0.35).contains(seam - net.time),
           !nearby.contains(where: { [.serve, .toss, .pause, .long, .tableExit, .doubleBounce, .serviceLet].contains($0.kind) ||
               ($0.kind == .net && $0.id != net.id) }),
           nearby.contains(where: { $0.kind == .bounce && $0.side == side && (0...0.3).contains($0.time - net.time) }),
           let pass = tracks.first(where: { $0.start >= seam }), pass.start - seam <= 0.3,
           nearby.contains(where: { $0.kind == .crossing && $0.side == pass.from && abs($0.time - pass.start) <= 0.25 }),
           tracks.contains(where: { $0.start - seam <= 1.15 && isReturn(pass, $0) }) {
            return true
        }
        // The fast pass sometimes splits a rally at a brief loss of the ball.
        // Require a tracked exchange and a swing across a very short seam.
        if tail.start - head.end <= 0.35, head.duration + tail.duration <= 12,
           head.duration < 4.5 || tail.duration < 4.5,
           !nearby.contains(where: { [.serve, .pause, .net, .long, .tableExit, .doubleBounce, .serviceLet].contains($0.kind) }),
           let before = paths.last(where: { $0.start >= head.start && $0.start < seam && abs($0.end - seam) <= 0.95 }),
           let after = tracks.first(where: { $0.start >= seam }), after.start - seam <= 1.1,
           (-0.04...1.0).contains(after.start - before.end),
           nearby.contains(where: { $0.kind == .strike && abs($0.time - seam) <= 0.75 }),
           isReturn(before, after) || (a.hasExchange == true && b.hasExchange == true &&
               (returned || (before.end >= seam && tracks.count >= 3))) {
            return true
        }
        // A tracking dropout can split a continuous exchange even when the
        // last *labelled* pass was more than a second before the new cut.
        if a.hasExchange == true, b.hasExchange == true, returned,
           seam - a.last <= 1.65, b.first - seam <= 1.35, tail.end - head.start <= 15,
           !nearby.contains(where: { [.serve, .pause, .net, .long, .tableExit, .doubleBounce, .serviceLet].contains($0.kind) }) {
            let bridge = paths.filter { $0.start >= head.start && $0.end <= tail.end &&
                                        $0.start >= seam - 2.5 && $0.start < seam + 1.5 }
            let continuous = coordinated.contains { $0.start <= seam - 1.0 && $0.end >= seam + 1.0 }
            let paired = coordinated.contains { $0.start <= a.last && $0.end >= a.last - 0.3 } &&
                         coordinated.contains { $0.start <= seam && $0.end >= seam + 1.0 }
            if containsReturn(bridge), (continuous && bridge.contains { abs($0.start - seam) <= 0.2 }) ||
                (paired && bridge.count >= 5 && bridge.contains { $0.start < seam && $0.end > a.last + 0.4 }) {
                return true
            }
        }
        guard tail.start - head.end <= 0.45, tail.start - a.last <= 0.85 else { return false }
        // Only override a suspected long when the exact split trigger is
        // followed immediately by a tracked return. A new serve still wins.
        if let out = nearby.first(where: { $0.kind == .long }) {
            guard let side = out.side, returned, a.hasExchange == true, b.hasExchange == true,
                  let trigger = a.decisions?.last?.sources, trigger.first == out.id,
                  let pass = trigger.last, pass.kind == .crossing, pass.side == side,
                  (0...0.45).contains(pass.time - out.time), abs(pass.time - b.first) <= 0.05,
                  !nearby.contains(where: { $0.id != out.id &&
                      [.serve, .pause, .net, .long, .tableExit, .doubleBounce, .serviceLet].contains($0.kind) }),
                  nearby.contains(where: { $0.kind == .crossing && $0.side == side.opposite &&
                      (0.16...0.9).contains($0.time - pass.time) }),
                  let outgoing = tracks.first(where: { $0.from == side && abs($0.start - pass.time) <= 0.25 }),
                  tracks.contains(where: { $0.from == side.opposite && (0.16...0.9).contains($0.start - outgoing.start)
                      && $0.end - $0.start >= 0.16 && $0.start >= outgoing.end - 0.04 })
            else { return false }
            let before = paths[paths.firstIndex(atOrAfter: out.time - 2, by: \.start)...]
                .prefix { $0.start < out.time }
            return hasReturn(in: head, flights: Array(before))
        }
        guard tail.end - head.start <= 12,
              !nearby.contains(where: { [.serve, .pause, .net, .doubleBounce, .serviceLet].contains($0.kind) })
        else { return false }
        if b.qualification?.sources.first?.kind == .crossing, b.first - seam <= 1.35,
           !nearby.contains(where: { $0.kind == .toss && $0.time <= b.first }) {
            // A short verified recovery can stop exactly at the start of a
            // second set of crossing markers, without a second exchange.
            if a.recoveredReturn == true, !returned, tail.duration <= 7, b.last - b.first <= 2,
               !tracks.isEmpty && Set(tracks.map(\.from)).count == 1 { return true }
            // An isolated sound immediately before the first visible return
            // is a lead-in, not a standalone point.
            if a.qualification == nil, head.motionEnd == nil, head.impulseCount == 1,
               head.duration <= 2.4, returned, b.first - a.last <= 1.3,
               let impact = head.lastImpact, b.first - impact <= 1.5,
               !nearby.contains(where: { $0.kind == .tableExit }) { return true }
        }
        // Two audio recoveries with one uninterrupted flight across the cut.
        guard head.softAudioRecovery == true, tail.softAudioRecovery == true,
              a.qualification == nil, b.qualification == nil,
              !nearby.contains(where: { $0.kind == .tableExit }),
              tracks.contains(where: { $0.start < seam && $0.end >= seam + 0.12 }),
              !returned, let firstHit = tail.detectedImpacts.first, firstHit > seam + 1.5 else { return false }
        return true
    }

    // Opposite crossing candidates can also come from a hand-off or a
    // neighboring table. Report whether the tracked paths actually connect.
    static func hasReturn(in clip: Rally, flights: [EndingFlight]) -> Bool {
        let tracks = EndingFlight.coalesced(flights.filter {
            clip.start <= $0.start && $0.end <= clip.endWithoutReaction && $0.end - $0.start >= 0.16
        })
        return zip(tracks, tracks.dropFirst()).contains(where: isReturn)
    }

    private static func isReturn(_ first: EndingFlight, _ next: EndingFlight) -> Bool {
        first.from != next.from && (0.22...1.25).contains(next.start - first.start) &&
            (-0.04...0.8).contains(next.start - first.end)
    }

    // Keep the cumulative value for checking the recorded end score.
    let confirmed: GamePoints
    let roundListScore: GamePoints?
    let pending: [Rally]
    let pendingLoss: [Rally]
    let pendingBoundaries: [Rally]
    let duplicates: [Rally]
    let crossingBoundary: [Rally]
    let gaps: [AnalysisRange]
}

struct CoverageRepair: Equatable {
    enum Choice: Equatable { case suggested, keep, serviceLet }
    let finding: CoverageFinding
    let game: Double
    let position: Double
    var choice: Choice = .suggested
}

enum RallyReviewStep: String {
    case boundaries = "剪点待确认"
    case winner = "得分待确认"
    case lossStage = "得失分点待确认"
    case complete = "已核对"
    case nonPoint = "不计分"
}

struct PointReasonSuggestion: Equatable {
    let entry: StrokeReview
    let evidence: String
    var time: Double?
}

struct PointReasonProposal: Identifiable {
    let rally: Rally
    let suggestion: PointReasonSuggestion
    var id: UUID { rally.id }
}

@MainActor
final class StudioModel: ObservableObject {
    static let timelineEventOperation = "扫描关键事件"
    static let highlightSearchOperation = "正在找精彩球"
    static let highlightIndexOperation = "预扫画面"

    private struct TimelineEventScan: Codable, Sendable {
        // Missing in older projects. Keep their timeline inspectable until the next analysis.
        static let currentVersion = 7
        var detectorVersion: Int? = Self.currentVersion
        let table: TableCorners
        let ranges: [AnalysisRange]
        let gameStarts: [Double]
        let turns: Int
        let sensitivity: Double
        let events: [TimelineEvent]
        var endingFlights: [EndingFlight]?
        var coordinated: [AnalysisRange]?
        var reaches: [AnalysisRange]?
        var individual: [AnalysisRange]?
        var isolatedImpacts: Set<TimelineEvent.Key>?
        var decisions: [TimelineEvent.Key: RallyReconstruction.Decision] = [:]
    }

    @Published private(set) var source: URL?
    @Published private(set) var page: StudioPage = .importVideo
    private(set) var resumePage: StudioPage = .selectRanges
    @Published private(set) var duration = 0.0
    @Published private(set) var crop = FrameCrop.full
    @Published private(set) var position = 0.0
    @Published private(set) var rallies: [Rally] = [] {
        didSet { cachedReasonFrequency = nil }
    }
    private var inactiveRallies: [Rally] = []
    @Published private(set) var clipMode: ClipMode = .highlights
    @Published var editorPane: EditorPane = .rallies
    @Published private(set) var analysisRanges: [AnalysisRange] = [] {
        didSet { selectedRangeClock = VideoRangeClock(analysisRanges) }
    }
    private var selectedRangeClock: VideoRangeClock?
    @Published private(set) var rangeStart: Double?
    @Published private(set) var focusedRangeStart: Double?
    @Published private(set) var scoreboard = Scoreboard(format: .bestOfThree, onlyConfirmedPoints: true) {
        didSet { cachedReasonFrequency = nil }
    }
    @Published private var playerNameDrafts: [MatchSide: String] = [:]
    @Published private(set) var supplementsScore = false
    @Published private(set) var calibrationRequest: UUID?
    private(set) var calibrationAction: CalibrationAction = .scorePoints
    @Published private(set) var pendingExportReview: ScoreExportReview?
    @Published var clipExportDraft: ClipCropDraft?
    @Published private(set) var scoringTable: TableCorners?
    @Published private(set) var matchReview: MatchReviewReceipt?
    @Published private(set) var matchReviewFinished: UUID?
    @Published private(set) var coverageReviewReady: UUID?
    @Published var selectedID: UUID?
    @Published private(set) var reviewGameStart: Double = 0
    @Published var timelineWindow: AnalysisRange?
    @Published private(set) var foldsRallyTimeline = false
    @Published private var timelineEventScan: TimelineEventScan?
    @Published private(set) var reconstruction = RallyReconstruction()
    @Published var autoAdvanceReview = true
    @Published private(set) var projectURL: URL?
    @Published private var projectTitleOverride: String?
    @Published private(set) var serveStudy = ServeStudySettings()
    @Published private(set) var serveReviewGroups: [ServeReviewGroup] = []
    @Published private(set) var techniqueMontage: [TechniqueMontageItem] = []
    @Published var highlightFocus = HighlightFocus.exchange
    @Published private var coverageCandidates: [Double: [Rally]] = [:]
    @Published var sensitivity = 0.50 {
        didSet { if oldValue != sensitivity { rebuildEvents() } }
    }
    @Published var rallyGap = RallyDetector.defaultRallyGap {
        didSet { if oldValue != rallyGap { rebuildEvents() } }
    }
    @Published var reactionSeconds = Rally.defaultReactionSeconds
    @Published var useVideoForRallies = true
    @Published var useVisualServeDetection = false
    @Published private(set) var operation: String?
    @Published private(set) var progress = 0.0
    @Published private(set) var status = ""
    @Published private(set) var exportedFile: URL?
    @Published private(set) var playbackReady = false
    @Published private(set) var playbackFailure: String?
    @Published private(set) var isPlaying = false
    @Published private(set) var previewingGap: AnalysisRange?
    @Published private(set) var pausedGap: AnalysisRange?
    var currentGap: AnalysisRange? { previewingGap ?? pausedGap }
    @Published private(set) var isPreviewingRallies = false
    // The switch belongs to the editor session, not to a particular AVPlayer seek.
    enum Autoplay: CaseIterable {
        case all, checked, highlights, exceptional

        var starsOnly: Bool { self == .highlights || self == .exceptional }
    }
    @Published private(set) var autoplay: Autoplay?
    @Published private(set) var isAutoplaying = false
    @Published private(set) var isRallyPreviewPaused = false
    @Published private(set) var playbackRate: Float = 1
    @Published var errorMessage: String?
    @Published private var undoStack: [EditSnapshot] = []
    @Published private var redoStack: [EditSnapshot] = []

    let player = AVPlayer()
    private var observer: PlayerTimeObservation?
    private var itemStatusObservation: NSKeyValueObservation?
    private var transportObservation: NSKeyValueObservation?
    private(set) var playbackID = UUID()
    private var continuingThroughRanges = false
    private var previewEnd: CMTime?
    private var previewRallyID: UUID?
    private var rallyPlaybackRate: Float {
        guard let previewRallyID, let rally = rallies.first(where: { $0.id == previewRallyID }) else { return playbackRate }
        return playbackRate * Float(rally.speed.rawValue)
    }
    private var previewRequest: UUID?
    private var remainingPreviewRallies: ArraySlice<Rally> = []
    private var job: Task<Void, Never>?
    private var videoInfo: VideoInfo?
    private var scoringGame: Double?
    private var coverageGame: Double?
    private var rejectedRallies: [RallyExclusion] = []
    private var lastAnalysisUsedVideo: Bool?
    private var checkedOpeningRanges: [AnalysisRange] = []
    private var sourceBookmark: Data?
    private var autosaveTask: Task<Void, Never>?
    private var lastSavedProject: Data?
    private var cachedReasonFrequency: ReasonFrequency?
    private var attemptedRecovery = false
    private var savedSeek: Double?
    struct RecentProject: Identifiable {
        let id: URL
        let pinID: String
        let title: String
        let filename: String
        let players: String?
        let continuation: String
        let reasons: ReasonFrequency.Sample
        let mode: ClipMode
        let rallies: Int
        let ranges: [AnalysisRange]
        let date: Date
    }
    @Published private(set) var recentProjects: [RecentProject] = [] {
        didSet { cachedReasonFrequency = nil }
    }
    @Published var presentingImporter = false
    private var libraryID: UUID? = UUID()

    // Reserve the destination before awaiting video metadata. Two different
    // projects may use the same recording, so never lock the video itself.
    private static let windows = NSHashTable<StudioModel>.weakObjects()
    private(set) weak var projectWindow: NSWindow?
    private var pendingFiles = Set<URL>()
    private var closed = false

    func attachProjectWindow(_ window: NSWindow) {
        projectWindow = window
        closed = false
        Self.windows.add(self)
    }

    func closeProjectWindow() {
        saveRecovery()
        closed = true
        Self.windows.remove(self)
        autosaveTask?.cancel()
        autosaveTask = nil
        pausePlayback()
        job?.cancel()
    }

    private func owner(of files: Set<URL>) -> StudioModel? {
        guard projectWindow != nil else { return nil }
        return Self.windows.allObjects.first { other in
            guard other !== self, other.projectWindow != nil else { return false }
            let current = [other.projectURL, other.currentProjectHistoryID].compactMap { $0?.resolvingSymlinksInPath() }
            return !files.isDisjoint(with: other.pendingFiles) || !files.isDisjoint(with: current)
        }
    }

    private var writesLastProject: Bool { projectWindow?.isMainWindow ?? true }

    private var historyFolder: URL { recoveryURL.deletingPathExtension().appendingPathExtension("history").resolvingSymlinksInPath() }

    var projectTitle: String? {
        projectTitleOverride ?? (projectURL ?? source)?.deletingPathExtension().lastPathComponent
    }

    var currentProjectHistoryID: URL? {
        source.map { historyURL(source: $0, saved: projectURL, id: libraryID) }
    }

    private func historyURL(source: URL, saved: URL?, id: UUID?) -> URL {
        let key = saved?.standardizedFileURL.path ?? id?.uuidString ?? source.standardizedFileURL.path
        let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return historyFolder.appendingPathComponent(name + ".rallyproject")
    }

    func loadProjectHistory() {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: historyFolder, withIntermediateDirectories: true)
            if let data = try? Data(contentsOf: recoveryURL),
               let old = try? JSONDecoder().decode(Project.self, from: data) {
                let target = historyURL(source: old.source, saved: old.savedFile, id: old.libraryID)
                if !fm.fileExists(atPath: target.path) { try data.write(to: target, options: .atomic) }
            }
            let files = try fm.contentsOfDirectory(at: historyFolder, includingPropertiesForKeys: [.contentModificationDateKey])
            recentProjects = files.compactMap { file in
                guard let data = try? Data(contentsOf: file),
                      let p = try? JSONDecoder().decode(Project.self, from: data) else { return nil }
                let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                let board = p.edit.scoreboard
                let players = board.leftName == "选手 A" && board.rightName == "选手 B" ? nil :
                    "\(board.leftName) vs \(board.rightName)"
                let continuation: String
                switch p.page == .importVideo ? p.resumePage : p.page {
                case .importVideo, .selectRanges: continuation = "继续选段"
                case .cropFrame: continuation = "继续裁剪"
                case .markGames: continuation = "继续分局"
                case .editor:
                    if p.edit.mode == .allRallies,
                       let index = board.games.firstIndex(where: { $0.id == p.reviewGame }) {
                        continuation = "继续第\(index + 1)局"
                    } else { continuation = "继续剪辑" }
                }
                return RecentProject(id: file.resolvingSymlinksInPath(), pinID: p.libraryID?.uuidString ?? file.lastPathComponent,
                                     title: p.displayTitle, filename: p.source.lastPathComponent, players: players,
                                     continuation: continuation,
                                     reasons: ReasonFrequency.Sample(board: board, clips: p.edit.rallies),
                                     mode: p.edit.mode, rallies: p.edit.rallies.count, ranges: p.edit.ranges, date: date ?? .distantPast)
            }.sorted { $0.date > $1.date }
        } catch { finish(error) }
    }

    func serveLibrarySamples() -> [ServeLibrarySample] {
        var samples: [ServeLibrarySample] = []
        var seen: Set<UUID> = []
        if let source, let projectTitle {
            samples += Self.serveSamples(rallies: rallies, board: scoreboard, source: source,
                                         project: projectTitle, savedIDs: Set(serveReviewGroups.flatMap(\.rallies)))
            seen.formUnion(rallies.map(\.id))
        }
        for recent in recentProjects {
            guard let data = try? Data(contentsOf: recent.id),
                  let project = try? JSONDecoder().decode(Project.self, from: data) else { continue }
            let source = (try? project.locateSource()) ?? project.source
            let fromProject = Self.serveSamples(rallies: project.edit.rallies, board: project.edit.scoreboard,
                                               source: source, project: recent.title,
                                               savedIDs: Set((project.serveReviewGroups ?? []).flatMap(\.rallies)))
            samples += fromProject.filter { !seen.contains($0.id) }
            seen.formUnion(project.edit.rallies.map(\.id))
        }
        return samples
    }

    func highlightLibrary() async -> [HighlightLibraryClip] {
        let activeID = currentProjectHistoryID
        let projects = recentProjects.lazy.filter { $0.id != activeID }.compactMap { try? self.readProject(at: $0.id) }
        let active = try? projectSnapshot(savedFile: projectURL)
        var allProjects = active.map { [$0] } ?? []
        allProjects.append(contentsOf: projects)
        var library: [HighlightLibraryClip] = []
        var seen: Set<HighlightLibraryClip.ID> = []
        var recordedDates: [URL: Date] = [:]
        for project in allProjects {
            guard !Task.isCancelled else { return [] }
            let edit = project.edit
            let highlights = edit.rallies.filter { rally in
                !rally.excludedAsDuplicate && rally.highlightReview != false &&
                    (rally.highlightReview == true || rally.starRating != nil ||
                     (edit.mode == .highlights && rally.included && rally.hasVisualHighlightEvidence))
            }
            guard !highlights.isEmpty, let url = try? project.locateSource() else { continue }
            let source = url.resolvingSymlinksInPath().standardizedFileURL
            let board = edit.scoreboard
            if recordedDates[source] == nil {
                recordedDates[source] = await VideoInfo.recordingDate(source) ?? .distantFuture
            }
            let date: Date? = recordedDates[source].flatMap { $0 == .distantFuture ? nil : $0 }
            for rally in highlights {
                let range = AnalysisRange(start: rally.start, end: rally.end)
                guard range.start.isFinite, range.end.isFinite, range.start >= 0, range.duration > 0 else { continue }
                let crop = edit.crop.framed(rally.framing ?? board.gameFraming(for: rally), preserving: board.sourceRegion)
                let clip = ClipCropDraft(id: rally.id, source: source, turns: board.turns, range: range,
                                         crop: crop, leveling: board.leveling, clipSpeed: rally.speed)
                let mark = rally.highlightStars == 2 ? "非常精彩" : rally.starRating.map { "\($0) 星" } ??
                    (rally.highlightReview == true ? "已确认" : "自动候选")
                let item = HighlightLibraryClip(clip: clip, project: project.displayTitle, recordedAt: date, mark: mark)
                if seen.insert(item.id).inserted { library.append(item) }
            }
        }
        return library.sorted {
            ($0.timelineDate, $0.clip.source.path, $0.clip.range.start, $0.clip.range.end) <
                ($1.timelineDate, $1.clip.source.path, $1.clip.range.start, $1.clip.range.end)
        }
    }

    func requestHighlightLibraryExport(_ entries: [HighlightLibraryClip]) {
        guard operation == nil, !entries.isEmpty else { return }
        let clips = entries.map(\.clip)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.canCreateDirectories = true
        panel.begin(suggesting: "精彩球集锦-\(clips.count)段.mp4") { [weak self] response in
            guard response == .OK, let destination = panel.url else { return }
            Task { @MainActor in self?.exportHighlightLibrary(clips, to: destination) }
        }
    }

    private func exportHighlightLibrary(_ clips: [ClipCropDraft], to destination: URL) {
        guard operation == nil else { return }
        let path = destination.standardizedFileURL.resolvingSymlinksInPath()
        guard !clips.contains(where: { $0.source.standardizedFileURL.resolvingSymlinksInPath() == path }) else {
            errorMessage = "请选择其他文件名，避免覆盖原录像。"
            return
        }
        pausePlayback()
        operation = "导出精彩球集锦"
        progress = 0
        status = ""
        exportedFile = nil
        job = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try await ClipExporter.exportHighlightLibrary(clips, to: destination) { [weak self] fraction in
                    await self?.setProgress(fraction)
                }
                await self?.finishExport(destination)
            } catch { await self?.endOperation(error) }
        }
    }

    func libraryReviewGroups() -> [ServeReviewGroup] {
        var groups = serveReviewGroups
        var seen = Set(groups.map(\.id))
        for recent in recentProjects where recent.id != currentProjectHistoryID {
            guard let project = try? readProject(at: recent.id) else { continue }
            groups += (project.serveReviewGroups ?? []).filter { seen.insert($0.id).inserted }
        }
        return groups
    }

    func saveServeReviewGroup(_ title: String, ids: [UUID]) {
        guard operation == nil else { return }
        let valid = Set(serveStudyClips().map(\.id))
        let requested = Set(ids)
        let clips = rallies.filter { valid.contains($0.id) && requested.contains($0.id) }.map(\.id)
        guard !clips.isEmpty else { return }
        if !serveReviewGroups.contains(where: { $0.title == title && $0.rallies == clips }) {
            serveReviewGroups.insert(ServeReviewGroup(title: title, rallies: clips), at: 0)
            scheduleRecovery()
        }
        status = "已存到发球库「\(title)」· \(clips.count) 段"
    }

    func serveStudyClips() -> [ServeStudyClip] {
        guard let source, let projectTitle else { return [] }
        let samples = Self.serveSamples(rallies: rallies, board: scoreboard, source: source,
                                        project: projectTitle, includePending: true)
        let byID = Dictionary(uniqueKeysWithValues: samples.map { ($0.id, $0) })
        return selectedGames.enumerated().flatMap { game, mark in
            rallies(in: mark).enumerated().compactMap { number, rally in
                guard let sample = byID[rally.id], sample.start < sample.end else { return nil }
                return ServeStudyClip(sample: sample, game: game + 1, number: number + 1,
                                      navigationStart: navigationOffset(at: sample.start),
                                      crop: crop.framed(rally.framing ?? scoreboard.gameFraming(for: rally), preserving: nil))
            }
        }
    }

    func setServeStudy(_ study: ServeStudySettings, projectID: URL) {
        guard currentProjectHistoryID == projectID, study != serveStudy else { return }
        serveStudy = study
        scheduleRecovery()
    }

    func montageCandidates() -> [TechniqueMontageCandidate] {
        guard let source else { return [] }
        let sourceScore = leveledSourceScore
        var board = scoreboard
        let perspective = board.markedPlayer ?? .left
        board.featuredPlayer = perspective
        return selectedGames.enumerated().flatMap { game, mark in
            let clips = rallies(in: mark)
            let spans = selectedSpans(for: mark)
            return clips.enumerated().compactMap { number, rally -> TechniqueMontageCandidate? in
                guard canExportRally(rally) else { return nil }
                let won = board.award(for: rally).flatMap { point -> Bool? in
                    guard !point.automatic, !board.isNonPoint(rally) else { return nil }
                    return point.winner == perspective
                }
                let technique = won.flatMap { board.recordedTechnique(for: rally, won: $0) }
                // Allow handles outside the cut, never across an adjacent rally or a range boundary.
                let original = AnalysisRange(start: rally.start, end: rally.end)
                let span = spans.first { $0.start <= rally.start && rally.end <= $0.end } ?? original
                let before = number > 0 ? clips[number - 1].end : span.start
                let after = number + 1 < clips.count ? clips[number + 1].start : span.end
                let limits = AnalysisRange(start: min(rally.start, max(rally.start - 5, before, span.start)),
                                           end: max(rally.end, min(rally.end + 5, after, span.end)))
                let draft = ClipCropDraft(id: rally.id, source: source, turns: board.turns,
                                          range: original,
                                          crop: crop.framed(rally.framing ?? scoreboard.gameFraming(for: rally), preserving: sourceScore),
                                          leveling: board.leveling, exportLimits: limits, clipSpeed: rally.speed)
                return TechniqueMontageCandidate(draft: draft, game: game + 1, number: number + 1,
                                                 won: won, technique: technique)
            }
        }
    }

    func addToMontage(_ ids: Set<UUID>) {
        guard let project = currentProjectHistoryID, !ids.isEmpty else { return }
        let existing = Set(techniqueMontage.map(\.originalID))
        let additions = rallies.filter { ids.contains($0.id) && !existing.contains($0.id) && canExportRally($0) }
        guard additions.count == ids.subtracting(existing).count else {
            errorMessage = "有回合需要先确认剪点，本次未加入。"
            return
        }
        setTechniqueMontage(techniqueMontage + additions.map { TechniqueMontageItem(id: $0.id) }, projectID: project)
    }

    func setTechniqueMontage(_ items: [TechniqueMontageItem], projectID: URL) {
        guard currentProjectHistoryID == projectID, items != techniqueMontage else { return }
        techniqueMontage = items
        scheduleRecovery()
    }

    func montageExportClips(_ items: [TechniqueMontageItem]) -> [Rally] {
        let candidates = Dictionary(uniqueKeysWithValues: montageCandidates().map { ($0.id, $0) })
        let originals = Dictionary(uniqueKeysWithValues: rallies.map { ($0.id, $0) })
        return items.compactMap { item in
            guard let candidate = candidates[item.originalID], var rally = originals[item.originalID] else { return nil }
            let clip = candidate.draft(for: item)
            rally.id = item.id
            rally.start = clip.range.start
            rally.end = clip.range.end
            rally.clipSpeed = clip.clipSpeed
            rally.included = true
            return rally
        }
    }

    func requestMontageExport(_ items: [TechniqueMontageItem], projectID: URL) {
        guard currentProjectHistoryID == projectID else { return }
        let clips = montageExportClips(items)
        guard !clips.isEmpty, clips.count == items.count else {
            errorMessage = "剪辑池有回合不可用，请核对后重新导出。"
            return
        }
        chooseExportDestination(.combined, selection: clips, preserveOrder: true)
    }

    private static func serveSamples(rallies: [Rally], board: Scoreboard, source: URL,
                                     project: String, includePending: Bool = false,
                                     savedIDs: Set<UUID> = []) -> [ServeLibrarySample] {
        func name(_ side: MatchSide) -> String { side == .left ? board.leftName : board.rightName }
        let byGame = Dictionary(grouping: rallies) { board.gameID(at: $0.pointTime) }
        let turns = byGame.values.reduce(into: [UUID: Scoreboard.ServiceTurn]()) { result, clips in
            result.merge(board.serviceTurns(in: clips)) { first, _ in first }
        }
        return rallies.compactMap { rally in
            let saved = savedIDs.contains(rally.id)
            guard (includePending || saved || rally.isBoundaryConfirmed), !rally.excludedAsDuplicate,
                  !board.isNoServeSegment(rally) else { return nil }
            let award = board.award(for: rally)
            let winner = award.flatMap { $0.automatic ? nil : $0.winner }
            let review = winner.flatMap { award?.strokeReviews?[$0.opposite.rawValue] }
            let popup = review?.stroke == .receive && review?.scenario.map(ReviewStroke.canonicalScenario) == ReviewStroke.receivePopup
            let turn = turns[rally.id]
            let annotated = serverFromTechnique(award, rally: rally)
            let preferredTurn = turn?.source == "按比分推算" ? nil : turn
            let server = preferredTurn?.player ?? annotated ?? turn?.player
            guard includePending || saved || server != nil else { return nil }
            let origin = preferredTurn?.source ?? (annotated != nil ? "按拍次标注" : turn?.source ?? "")
            return ServeLibrarySample(id: rally.id, server: server.map(name) ?? "发球方待定", receiver: server.map { name($0.opposite) } ?? "接发方待定",
                                      project: project, source: source, start: rally.start, end: rally.end,
                                      turns: board.turns, note: rally.serveReceiveNote, popupLoss: popup,
                                      serverSource: origin, serverSide: server, leveling: board.leveling)
        }
    }

    private static func serverFromTechnique(_ award: PointAward?, rally: Rally) -> MatchSide? {
        guard let award, !award.automatic else { return nil }
        let hints = Set([MatchSide.left, .right].compactMap { side -> MatchSide? in
            let stroke = award.strokeReviews?[side.rawValue]?.stroke ??
                (side != award.winner ? rally.lossStage.map(ReviewStroke.from) : nil)
            switch stroke {
            case .serve: return side
            case .receive, .opponentServe: return side.opposite
            default: return nil
            }
        })
        return hints.count == 1 ? hints.first : nil
    }

    private func activeServeNote(for rally: Rally) -> ServeReceiveNote? {
        var note = rally.serveReceiveNote
        if note?.server != nil, let game = scoreboard.games.last(where: { $0.start <= rally.pointTime }),
           scoreboard.serviceTurns(in: rallies(in: game))[rally.id]?.supersedesEarlierEdit == true {
            note?.server = nil
        }
        return note
    }

    func servePlaybackSample(for rally: Rally) -> ServeLibrarySample? {
        guard let source else { return nil }
        return ServeLibrarySample(id: rally.id, server: "", receiver: "", project: "", source: source,
                                  start: rally.start, end: rally.end, turns: scoreboard.turns,
                                  note: activeServeNote(for: rally), popupLoss: false, serverSource: "", leveling: scoreboard.leveling)
    }

    private let recoveryURL: URL
    private var highlightCache: URL {
        recoveryURL.deletingLastPathComponent().appending(path: "VideoMotionCache", directoryHint: .isDirectory)
    }

    var selection: Rally? { rallies.first { $0.id == selectedID } }
    // A new score belongs to its draft until the whole edit is confirmed.
    struct DraftScore: Equatable {
        let origin: Double
        private(set) var point: PointAward

        init?(id: UUID, replacing old: Self?, suggestedTime: Double, winner: MatchSide,
              player: MatchSide, reason: StrokeReview?) {
            if let reason {
                let won = player == winner
                guard ReviewStroke.stages(won: won).contains(reason.stroke), reason.complete(won: won) else { return nil }
            }
            origin = old?.origin ?? suggestedTime
            point = PointAward(id: id, time: old?.point.time ?? suggestedTime, winner: winner, automatic: false,
                               strokeReviews: reason.map { [player.rawValue: $0] }, timingEdited: true)
        }

        func track(in range: AnalysisRange) -> JunctionReview.ScoreTrack {
            let latest = range.end - min(0.09, range.duration / 3)
            return .init(origin: origin, point: point, range: range, latest: max(point.time, latest))
        }

        func moving(to time: Double, in range: AnalysisRange) -> Self {
            guard time.isFinite else { return self }
            var next = self
            next.point.time = track(in: range).target(time)
            return next
        }
    }

    struct TwoRallyPreview: Equatable {
        let clip: Rally
        let cut: Double
        let award: PointAward?
        let following: Rally?
        let followingAward: PointAward?
        private(set) var splitNeighbourID: UUID?
        private(set) var addedID: UUID?
        private struct SplitCue: Equatable {
            let origin: Double
            var time: Double
        }
        private var chosenFirst: Bool?
        private var cues: [Bool: SplitCue] = [:]
        private var newScores: [Bool: DraftScore] = [:]
        var hasNewScores: Bool { !newScores.isEmpty }
        private(set) var firstEnd: Double
        private(set) var secondStart: Double

        enum Playback { case first, second, both, junction }

        init?(clip: Rally, cut: Double, award: PointAward?, splitNeighbourID: UUID? = nil) {
            guard !clip.excludedAsDuplicate, cut.isFinite,
                  cut >= clip.start + Rally.minimumLength, cut <= clip.end - Rally.minimumLength else { return nil }
            self.clip = clip
            self.cut = cut
            self.splitNeighbourID = splitNeighbourID
            addedID = UUID()
            self.award = award
            following = nil
            followingAward = nil
            firstEnd = cut
            secondStart = cut
        }

        init?(first: Rally, second: Rally, board: Scoreboard) {
            guard first.end <= second.start, first.duration >= Rally.minimumLength - 0.000001,
                  second.duration >= Rally.minimumLength - 0.000001 else { return nil }
            clip = first
            following = second
            award = board.award(for: first)
            followingAward = board.award(for: second)
            cut = first.end
            firstEnd = first.end
            secondStart = second.start
        }

        var end: Double { following?.end ?? clip.end }
        var hasChanges: Bool { firstEnd != clip.end || secondStart != following?.start }
        var first: AnalysisRange { AnalysisRange(start: clip.start, end: firstEnd) }
        var second: AnalysisRange { AnalysisRange(start: secondStart, end: end) }
        var skipped: Double { secondStart - firstEnd }

        // Splitting has one original cut. A junction has two saved edges.
        func originalEdge(first: Bool) -> Double {
            guard let following else { return cut }
            return first ? clip.end : following.start
        }

        // Until the user picks a side, follow the original timestamp. A point in
        // the discarded gap has no owner and cannot be silently reassigned.
        var splitOwner: Bool? {
            guard following == nil, let award else { return nil }
            // Adding a second score pins the original to the opposite half.
            if let scored = newScores.keys.first { return !scored }
            if let chosenFirst { return chosenFirst }
            if clip.start <= award.time && award.time < firstEnd { return true }
            if secondStart <= award.time && award.time < clip.end { return false }
            return nil
        }

        var splitScoreTrack: JunctionReview.ScoreTrack? {
            guard let owner = splitOwner, var point = award else { return nil }
            let range = owner ? first : second
            let cue = cues[owner]
            if let time = cue?.time, time != point.time {
                point.time = time
                point.timingEdited = true
            }
            guard range.start <= point.time && point.time < range.end else { return nil }
            let latest = range.end - min(0.09, range.duration / 3)
            return .init(origin: cue?.origin ?? point.time, point: point, range: range,
                         latest: max(point.time, latest))
        }

        func keepingSplitPoint(first owner: Bool) -> Self {
            guard following == nil, let award, newScores[owner] == nil else { return self }
            var next = self
            next.chosenFirst = owner
            let range = owner ? first : second
            if let cue = cues[owner], range.start <= cue.time && cue.time < range.end { return next }
            let time: Double
            if range.start <= award.time && award.time < range.end {
                time = award.time
            } else {
                time = suggestedCue(in: range)
            }
            next.cues[owner] = SplitCue(origin: time, time: time)
            return next
        }

        func movingSplitPoint(to time: Double) -> Self {
            guard time.isFinite, let owner = splitOwner, let track = splitScoreTrack else { return self }
            let target = track.target(time)
            guard target != track.point.time else { return self }
            var next = keepingSplitPoint(first: owner)
            next.cues[owner]?.time = target
            return next
        }

        private func suggestedCue(in range: AnalysisRange) -> Double {
            let hit = clip.detectedImpacts.last { range.start <= $0 && $0 < range.end }
            let latest = range.end - min(0.09, range.duration / 3)
            return min(latest, hit.map { $0 + 0.18 } ?? (range.start + range.duration * 0.75))
        }

        func newScoreTrack(first front: Bool) -> JunctionReview.ScoreTrack? {
            newScores[front]?.track(in: front ? first : second)
        }

        var splitPoints: [PointAward] {
            [splitScoreTrack?.point ?? award, followingAward, newScores[true]?.point, newScores[false]?.point]
                .compactMap { $0 }
        }

        func recordingSplitPoint(first front: Bool, winner: MatchSide, player: MatchSide,
                                 reason: StrokeReview?) -> Self {
            guard let addedID, !removesPoint, splitOwner != front else { return self }
            let id = front == originalIsFirst ? clip.id : addedID
            guard let score = DraftScore(id: id, replacing: newScores[front],
                                         suggestedTime: suggestedCue(in: front ? first : second),
                                         winner: winner, player: player, reason: reason) else { return self }
            var next = self
            next.newScores[front] = score
            return next
        }

        func movingNewScore(first front: Bool, to time: Double) -> Self {
            var next = self
            next.newScores[front] = newScores[front]?.moving(to: time, in: front ? first : second)
            return next
        }

        func clearingNewScore(first front: Bool) -> Self {
            var next = self
            next.newScores.removeValue(forKey: front)
            return next
        }

        // Once a score has been positioned, the trim stops at the score, not vice versa.
        private var cutLimits: ClosedRange<Double> {
            var lower = min(firstEnd, clip.start + Rally.minimumLength)
            var upper = max(secondStart, end - Rally.minimumLength)
            if chosenFirst != nil || hasNewScores {
                let original = splitScoreTrack?.point.time
                if let time = newScores[true]?.point.time ?? (splitOwner == true ? original : nil) {
                    lower = max(lower, min(firstEnd, time + 0.09))
                }
                if let time = newScores[false]?.point.time ?? (splitOwner == false ? original : nil) {
                    upper = min(upper, time)
                }
            }
            return lower...upper
        }

        func edgeRange(first: Bool) -> ClosedRange<Double> {
            if first { return cutLimits.lowerBound...secondStart }
            return firstEnd...cutLimits.upperBound
        }

        func moving(first: Bool, to time: Double) -> Self {
            guard time.isFinite else { return self }
            var next = self
            let limits = edgeRange(first: first)
            let target = min(limits.upperBound, max(limits.lowerBound, time))
            if first { next.firstEnd = target }
            else { next.secondStart = target }
            return next
        }

        func placingCut(at time: Double) -> Self {
            guard following == nil, time.isFinite else { return self }
            var next = self
            next.firstEnd = min(cutLimits.upperBound, max(cutLimits.lowerBound, time))
            next.secondStart = next.firstEnd
            return next
        }

        // A saved marker must survive inside one of the two half-open intervals.
        var removesPoint: Bool {
            if following != nil {
                // Existing points stay with their own rally, even when the gap is closed.
                return award.map { $0.time >= firstEnd } == true ||
                    followingAward.map { $0.time < secondStart } == true
            }
            return award != nil && splitScoreTrack == nil
        }
        var originalIsFirst: Bool {
            if let splitOwner { return splitOwner }
            // Keep IDs stable across trims even if neither half was scored before splitting.
            if let front = newScores[true] { return front.point.id == clip.id }
            if let back = newScores[false] { return back.point.id != clip.id }
            return clip.pointTime <= firstEnd
        }
    }

    // A review is scoped to the pairs offered by the current list. Browsing never
    // touches the project, even when the user leaves several unfinished trims.
    struct JunctionReview {
        struct Group {
            let number: Int
            var draft: TwoRallyPreview
            var checked = false
        }
        private var scoreOrigins: [UUID: Double] = [:]
        private(set) var groups: [Group]
        private(set) var index: Int
        private var previous: (index: Int, checked: Bool, edit: EditSnapshot?)?
        enum Action { case deletion, score, correction, timing, reason, server }
        private var lastAction: (kind: Action, groups: [Group], index: Int, edit: EditSnapshot)?
        var undoableAction: Action? { lastAction?.kind }

        init(groups: [Group], index: Int) {
            self.groups = groups
            self.index = index
        }

        var draft: TwoRallyPreview {
            get { groups[index].draft }
            set { groups[index].draft = newValue; lastAction = nil }
        }
        var canUndo: Bool { previous != nil }
        var pending: Int? { groups.firstIndex { $0.draft.hasChanges } }
        var isLast: Bool { index == groups.count - 1 }
        var finished: Bool { isLast && groups[index].checked && !draft.hasChanges }

        @MainActor
        mutating func move(to target: Int, in model: StudioModel) -> Bool {
            guard groups.indices.contains(target), model.isCurrentPair(groups[target].draft) else { return false }
            index = target
            return true
        }

        // A shared rally's other edge might still be a draft. Never shorten
        // that draft silently when committing or undoing its neighbour.
        func fitsNeighbours(_ pair: TwoRallyPreview, at i: Int) -> Bool {
            if i > 0, groups[i - 1].draft.following?.id == pair.clip.id,
               pair.firstEnd - groups[i - 1].draft.secondStart < Rally.minimumLength - 0.000001 { return false }
            if i + 1 < groups.count, groups[i + 1].draft.clip.id == pair.following?.id,
               groups[i + 1].draft.firstEnd - pair.secondStart < Rally.minimumLength - 0.000001 { return false }
            return true
        }

        private func retainingEdges(of old: TwoRallyPreview, on fresh: TwoRallyPreview) -> TwoRallyPreview {
            guard old.hasChanges else { return fresh }
            // Move the outermost handle first when both edges have moved past the old gap.
            if old.firstEnd > fresh.secondStart {
                return fresh.moving(first: false, to: old.secondStart).moving(first: true, to: old.firstEnd)
            }
            return fresh.moving(first: true, to: old.firstEnd).moving(first: false, to: old.secondStart)
        }

        @MainActor
        private mutating func refreshEdges(in model: StudioModel, preserveCurrent: Bool = false) {
            for i in max(0, index - 1)...min(groups.count - 1, index + 1) {
                let old = groups[i].draft
                guard let following = old.following,
                      let fresh = model.junctionPreview([old.clip.id, following.id]) else { continue }
                groups[i].draft = i == index && !preserveCurrent ? fresh : retainingEdges(of: old, on: fresh)
            }
        }

        // Splitting commits only the internal cut. Neither outer draft may be
        // silently clamped or applied when the two new rallies are created.
        func fitsSplit(_ split: TwoRallyPreview) -> Bool {
            let id = split.clip.id
            for group in groups where group.draft.hasChanges {
                let edge = group.draft
                if edge.clip.id == id, edge.firstEnd - split.secondStart < Rally.minimumLength { return false }
                if edge.following?.id == id, split.firstEnd - edge.secondStart < Rally.minimumLength { return false }
                for point in split.splitPoints {
                    let time = point.time
                    if edge.clip.id == id && time >= edge.firstEnd { return false }
                    if edge.following?.id == id && time < edge.secondStart { return false }
                }
            }
            return true
        }

        @MainActor
        func deleting(_ id: UUID, in model: StudioModel, confirmed: Bool = false)
            -> (survivor: Rally, review: Self?)? {
            guard model.selectedID == nil, model.isCurrentPair(draft), let next = draft.following,
                  id == draft.clip.id || id == next.id,
                  let offset = model.visibleRallies.firstIndex(where: { $0.id == id }) else { return nil }
            let removed = id == draft.clip.id ? draft.clip : next
            let survivor = id == draft.clip.id ? next : draft.clip
            guard confirmed || model.canDeleteImmediately(removed) else { return nil }
            model.deleteRallies([id])
            let rebuilt = rebuiltGroups(in: model, removing: id)
            // Prefer the new seam. At a boundary stay with the surviving rally.
            guard let target = rebuilt.firstIndex(where: { $0.number == offset })
                    ?? rebuilt.firstIndex(where: { $0.draft.clip.id == survivor.id || $0.draft.following?.id == survivor.id })
                    ?? rebuilt.indices.min(by: { abs(rebuilt[$0].number - offset) < abs(rebuilt[$1].number - offset) })
            else { return (survivor, nil) }
            var review = Self(groups: rebuilt, index: target)
            review.scoreOrigins = scoreOrigins
            if let edit = model.undoStack.last { review.lastAction = (.deletion, groups, index, edit) }
            return (survivor, review)
        }

        @MainActor
        mutating func undoLastAction(in model: StudioModel) -> Bool {
            guard let lastAction, model.canUndo, model.undoStack.last == lastAction.edit,
                  model.isCurrentPair(draft) else { return false }
            model.undoEdit()
            let origins = scoreOrigins
            self = Self(groups: lastAction.groups, index: lastAction.index)
            scoreOrigins = origins
            return true
        }

        // A correction belongs to this rally alone. The scoreboard projects
        // every later turn from the full game, including rows hidden by a filter.
        @MainActor
        mutating func changeServer(_ player: MatchSide?, for id: UUID, lastServe: Bool = false,
                                   in model: StudioModel) -> Bool {
            guard model.selectedID == nil, model.clipMode == .allRallies, model.isCurrentPair(draft),
                  let next = draft.following, id == draft.clip.id || id == next.id else { return false }
            let clip = id == draft.clip.id ? draft.clip : next
            guard model.scoreboard.gameID(at: clip.pointTime) == model.reviewGame.id,
                  !model.scoreboard.isNoServeSegment(clip),
                  player != nil || clip.serverOverride != nil || clip.serveReceiveNote?.server != nil else { return false }
            let rule = model.scoreboard.serviceRule(for: model.reviewGame)
            let offset = lastServe ? max(0, rule.rawValue - 1) : 0
            model.setServer(player, for: clip, offset: offset)
            rememberEdit(.server, in: model)
            return true
        }

        @MainActor
        private mutating func rememberEdit(_ kind: Action, in model: StudioModel) {
            guard let edit = model.undoStack.last else { return }
            lastAction = (kind, groups, index, edit)
            previous = nil
            refreshEdges(in: model, preserveCurrent: true)
        }

        struct ScoreTrack: Equatable {
            let origin: Double
            let point: PointAward
            let range: AnalysisRange
            let latest: Double

            func target(_ seconds: Double) -> Double {
                min(latest, max(range.start, seconds))
            }
        }

        // An immediate score edit must survive both saving and discarding trims.
        // The shared rally's other edge may still be a draft in the next group.
        func scoreTrack(for id: UUID) -> ScoreTrack? {
            guard let next = draft.following, id == draft.clip.id || id == next.id else { return nil }
            let first = id == draft.clip.id
            let clip = first ? draft.clip : next
            guard clip.isBoundaryConfirmed, let point = first ? draft.award : draft.followingAward,
                  !point.automatic else { return nil }
            var kept = clip
            let left = first ? index - 1 : index
            let right = left + 1
            if groups.indices.contains(left), groups[left].draft.following?.id == id {
                kept.start = max(clip.start, groups[left].draft.secondStart)
            }
            if groups.indices.contains(right), groups[right].draft.clip.id == id {
                kept.end = min(clip.end, groups[right].draft.firstEnd)
            }
            guard kept.duration >= Rally.minimumLength - 0.000001 else { return nil }
            let latest = min(clip.scoreTime(withinClip: clip.end), kept.scoreTime(withinClip: kept.end))
            return ScoreTrack(origin: scoreOrigins[id] ?? point.time, point: point, range: AnalysisRange(start: kept.start, end: kept.end), latest: latest)
        }

        @MainActor
        mutating func moveScore(_ track: ScoreTrack, to seconds: Double, in model: StudioModel) -> Bool {
            let id = track.point.id
            guard seconds.isFinite, model.selectedID == nil, model.clipMode == .allRallies,
                  model.isCurrentPair(draft), let next = draft.following, scoreTrack(for: id) == track,
                  let target = model.rallyScoreTime(for: id, near: track.target(seconds)),
                  target != track.point.time else { return false }
            let clip = id == draft.clip.id ? draft.clip : next
            guard model.scoreboard.gameID(at: clip.pointTime) == model.reviewGame.id else { return false }
            model.pausePlayback()
            scoreOrigins[id] = track.origin
            model.moveRallyScore(clip, to: target)
            rememberEdit(.timing, in: model)
            model.previewScoreChange(track, at: target)
            return true
        }

        // Only an explicit correction may replace a confirmed scorer. A stale
        // button or an unrelated timeline marker must never change the result.
        @MainActor
        mutating func reverseWinner(_ point: PointAward, in model: StudioModel) -> Bool {
            guard !point.automatic, model.selectedID == nil, model.clipMode == .allRallies,
                  model.isCurrentPair(draft), let next = draft.following,
                  point == draft.award || point == draft.followingAward else { return false }
            let clip = point.id == draft.clip.id ? draft.clip : next
            guard model.scoreboard.gameID(at: clip.pointTime) == model.reviewGame.id else { return false }
            let winner = point.winner.opposite
            model.pausePlayback()
            model.recordEdit {
                model.scoreboard.setWinner(winner, for: clip, automatic: false)
            }
            rememberEdit(.correction, in: model)
            let name = model.scoreboard.lineupName(winner, in: model.reviewGame)
            model.status = "已改判给\(name) · 记分时间未变，可撤销"
            return true
        }

        // Score by the chosen rally's identity, independent of the moving playhead.
        // A shared rally appears in two pairs. Refresh both without applying their trims.
        @MainActor
        mutating func recordPoint(_ choice: PicturePointDraft, reason: StrokeReview?, in model: StudioModel) -> Bool {
            guard model.selectedID == nil, model.clipMode == .allRallies,
                  model.isCurrentPair(draft), let next = draft.following,
                  choice.clipID == draft.clip.id || choice.clipID == next.id,
                  choice.player == (model.scoreboard.markedPlayer ?? choice.winner.opposite) else { return false }
            let clip = choice.clipID == draft.clip.id ? draft.clip : next
            let point = model.scoreboard.award(for: clip)
            let kind: Action
            if let point, !point.automatic {
                guard point.winner == choice.winner, let reason,
                      model.editPointReason(reason, for: point, player: choice.player) else { return false }
                kind = .reason
            } else {
                guard model.applyQuickScore(clip, winner: choice.winner, reason: reason, inferReason: false) else { return false }
                kind = .score
            }
            if model.scoreboard.award(for: clip) != point { rememberEdit(kind, in: model) }
            return true
        }

        // Carry outer drafts over by identity, never by a shifted row number.
        @MainActor
        private func rebuiltGroups(in model: StudioModel, result: Rally? = nil,
                                   splitting split: TwoRallyPreview? = nil, removing removed: UUID? = nil) -> [Group] {
            let merged = split == nil && result?.id == draft.following?.id
            let rows = model.visibleRallies
            let byFirst = Dictionary(uniqueKeysWithValues: groups.map { ($0.draft.clip.id, $0) })
            var rebuilt: [Group] = []
            for (offset, pair) in zip(rows, rows.dropFirst()).enumerated() {
                let (left, right) = pair
                guard let fresh = model.junctionPreview([left.id, right.id]) else { continue }
                var group = Group(number: offset + 1, draft: fresh)
                // A merge keeps the second ID. A newly confirmed outer edge takes
                // precedence over a neighbouring draft's older proposal for that edge.
                let oldLeft = left.id == result?.id ? (split?.clip.id ?? left.id) : left.id
                let oldRight = right.id == result?.id ? (split?.clip.id ?? (merged ? draft.clip.id : right.id)) : right.id
                if let old = byFirst[oldLeft], old.draft.following?.id == oldRight {
                    group.checked = old.checked
                    group.draft = retainingEdges(of: old.draft, on: fresh)
                    if merged, right.id == result?.id, right.start != draft.clip.start {
                        group.draft = fresh.moving(first: true, to: old.draft.firstEnd)
                    }
                    if merged, left.id == result?.id, left.end != draft.following?.end {
                        group.draft = fresh.moving(first: false, to: old.draft.secondStart)
                    }
                } else if let result, split == nil, !merged, result.id != draft.clip.id {
                    // An insertion leaves the adjacent cuts pending on the two new seams.
                    if left.id == draft.clip.id && right.id == result.id {
                        group.draft = fresh.moving(first: true, to: draft.firstEnd)
                    } else if left.id == result.id && right.id == draft.following?.id {
                        group.draft = fresh.moving(first: false, to: draft.secondStart)
                    }
                } else if let removed {
                    // The two surviving handles were in different groups before deletion.
                    if let before = byFirst[left.id]?.draft, before.following?.id == removed {
                        group.draft = group.draft.moving(first: true, to: before.firstEnd)
                    }
                    if let after = byFirst[removed]?.draft, after.following?.id == right.id {
                        group.draft = group.draft.moving(first: false, to: after.secondStart)
                    }
                }
                rebuilt.append(group)
            }
            return rebuilt
        }

        @MainActor
        func resuming(after result: Rally, splitting split: TwoRallyPreview? = nil, in model: StudioModel) -> Self? {
            let rebuilt = rebuiltGroups(in: model, result: result, splitting: split)
            let merged = split == nil && result.id == draft.following?.id
            if let split {
                let firstID = split.originalIsFirst ? split.clip.id : result.id
                let secondID = split.originalIsFirst ? result.id : split.clip.id
                guard let seam = rebuilt.firstIndex(where: {
                    $0.draft.clip.id == firstID && $0.draft.following?.id == secondID
                }) else { return nil }
                return Self(groups: rebuilt, index: seam)
            }
            let preferred = merged ? result.id : draft.clip.id
            guard let target = rebuilt.firstIndex(where: { $0.draft.clip.id == preferred })
                    ?? rebuilt.firstIndex(where: { $0.draft.following?.id == result.id }) else { return nil }
            return Self(groups: rebuilt, index: target)
        }

        @MainActor
        mutating func confirm(in model: StudioModel) -> Bool {
            guard model.isCurrentPair(draft), !model.conflictsWithScore(draft),
                  fitsNeighbours(draft, at: index),
                  isLast || model.isCurrentPair(groups[index + 1].draft) else { return false }
            let changed = draft.hasChanges
            if changed && !model.confirmJunction(draft, continuing: true) { return false }
            lastAction = nil
            previous = (index, groups[index].checked, changed ? model.undoStack.last : nil)
            groups[index].checked = true
            if changed { refreshEdges(in: model) }
            if !isLast { index += 1 }
            return true
        }

        @MainActor
        mutating func undo(in model: StudioModel) -> Bool {
            guard let previous, model.isCurrentPair(groups[previous.index].draft) else { return false }
            if let edit = previous.edit {
                let pair = groups[previous.index].draft
                guard model.canUndo, model.undoStack.last == edit,
                      let first = edit.rallies.first(where: { $0.id == pair.clip.id }),
                      let second = edit.rallies.first(where: { $0.id == pair.following?.id }),
                      let original = TwoRallyPreview(first: first, second: second, board: edit.scoreboard),
                      fitsNeighbours(original, at: previous.index) else { return false }
                model.undoEdit()
            }
            index = previous.index
            groups[index].checked = previous.checked
            refreshEdges(in: model)
            self.previous = nil
            return true
        }
    }

    func splitPreview(at cut: Double) -> TwoRallyPreview? {
        guard operation == nil, let selection else { return nil }
        return TwoRallyPreview(clip: selection, cut: cut, award: scoreboard.award(for: selection))
    }

    func splitPreview(in review: JunctionReview, first: Bool, at playhead: Double) -> TwoRallyPreview? {
        let pair = review.draft
        guard let next = pair.following, isCurrentPair(pair) else { return nil }
        let clip = first ? pair.clip : next
        let inside = playhead >= clip.start + Rally.minimumLength && playhead <= clip.end - Rally.minimumLength
        return TwoRallyPreview(clip: clip, cut: inside ? playhead : clip.start + clip.duration / 2,
                               award: first ? pair.award : pair.followingAward,
                               splitNeighbourID: first ? next.id : pair.clip.id)
    }

    var canSplitSelection: Bool { splitPreview(at: position) != nil }

    var mergeSelectionIDs: Set<UUID> {
        guard let selection, let next = adjacentRally(offset: 1) else { return [] }
        return [selection.id, next.id]
    }

    var canMergeSelection: Bool { mergePair(mergeSelectionIDs) != nil }

    // Resolve against the full timeline. A filtered list may hide a third rally between the two.
    private func adjacentPair(_ ids: Set<UUID>) -> (first: Rally, second: Rally)? {
        guard operation == nil, ids.count == 2,
              let index = rallies.firstIndex(where: { ids.contains($0.id) }),
              rallies.indices.contains(index + 1) else { return nil }
        let first = rallies[index], second = rallies[index + 1]
        let end = max(first.end, second.end)
        guard ids.contains(second.id), first.start < second.start,
              !first.excludedAsDuplicate, !second.excludedAsDuplicate,
              !scoreboard.isNonPoint(first), !scoreboard.isNonPoint(second),
              scoreboard.gameID(at: first.start) == scoreboard.gameID(at: end.nextDown),
              analysisRanges.isEmpty || analysisRanges.contains(where: { $0.start <= first.start && end <= $0.end }) else { return nil }
        return (first, second)
    }

    func mergePair(_ ids: Set<UUID>) -> (first: Rally, second: Rally)? {
        guard let pair = adjacentPair(ids),
              !scoreboard.hasManualPoint(from: pair.first.start, to: max(pair.first.end, pair.second.end)) else { return nil }
        return pair
    }

    func junctionPreview(_ ids: Set<UUID>) -> TwoRallyPreview? {
        guard let pair = adjacentPair(ids) else { return nil }
        return TwoRallyPreview(first: pair.first, second: pair.second, board: scoreboard)
    }

    // Keep timing edits separate for each candidate until the user commits the merge.
    struct MergeScoring: Equatable {
        private(set) var keptID: UUID?
        private var times: [UUID: Double] = [:]

        mutating func keep(_ id: UUID) { keptID = id }

        mutating func move(_ track: JunctionReview.ScoreTrack, to time: Double) {
            guard time.isFinite, keptID == nil || keptID == track.point.id else { return }
            let target = track.target(time)
            times[track.point.id] = target == track.origin ? nil : target
        }

        func adjusted(_ original: PointAward) -> PointAward {
            guard let time = times[original.id] else { return original }
            var point = original
            point.time = time
            point.timingEdited = true
            return point
        }
    }

    struct MergePreview: Equatable {
        let first: Rally
        let second: Rally
        let firstPoint: PointAward?
        let secondPoint: PointAward?
        let span: AnalysisRange
        var ids: Set<UUID> { [first.id, second.id] }
        var junction: AnalysisRange { junction(in: span) }

        init(first: Rally, second: Rally, board: Scoreboard? = nil) {
            self.first = first
            self.second = second
            firstPoint = board?.award(for: first)
            secondPoint = board?.award(for: second)
            span = AnalysisRange(start: first.start, end: max(first.end, second.end))
        }

        func junction(in bounds: AnalysisRange) -> AnalysisRange {
            AnalysisRange(start: max(bounds.start, min(first.end, second.start) - 1.5),
                          end: min(bounds.end, max(first.end, second.start) + 1.5))
        }

        var requiresChoice: Bool { firstPoint != nil && secondPoint != nil }

        func scoreTrack(_ score: MergeScoring, in bounds: AnalysisRange) -> JunctionReview.ScoreTrack? {
            let original: PointAward?
            if let id = score.keptID {
                original = [firstPoint, secondPoint].compactMap { $0 }.first { $0.id == id }
            } else {
                original = requiresChoice ? nil : (firstPoint ?? secondPoint)
            }
            guard let original, bounds.duration > 0 else { return nil }
            let point = score.adjusted(original)
            let latest = bounds.end - min(0.09, bounds.duration / 3)
            // A legacy cue close to the cut must still be restorable without rounding.
            return .init(origin: original.time, point: point, range: bounds,
                         latest: original.time < bounds.end ? max(latest, original.time) : latest)
        }

        // Both candidates stay selectable even after trimming or switching between them.
        func edgeRange(start: Bool, track: AnalysisRange, score: MergeScoring = .init()) -> ClosedRange<Double> {
            let points = [firstPoint, secondPoint].compactMap { $0 }
            if start {
                let latest = max(span.start, min(first.end - Rally.minimumLength, second.start))
                let cue = points.map { score.adjusted($0).time }.min() ?? latest
                return track.start...max(track.start, min(latest, cue))
            }
            let earliest = min(span.end, max(first.end, second.start + Rally.minimumLength))
            let tail = points.map { original in
                let time = score.adjusted(original).time
                return time == original.time ? min(span.end, time + 0.09) : time + 0.09
            }.max() ?? earliest
            return min(track.end, max(earliest, tail))...track.end
        }

        func allows(_ bounds: AnalysisRange, in track: AnalysisRange, score: MergeScoring = .init()) -> Bool {
            edgeRange(start: true, track: track, score: score).contains(bounds.start) &&
            edgeRange(start: false, track: track, score: score).contains(bounds.end) &&
            [firstPoint, secondPoint].compactMap { $0 }.allSatisfy {
                let time = score.adjusted($0).time
                return bounds.start <= time && time < bounds.end
            }
        }
    }

    func mergePreview(_ ids: Set<UUID>) -> MergePreview? {
        guard let pair = mergePair(ids) else { return nil }
        return MergePreview(first: pair.first, second: pair.second, board: scoreboard)
    }

    func mergeTrack(for preview: MergePreview) -> AnalysisRange? {
        guard mergePreview(preview.ids) == preview,
              let left = rallyTrimLimits(for: preview.first),
              let right = rallyTrimLimits(for: preview.second) else { return nil }
        // A little context allows restoring footage outside either cut without entering another rally.
        var start = max(left.available.start, preview.span.start - 3)
        var end = max(preview.span.end, min(right.available.end, preview.span.end + 3))
        for cue in scoreboard.cues {
            if cue.time < preview.span.start { start = max(start, cue.time.nextUp) }
            if cue.time >= preview.span.end { end = min(end, cue.time) }
        }
        return AnalysisRange(start: start, end: end)
    }

    func confirmMerge(_ preview: MergePreview, bounds: AnalysisRange, score: MergeScoring = .init()) -> Rally? {
        guard let track = mergeTrack(for: preview), preview.allows(bounds, in: track, score: score),
              !scoreboard.hasManualPoint(from: bounds.start, to: bounds.end),
              let edit = mergePlayback(preview, bounds: bounds, score: score) else { return nil }
        pausePlayback()
        recordEdit {
            scoreboard = edit.board
            rallies = edit.rallies
            selectedID = edit.joined.id
        }
        status = "已合并为一球，⌘Z 可撤销。"
        return edit.joined
    }

    var frameStep: Double {
        let rate = Double(videoInfo?.geometry.frameRate ?? 30)
        return rate.isFinite && rate > 0 ? 1 / rate : 1 / 30
    }
    var includedCount: Int { rallies.count { $0.included && canExportRally($0) } }
    var showingEditor: Bool { page == .editor }
    var canContinueToCrop: Bool {
        page == .selectRanges && source != nil && operation == nil && rangeStart == nil
    }
    var canOpenGames: Bool { page == .cropFrame && videoInfo != nil && operation == nil }
    var canEnterEditor: Bool { (page == .markGames || (page == .cropFrame && clipMode == .highlights)) && videoInfo != nil && operation == nil && rangeStart == nil }
    var scopedGameSetup: Bool { page == .markGames && !analysisRanges.isEmpty }
    var usesSelectionClock: Bool {
        !analysisRanges.isEmpty && (page == .cropFrame || page == .markGames || (showingEditor && editorPane != .scope))
    }
    var navigationDuration: Double { usesSelectionClock ? analysisDuration : duration }

    var frameSelectionClock: VideoRangeClock? {
        selectedRangeClock ?? VideoRangeClock([AnalysisRange(start: 0, end: duration)])
    }

    var frameSelectionLabel: String {
        analysisRanges.isEmpty ? "原片" : "已选 \(analysisRanges.count) 段"
    }

    var calibrationFrameRanges: [AnalysisRange] {
        if calibrationAction == .reviewCoverage, let game = selectedGames.first(where: { $0.id == coverageGame }) {
            return selectedSpans(for: game)
        }
        if calibrationAction == .scorePoints, let game = selectedGames.first(where: { $0.id == scoringGame }) {
            return selectedSpans(for: game)
        }
        if calibrationAction == .reviewRallies { return selectedSpans(for: reviewGame) }
        return analysisRanges.isEmpty ? [AnalysisRange(start: 0, end: duration)] : analysisRanges
    }

    func navigationOffset(at sourceTime: Double) -> Double {
        guard usesSelectionClock else { return sourceTime }
        return selectedRangeClock?.offset(at: sourceTime) ?? sourceTime
    }

    func sourceTime(atOffset offset: Double, preferPreviousEnd: Bool = false) -> Double {
        guard usesSelectionClock else { return offset }
        return selectedRangeClock?.sourceTime(at: offset, preferPreviousEnd: preferPreviousEnd) ?? offset
    }

    func isFoldableRally(_ rally: Rally) -> Bool {
        !rally.excludedAsDuplicate && !scoreboard.isNoServeSegment(rally) && rally.end > rally.start
    }

    var canFoldRallyTimeline: Bool { rallies.contains(where: isFoldableRally) }

    var foldedRallyClock: VideoRangeClock? { foldedRallyClock(replacing: nil, with: nil) }

    func foldedRallyClock(replacing id: UUID?, with draft: AnalysisRange?) -> VideoRangeClock? {
        guard foldsRallyTimeline, showingEditor, editorPane == .rallies else { return nil }
        return VideoRangeClock(rallies.filter(isFoldableRally).map { rally in
            if rally.id == id, let draft { return draft }
            return AnalysisRange(start: rally.start, end: rally.end)
        })
    }

    func setFoldedRallyTimeline(_ folded: Bool) {
        guard operation == nil, folded != foldsRallyTimeline, !folded || canFoldRallyTimeline else { return }
        pausePlayback()
        foldsRallyTimeline = folded
        timelineWindow = nil
        guard folded, let clock = foldedRallyClock else { return }
        let time = clock.contains(position) ? position : clock.sourceTime(at: clock.offset(at: position))
        scrubTimeline(to: time)
    }

    private func boundedSourceTime(_ seconds: Double) -> Double {
        let value = min(duration,max(0,seconds))
        guard usesSelectionClock else { return value }
        for range in analysisRanges where value <= range.end { return max(range.start,value) }
        return analysisRanges.last?.end ?? value
    }

    func selectedSpans(for game: GameMark) -> [AnalysisRange] {
        let span = gameRange(game)
        guard !analysisRanges.isEmpty else { return [span] }
        return analysisRanges.compactMap {
            let a = max(span.start,$0.start), b = min(span.end,$0.end)
            return a < b ? AnalysisRange(start:a,end:b) : nil
        }
    }
    var canMarkGame: Bool {
        let start = position
        guard scoreboard.canMarkMultiple, operation == nil, navigationOffset(at: start) >= 0.5,
              navigationOffset(at: start) <= navigationDuration - 0.5,
              !scopedGameSetup || analysisRanges.contains(where: { $0.start <= start && start < $0.end }),
              !scoreboard.games.contains(where: { abs($0.start - start) < 0.5 }) else { return false }
        // Never split a clip or separate a point from its manual timestamp.
        return scoreboard.canDivide(at: start, rallies: rallies)
    }
    var selectedGames: [GameMark] {
        scoreboard.games.filter { !selectedSpans(for: $0).isEmpty }
    }

    var reviewGame: GameMark {
        let games = selectedGames
        return games.first { $0.id == reviewGameStart } ?? games.first ?? scoreboard.games[0]
    }
    var visibleRallies: [Rally] { clipMode == .allRallies ? rallies(in: reviewGame) : rallies }
    var sourceSize: CGSize { videoInfo?.geometry.rotated(scoreboard.turns).uprightBounds.size ?? .zero }
    var leveledSourceScore: SourceScoreRegion? {
        videoInfo?.geometry.rotated(scoreboard.turns).leveled(scoreboard.leveling).sourceScore
    }
    var cropSize: CGSize {
        videoInfo?.geometry.rotated(scoreboard.turns).renderSize(for: crop.preservingScore(leveledSourceScore)) ?? .zero
    }
    var canUndo: Bool { page != .importVideo && operation == nil && !undoStack.isEmpty }
    var canRedo: Bool { page != .importVideo && operation == nil && !redoStack.isEmpty }
    var liveScore: MatchScore { scoreboard.displayScore(at: position) }
    var unconfirmedScores: Int {
        unconfirmedScores(for: exportClips(ids: nil))
    }
    var pendingScoreExport: ExportMode? { pendingExportReview?.mode }
    var exportReviewNotice: String? { exportReviewNotice(for: exportClips(ids: nil)) }

    private func exportReviewNotice(for selection: [Rally]) -> String? {
        var notes: [String] = []
        let boundaries = selection.count { reviewStep(for: $0) == .boundaries }
        let scores = unconfirmedScores(for: selection)
        let stages = selection.count { reviewStep(for: $0) == .lossStage }
        if boundaries > 0 { notes.append("\(boundaries) 段剪点待确认") }
        if scores > 0 { notes.append("\(scores) 段得分待确认") }
        if (scoreboard.enabled || scoreboard.sourceRegion != nil) && stages > 0 { notes.append("\(stages) 段得失分原因待确认") }
        if clipMode == .allRallies {
            let games = Set(selection.map { scoreboard.gameID(at: $0.pointTime) })
            let ids = Set(selection.map(\.id))
            for (index, game) in scoreboard.games.enumerated() where games.contains(game.id) {
                let review = audit(for: game)
                if (review.duplicates + review.crossingBoundary).contains(where: { ids.contains($0.id) }) {
                    notes.append("第 \(index + 1) 局有疑似重复或跨局片段")
                }
                if let expected = game.expected, expected != review.confirmed {
                    notes.append("第 \(index + 1) 局与录入的局末比分有差")
                }
                let wholeGame = rallies(in: game).filter { canExportRally($0) }
                if !wholeGame.isEmpty, wholeGame.allSatisfy({ ids.contains($0.id) }) {
                    if openingCoverageGap(for: game) != nil {
                        notes.append("第 \(index + 1) 局开头有一段未检出回合")
                    } else if review.gaps.contains(where: { $0.duration >= 24 }) {
                        notes.append("第 \(index + 1) 局有较长空档待核对")
                    }
                }
            }
        }
        return notes.isEmpty ? nil : notes.joined(separator: "，")
    }

    private func unconfirmedScores(for selection: [Rally]) -> Int {
        guard scoreboard.enabled || scoreboard.sourceRegion != nil, let end = selection.map(\.end).max() else { return 0 }
        return rallies.count { $0.start < end && !scoreboard.isConfirmed($0) }
    }
    var canMarkRangeStart: Bool {
        guard operation == nil, position <= duration - AnalysisRange.minimumLength else { return false }
        guard page == .selectRanges else { return true }
        return !analysisRanges.contains { $0.end >= position && $0.start <= position + AnalysisRange.minimumLength }
    }
    var canFinishRange: Bool {
        guard let start = rangeStart, position - start >= AnalysisRange.minimumLength else { return false }
        return page != .selectRanges || !analysisRanges.contains { $0.end >= start && $0.start <= position }
    }
    var focusedAnalysisRange: AnalysisRange? {
        analysisRanges.first { $0.id == focusedRangeStart } ?? analysisRanges.first
    }
    var canDragRange: Bool { operation == nil && rangeStart == nil && duration > AnalysisRange.minimumLength }
    var analysisDuration: Double {
        analysisRanges.isEmpty ? duration : analysisRanges.reduce(0) { $0 + $1.duration }
    }
    var includedDuration: Double {
        exportDuration(for: exportClips(ids: nil))
    }
    func exportDuration(for clips: [Rally]) -> Double {
        let timeline = CMTimeRange(start: .zero, duration: CMTime(seconds: duration, preferredTimescale: 60_000))
        return ClipExporter.slices(clips, within: timeline).reduce(0) { $0 + $1.duration.seconds }
    }
    var shareResolution: CGSize {
        ShareVideo.renderSize(cropSize, aspect: crop.preservingScore(leveledSourceScore).aspect)
    }
    func exportReport(game: Double?) -> MatchAnalysis {
        MatchAnalysis(board: scoreboard, rallies: rallies, games: selectedGames, game: game)
    }

    func analysisTailDuration(game: Double?) -> Double {
        let report = exportReport(game: game)
        return Double(report.videoCardCount(board: scoreboard)) * ShareVideo.cardSeconds
    }

    init(recoveryURL: URL? = nil) {
        self.recoveryURL = recoveryURL ?? URL.applicationSupportDirectory
            .appending(path: Bundle.main.bundleIdentifier ?? "local.rallystudio.editor")
            .appending(path: "LastReview.rallyproject")
        let token = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.updatePlayhead(time) }
        }
        observer = PlayerTimeObservation(player: player, token: token)
        transportObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return }
                self.isPlaying = self.player.timeControlStatus != .paused
                if !self.isPlaying { self.finishPreviewIfReached(self.player.currentTime()) }
            }
        }
    }

    deinit {
        job?.cancel()
    }

    func goBack() {
        guard operation == nil else { return }
        pausePlayback()
        switch page {
        case .importVideo:
            break
        case .selectRanges:
            returnToImport()
        case .cropFrame:
            page = .selectRanges
            status = "拖动时间轴两端的把手来选段。"
        case .markGames:
            page = .cropFrame
            updatePlaybackCrop()
            status = ""
        case .editor:
            page = clipMode == .highlights ? .cropFrame : .markGames
            updatePlaybackCrop()
            seek(to: position)
            status = ""
        }
    }

    func returnToImport() {
        guard page != .importVideo, operation == nil else { return }
        pausePlayback()
        resumePage = page
        page = .importVideo
    }

    func continueEditing() {
        if source != nil && page == .importVideo { page = resumePage }
    }

    func openCrop() {
        guard canContinueToCrop else { return }
        pausePlayback()
        if let start = focusedAnalysisRange?.start,
           !analysisRanges.contains(where: { $0.start <= position && position < $0.end }) {
            seek(to: start)
        }
        page = .cropFrame
        status = ""
    }

    func rotateVideo(_ step: Int) {
        guard (page == .selectRanges || page == .cropFrame), operation == nil, abs(step) == 1 else { return }
        func rotatedRect(_ r: CGRect) -> CGRect {
            CGRect(x:step > 0 ? 1-r.maxY : r.minY,y:step > 0 ? r.minX : 1-r.maxX,width:r.height,height:r.width)
        }
        func rotateFraming(_ clips: inout [Rally]) {
            for index in clips.indices {
                if let framing = clips[index].framing { clips[index].framing = rotatedRect(framing) }
                clips[index].reviewSuggestion = nil
            }
        }
        recordEdit {
            scoreboard.rotationQuarterTurns = (scoreboard.turns + step + 4) % 4
            if !crop.isFullFrame { crop = FrameCrop(rect:rotatedRect(crop.rect),aspect:.free) }
            rotateFraming(&rallies)
            rotateFraming(&inactiveRallies)
            for index in scoreboard.games.indices {
                if let frame = scoreboard.games[index].framing { scoreboard.games[index].framing = rotatedRect(frame) }
            }
            if var region = scoreboard.sourceRegion {
                region.rect = rotatedRect(region.rect)
                scoreboard.sourceRegion = region
            }
        }
        updatePlaybackCrop()
    }

    func configureSourceScore(_ region: SourceScoreRegion?) {
        guard operation == nil else { return }
        recordEdit {
            if scoreboard.sourceRegion == nil && region != nil { scoreboard.enabled = false }
            scoreboard.sourceRegion = region
            supplementsScore = false
            for index in rallies.indices { rallies[index].reviewSuggestion?.sourceWinner = nil }
            for index in inactiveRallies.indices { inactiveRallies[index].reviewSuggestion?.sourceWinner = nil }
        }
        updatePlaybackCrop()
        if region != nil && !rallies.isEmpty { readSourceScore() }
    }

    func readSourceScore() {
        guard let source, scoreboard.sourceRegion != nil, operation == nil, !rallies.isEmpty else { return }
        let board = scoreboard, clips = rallies, length = duration, ranges = analysisRanges
        pausePlayback()
        operation = "读取原片比分"
        progress = 0
        job = Task.detached(priority:.userInitiated) { [weak self] in
            do {
                let readings = try await SourceScoreReader.scan(source, board: board, rallies: clips, duration: length, ranges: ranges) { [weak self] in await self?.setProgress($0) }
                try Task.checkCancellation()
                await self?.finishSourceScore(readings,clips:clips)
            } catch { await self?.endOperation(error) }
        }
    }

    private func finishSourceScore(_ readings: [UUID:MatchSide], clips: [Rally]) {
        recordEdit { scoreboard.applySourceReadings(readings,candidates:clips) }
        status = readings.isEmpty ? "没匹配到比分变化。请检查框选区域是否一直包含双方分数。" :
            "原片比分识别完成 · 匹配 " + String(readings.count) + " 球，待核对 " + String(clips.filter { scoreboard.sourceUnclear?.contains($0.id) == true && !scoreboard.isConfirmed($0) }.count) + " 球。"
        endOperation()
    }

    func setCrop(_ next: FrameCrop) {
        guard page == .cropFrame, operation == nil else { return }
        recordEdit { crop = next }
    }

    func previewVideoLeveling(_ angle: Double) {
        guard page == .cropFrame, operation == nil else { return }
        updatePlaybackCrop(previewAngle: angle)
    }

    func setVideoLeveling(_ angle: Double) {
        guard page == .cropFrame, operation == nil else { return }
        let angle = VideoLeveling.bounded(angle)
        pausePlayback()
        recordEdit { scoreboard.levelingDegrees = angle == 0 ? nil : angle }
        updatePlaybackCrop()
    }

    func setGameFraming(_ framing: CGRect?, for id: Double) {
        guard showingEditor, operation == nil, framing.map(FrameCrop.valid) ?? true,
              let index = scoreboard.games.firstIndex(where: { $0.id == id }) else { return }
        let base = crop.preservingScore(leveledSourceScore)
        let adjusted = crop.framed(framing, preserving: leveledSourceScore)
        let value = adjusted.rect == base.rect ? nil : adjusted.rect
        guard scoreboard.games[index].framing != value else { return }
        pausePlayback()
        recordEdit { scoreboard.games[index].framing = value }
        let label = "第\(selectedGameNumber(at: id))\(scoreboard.unit)"
        status = value == nil ? "\(label)已恢复整场视野。" : "已保存\(label)视野。单独调整过的回合保持原样。"
    }

    func setRallyFraming(_ framing: CGRect?, for id: UUID) {
        guard showingEditor, operation == nil, framing.map(FrameCrop.valid) ?? true,
              let index = rallies.firstIndex(where: { $0.id == id }), !rallies[index].excludedAsDuplicate else { return }
        let sourceScore = leveledSourceScore
        let base = crop.framed(scoreboard.gameFraming(for: rallies[index]), preserving: sourceScore)
        let adjusted = crop.framed(framing, preserving: sourceScore)
        pausePlayback()
        recordEdit { rallies[index].framing = framing == nil || adjusted.rect == base.rect ? nil : adjusted.rect }
        status = rallies[index].framing == nil ? "本球已恢复默认视野。" : "已保存本球视野。"
    }

    func enterEditor() {
        guard canEnterEditor else { return }
        commitPlayerNames()
        pausePlayback()
        resumePage = .editor
        page = .editor
        updatePlaybackCrop()
        if usesSelectionClock { seek(to:position); reviewGameStart = scoreboard.gameID(at:position) }
        if rallies.isEmpty {
            status = clipMode == .highlights ? "点「快速找精彩」筛选多拍相持片段。" : analysisRanges.isEmpty
                ? "使用全片。点「自动剪辑」找出回合。"
                : "已确认 \(analysisRanges.count) 段。自动剪辑会分析这些片段。"
        } else {
            status = "已应用画面设置。"
        }
    }

    func openGameSetup() {
        guard canOpenGames else { return }
        pausePlayback()
        page = .markGames
        updatePlaybackCrop()
        seek(to: analysisRanges.first?.start ?? position)
        status = ""
    }

    func setOpeningServer(_ server: MatchSide?, for game: GameMark) {
        guard page == .markGames || showingEditor, operation == nil,
              let index = scoreboard.games.firstIndex(where: { $0.id == game.id }),
              scoreboard.games[index].openingServer != server else { return }
        recordEdit { scoreboard.games[index].openingServer = server }
    }

    func setMatchKind(_ kind: MatchKind) {
        guard operation == nil, scoreboard.kind != kind else { return }
        commitPlayerNames()
        let board = scoreboard
        let original = MatchRoster(
            left: [board.leftName == defaultPlayerName(.left) ? "" : board.leftName],
            right: [board.rightName == defaultPlayerName(.right) ? "" : board.rightName]
        )
        var existing = board.roster ?? original
        if board.kind == .singles {
            existing.left = original.left + existing.left.dropFirst()
            existing.right = original.right + existing.right.dropFirst()
        }
        recordEdit {
            scoreboard.matchKind = kind == .singles ? nil : kind
            switch kind {
            case .singles:
                scoreboard.leftName = cleanPlayerName(existing.left.first ?? "", side: .left)
                scoreboard.rightName = cleanPlayerName(existing.right.first ?? "", side: .right)
            case .doubles:
                scoreboard.roster = existing
                scoreboard.leftName = doublesName(existing.left, side: .left)
                scoreboard.rightName = doublesName(existing.right, side: .right)
            case .team:
                scoreboard.roster = existing
                scoreboard.leftName = existing.leftTeam ?? "A 队"
                scoreboard.rightName = existing.rightTeam ?? "B 队"
            }
        }
    }

    func setRoster(_ roster: MatchRoster, leftTeam: String, rightTeam: String) {
        guard operation == nil, scoreboard.kind != .singles else { return }
        func cleaned(_ names: [String]) -> [String] {
            names.prefix(3).map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(12)) }
        }
        var roster = MatchRoster(left: cleaned(roster.left), right: cleaned(roster.right),
                                 leftTeam: scoreboard.roster?.leftTeam, rightTeam: scoreboard.roster?.rightTeam)
        if scoreboard.kind == .team {
            let left = leftTeam.trimmingCharacters(in: .whitespacesAndNewlines)
            let right = rightTeam.trimmingCharacters(in: .whitespacesAndNewlines)
            roster.leftTeam = cleanPlayerName(left.isEmpty ? "A 队" : left, side: .left)
            roster.rightTeam = cleanPlayerName(right.isEmpty ? "B 队" : right, side: .right)
        }
        recordEdit {
            scoreboard.roster = roster
            scoreboard.leftName = scoreboard.kind == .team
                ? (roster.leftTeam ?? "A 队") : doublesName(roster.left, side: .left)
            scoreboard.rightName = scoreboard.kind == .team
                ? (roster.rightTeam ?? "B 队") : doublesName(roster.right, side: .right)
        }
    }

    private func doublesName(_ names: [String], side: MatchSide) -> String {
        let names = names.prefix(2).filter { !$0.isEmpty }
        return names.isEmpty ? (side == .left ? "A 组" : "B 组") : names.joined(separator: " / ")
    }

    func setGameLineup(_ lineup: GameLineup?, for game: GameMark) {
        guard operation == nil, scoreboard.kind == .team,
              let index = scoreboard.games.firstIndex(where: { $0.id == game.id }) else { return }
        recordEdit { scoreboard.games[index].lineup = lineup }
    }

    func setGameLeftEnd(_ side: MatchSide?, for game: GameMark) {
        guard operation == nil,
              let index = scoreboard.games.firstIndex(where: { $0.id == game.id }) else { return }
        recordEdit { scoreboard.games[index].leftEndOverride = side }
    }

    func setServiceRule(_ rule: RaceService?, for game: GameMark) {
        guard page == .markGames || showingEditor, operation == nil,
              let index = scoreboard.games.firstIndex(where: { $0.id == game.id }),
              scoreboard.games[index].serviceRule != rule else { return }
        recordEdit { scoreboard.games[index].serviceRule = rule }
    }

    func setRaceService(_ service: RaceService) {
        guard operation == nil else { return }
        recordEdit { scoreboard.raceService = service }
    }

    func setRaceOpening(_ points: GamePoints?, for game: GameMark) {
        guard operation == nil, scoreboard.format.pointTarget != nil,
              let index = scoreboard.games.firstIndex(where: { $0.id == game.id }) else { return }
        let bounded = points.map { GamePoints(left: min(999, max(0, $0.left)), right: min(999, max(0, $0.right))) }
        if game.start == 0 {
            setOpeningScore(left: bounded?.left ?? 0, right: bounded?.right ?? 0)
        } else {
            recordEdit { scoreboard.games[index].resumePoints = bounded }
        }
    }

    func setOpeningServeTime(_ time: Double?, for game: GameMark) {
        guard page == .markGames || (showingEditor && selectedGames.first?.id == game.id),
              operation == nil, let index = scoreboard.games.firstIndex(where: { $0.id == game.id }) else { return }
        if let time, !selectedSpans(for: game).contains(where: { $0.start <= time && time < $0.end }) { return }
        guard scoreboard.games[index].openingServeTime != time else { return }
        recordEdit { scoreboard.games[index].openingServeTime = time }
    }

    private func detectionRanges(leadIn: Double = 0) -> [AnalysisRange] {
        scoreboard.games.flatMap { game in
            selectedSpans(for: game).compactMap { span in
                // A marker can land on the toss. Read the brief setup before it too.
                let opening = game.openingServeTime.flatMap { time in
                    span.start <= time && time < span.end ? time : nil
                }
                let start = max(span.start, (opening ?? span.start) - leadIn)
                return start < span.end ? AnalysisRange(start: start, end: span.end) : nil
            }
        }
    }

    private func containsSourceRange(_ range: AnalysisRange) -> Bool {
        range.start >= 0 && range.end <= duration && range.end > range.start &&
            (analysisRanges.isEmpty || analysisRanges.contains { $0.start <= range.start && range.end <= $0.end })
    }

    func includesRally(_ rally: Rally) -> Bool {
        containsSourceRange(AnalysisRange(start: rally.start, end: rally.end))
    }

    private func scopeRalliesAndScores() {
        let cuts = rallies + inactiveRallies
        let active = cuts.filter(includesRally)
        if active.map(\.id) != rallies.map(\.id) {
            rallies = active.sorted { $0.start < $1.start }
        }
        inactiveRallies = cuts.filter { !includesRally($0) }
        let allowed = Set(active.map(\.id))
        let ranges = analysisRanges
        scoreboard.scopeReview(to: allowed) { time in
            ranges.isEmpty || ranges.contains { $0.start <= time && time <= $0.end }
        }
        if let selectedID, !allowed.contains(selectedID) { self.selectedID = nil }
    }

    private var currentScan: TimelineEventScan? {
        guard let scan = timelineEventScan, scan.ranges == analysisRanges, scan.gameStarts == scoreboard.gameStarts,
              scan.turns == scoreboard.turns, scan.sensitivity == sensitivity,
              scoringTable.map({ $0 == scan.table }) ?? true else { return nil }
        return scan
    }

    var showsPreviousDetection: Bool {
        guard let scan = timelineEventScan, !rallies.isEmpty, operation == nil else { return false }
        return currentScan == nil || scan.detectorVersion != TimelineEventScan.currentVersion
    }

    var timelineEvents: [TimelineEvent]? { currentScan == nil ? nil : reconstruction.events }

    private var protectedRallies: [Rally] {
        rallies.filter {
            $0.keepsTimingOnAnalysis || $0.clipSpeed != nil || $0.highlightReview != nil || $0.starRating != nil || $0.labelColor != nil || $0.framing != nil ||
                scoreboard.isConfirmed($0) || scoreboard.isNonPoint($0)
        }
    }

    private func rebuildEvents() {
        guard let scan = currentScan else { reconstruction = RallyReconstruction(); return }
        let scopes = analysisScopes(duration: duration, ranges: analysisRanges, gameStarts: scoreboard.gameStarts)
        let lets = rallies.filter(scoreboard.isServiceLet).map { AnalysisRange(start: $0.start, end: $0.end) }
        let rechecked = rallies.filter { $0.reconstruction?.serviceStartRepair != nil && !scoreboard.isNonPoint($0) }
        reconstruction = RallyReconstruction.evaluate(scan.events, scopes: scopes, gap: rallyGap,
                                                       decisions: scan.decisions, lets: lets, recheckedCuts: rechecked)
        if let ignored = scan.isolatedImpacts {
            for index in reconstruction.events.indices where ignored.contains(reconstruction.events[index].id) {
                let reason = reconstruction.events[index].observationReason
                reconstruction.events[index].reason = reason + " 上次自动剪辑只有这一处声响可用，缺少可信的球路或第二处声响，因此未生成回合。"
            }
        }
    }

    func reviewEvent(_ event: TimelineEvent, decision: RallyReconstruction.Decision?) {
        guard operation == nil, currentScan?.events.contains(where: { $0.id == event.id }) == true else { return }
        timelineEventScan?.decisions[event.id] = decision
        rebuildEvents()
        scheduleRecovery()
        status = "事件和推断已更新。点「自动剪辑」可按新证据更新回合。"
    }

    func matchingSequences(for clip: Rally) -> [RallyExplanation] {
        guard currentScan != nil else { return [] }
        return reconstruction.proposals.compactMap(\.reconstruction).filter {
            $0.first < clip.end && $0.last >= clip.start
        }.sorted { abs($0.last - clip.pointTime) < abs($1.last - clip.pointTime) }
    }

    func rejectedSequences(for clip: Rally) -> [RallyExplanation] {
        guard currentScan != nil else { return [] }
        return reconstruction.rejectedSequences.filter { $0.first < clip.end && $0.last >= clip.start }
    }

    func canReviewEvent(_ event: TimelineEvent) -> Bool {
        currentScan?.events.contains { $0.id == event.id } == true
    }

    func requestTimelineEvents() {
        guard showingEditor, source != nil, operation == nil, rangeStart == nil else { return }
        if let table = scoringTable ?? timelineEventScan?.table {
            scanTimelineEvents(table: table)
        } else {
            pausePlayback()
            calibrationAction = .timelineEvents
            calibrationRequest = UUID()
        }
    }

    private func scanTimelineEvents(table: TableCorners) {
        guard let source, operation == nil, let layout = table.rotated(scoreboard.turns).layout else { return }
        pausePlayback()
        let ranges = analysisRanges
        let gameStarts = scoreboard.gameStarts
        let turns = scoreboard.turns
        let duration = duration
        let sensitivity = sensitivity
        operation = Self.timelineEventOperation
        progress = 0
        status = ""
        job = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let audio: RallyDetector.AudioEvidence
                do {
                    audio = try await RallyDetector.analyzeEvidence(source, duration: duration, sensitivity: sensitivity,
                                                                    ranges: ranges, gameStarts: gameStarts) {
                        [weak self] fraction in await self?.setProgress(fraction * 0.20)
                    }
                } catch MediaError.noAudio {
                    audio = .init()
                }
                let video = try await PointDetector.scanTimelineEvents(source, duration: duration, ranges: ranges,
                                                                       gameStarts: gameStarts, table: layout, turns: turns) {
                    [weak self] fraction in await self?.setProgress(0.20 + fraction * 0.80)
                }
                try Task.checkCancellation()
                let events = (video.events + TimelineEvent.audioMarkers(audio)).sorted { $0.time < $1.time }
                await self?.finishTimelineEventScan(TimelineEventScan(table: table, ranges: ranges, gameStarts: gameStarts,
                                                                      turns: turns, sensitivity: sensitivity, events: events,
                                                                      endingFlights: video.flights, coordinated: video.coordinated, reaches: video.reaches, individual: video.individual))
            } catch { await self?.endOperation(error) }
        }
    }

    private func finishTimelineEventScan(_ scan: TimelineEventScan) {
        var scan = scan
        if let old = currentScan, old.table == scan.table { scan.decisions = old.decisions }
        timelineEventScan = scan
        rebuildEvents()
        scheduleRecovery()
        let events = reconstruction.events
        status = "检测 \(events.count { $0.status == .observed }) · 推断 \(events.count { $0.status == .inferred }) · 存疑 \(events.count { $0.status == .uncertain }) · 排除 \(events.count { $0.status == .excluded })"
        endOperation()
    }

    func addGameMark() {
        guard page == .markGames, canMarkGame else { return }
        let start = position
        recordEdit {
            scoreboard.games.append(GameMark(start: start))
            scoreboard.games.sort { $0.start < $1.start }
        }
        status = "已标记第 \(selectedGameNumber(at: start)) \(scoreboard.unit)起点。"
    }

    func removeGameMark(_ game: GameMark) {
        guard page == .markGames, game.start > 0, operation == nil else { return }
        recordEdit {
            scoreboard.games.removeAll { $0.id == game.id }
        }
        if reviewGameStart == game.id { reviewGameStart = 0 }
    }

    func selectedGameNumber(at time: Double) -> Int {
        let gameID = scoreboard.gameID(at: time)
        return selectedGames.firstIndex { $0.id == gameID }.map { $0 + 1 } ?? 1
    }

    func gameNumber(at time: Double) -> Int {
        scoreboard.games.lastIndex { $0.start <= time }.map { $0 + 1 } ?? 1
    }

    func gameRange(_ game: GameMark) -> AnalysisRange {
        let end = scoreboard.games.first(where: { $0.start > game.start })?.start ?? duration
        return AnalysisRange(start: game.start, end: end)
    }

    func displayedGameStart(_ game: GameMark) -> Double {
        guard game.start == 0, let start = analysisRanges.first?.start, start < gameRange(game).end else { return game.start }
        return start
    }

    func rallies(in game: GameMark) -> [Rally] {
        rallies.filter { scoreboard.gameID(at: $0.pointTime) == game.id }
    }

    func gameStartChanges(at start: Double) -> [Scoreboard.GameStartChange] {
        guard showingEditor, editorPane == .rallies || editorPane == .analysis,
              clipMode == .allRallies, operation == nil, start.isFinite, start > 0, start < duration,
              analysisRanges.isEmpty || analysisRanges.contains(where: { $0.start <= start && start < $0.end })
        else { return [] }
        let games = selectedGames
        // Only the dividers immediately before and after this location can move.
        return games.indices.dropFirst().compactMap { index in
            let previous = games[index - 1], game = games[index]
            guard gameRange(previous).end == game.start,
                  let first = selectedSpans(for: previous).first, let last = selectedSpans(for: game).last,
                  start > first.start, start < last.end,
                  navigationOffset(at: start) - navigationOffset(at: first.start) >= 0.5,
                  navigationOffset(at: last.end) - navigationOffset(at: start) >= 0.5 else { return nil }
            return scoreboard.gameStartChange(from: game.start, to: start, number: index + 1, rallies: rallies)
        }
    }

    @discardableResult
    func moveGameStart(_ change: Scoreboard.GameStartChange) -> Bool {
        let start = change.replacement.start
        guard gameStartChanges(at: start).contains(change),
              let i = scoreboard.games.firstIndex(of: change.original) else { return false }
        pausePlayback()
        recordEdit {
            scoreboard.games[i] = change.replacement
            matchReview = nil
            coverageCandidates[change.original.id] = nil
            coverageCandidates[scoreboard.games[i - 1].id] = nil
        }
        timelineWindow = nil
        reviewGameStart = start
        selectedID = rallies(in: change.replacement).first?.id
        seek(to: start)
        updatePlaybackCrop()
        status = "已调整第 \(change.number) \(scoreboard.unit)起点 · ⌘Z 撤销"
        return true
    }

    func splitGamesFromScores() {
        let starts = scoreboard.inferredGameStarts(in: rallies)
        guard !starts.isEmpty else { return }
        recordEdit { scoreboard.games.append(contentsOf: starts.map { GameMark(start: $0) }) }
        if let selection { reviewGameStart = scoreboard.gameID(at: selection.pointTime) }
    }

    func restoreEditingWindow(_ saved: AnalysisRange?) {
        // A previously saved overview should not shrink all rallies again on launch.
        // Measure in selection time, including when resuming outside the editor.
        guard let saved else { timelineWindow = nil; return }
        let span = selectedRangeClock.map { $0.offset(at: saved.end) - $0.offset(at: saved.start) } ?? saved.duration
        timelineWindow = span > 0 && span <= AnalysisRange.editingSpan + 0.001 ? saved : nil
    }

    func showReviewGame(_ start: Double) {
        guard let game = selectedGames.first(where: { $0.id == start }), game.id != reviewGameStart else { return }
        let span = timelineWindow.map { navigationOffset(at: $0.end) - navigationOffset(at: $0.start) }
        timelineWindow = nil
        reviewGameStart = game.id
        if let first = rallies(in: game).first { select(first) } else { selectedID = nil; seek(to: selectedSpans(for: game).first?.start ?? game.start) }
        // Carry a manual zoom to the next game, not its absolute timestamps.
        if let span, span > 0, !foldsRallyTimeline, editorPane == .rallies {
            let game = gameRange(game)
            let bounds = AnalysisRange(start: navigationOffset(at: game.start), end: navigationOffset(at: game.end))
            let view = bounds.editingWindow(around: navigationOffset(at: position), span: span)
            timelineWindow = AnalysisRange(start: sourceTime(atOffset: view.start),
                                           end: sourceTime(atOffset: view.end, preferPreviousEnd: true))
        }
    }

    func setGameExpected(_ points: GamePoints?, for game: GameMark) {
        guard let index = scoreboard.games.firstIndex(where: { $0.id == game.id }) else { return }
        recordEdit { scoreboard.games[index].expected = points }
    }

    func setResultApproval(_ gameIDs: Set<Double>, confirmed: Bool) {
        guard operation == nil, !gameIDs.isEmpty, scoreboard.format.pointTarget == nil else { return }
        let games = selectedGames
        let summary = MatchAnalysis.ResultSummary(board: scoreboard, games: games, rallies: rallies)
        var updated = scoreboard
        for (mark, result) in zip(games, summary.games) where gameIDs.contains(mark.id) {
            guard let snapshot = result.approval, result.approved != confirmed,
                  let index = updated.games.firstIndex(where: { $0.id == mark.id }) else { continue }
            updated.games[index].approvedResult = confirmed ? snapshot : nil
        }
        guard updated != scoreboard else { return }
        recordEdit { scoreboard = updated }
        status = confirmed ? "已按现有比分确认，保留全部剪点和逐球记录。" : "已撤销赛果确认，逐球记录未变。"
    }

    func reviewStep(for rally: Rally) -> RallyReviewStep {
        if scoreboard.isNonPoint(rally) { return .nonPoint }
        if !rally.isBoundaryConfirmed { return .boundaries }
        guard let award = scoreboard.award(for: rally), !award.automatic else { return .winner }
        guard clipMode == .allRallies else { return .complete }
        let player = pointReasonPlayer(for: award)
        let complete = award.strokeReviews?[player.rawValue]?.complete(won: player == award.winner) == true
        return complete ? .complete : .lossStage
    }

    func pointReasonPlayer(for award: PointAward) -> MatchSide {
        scoreboard.markedPlayer ?? award.winner.opposite
    }

    func needsReview(_ rally: Rally) -> Bool {
        let step = reviewStep(for: rally)
        return step != .complete && step != .nonPoint
    }

    var firstRallyToReview: Rally? {
        if clipMode == .allRallies {
            return rallies.first { scoreboard.gameID(at: $0.pointTime) >= reviewGameStart && needsReview($0) }
        }
        return rallies.first(where: needsReview)
    }

    var nextRallyToReview: Rally? {
        guard let index = rallies.firstIndex(where: { $0.id == selectedID }) else { return firstRallyToReview }
        return rallies[(index + 1)...].first(where: needsReview)
    }

    func startRallyReview() {
        guard operation == nil, let first = firstRallyToReview else { return }
        editorPane = .rallies
        select(first)
    }

    private func advanceIfReviewed(_ rally: Rally) {
        guard autoAdvanceReview, selectedID == rally.id, let completed = selection,
              !needsReview(completed) else { return }
        if let next = nextRallyToReview {
            if clipMode == .allRallies, scoreboard.gameID(at: next.pointTime) != scoreboard.gameID(at: completed.pointTime) {
                status = "本局核对完成，可以进入下一局。"
                return
            }
            select(next)
            status = "已核对，已定位到下一球。"
        } else if rallies.contains(where: needsReview) {
            status = "已核对这一球。前面还有待核对的片段。"
        } else {
            status = "全部回合已核对。"
        }
    }

    func confirmBoundaries(for rally: Rally) {
        guard operation == nil, let index = rallies.firstIndex(where: { $0.id == rally.id }),
              !rallies[index].excludedAsDuplicate, !rallies[index].isBoundaryConfirmed else { return }
        recordEdit {
            let wasSuspected = needsRallyConfirmation(rallies[index])
            rallies[index].boundariesConfirmed = true
            if wasSuspected && clipMode == .allRallies { rallies[index].included = true }
        }
        advanceIfReviewed(rally)
    }

    private func uncheckedParts(_ gap: AnalysisRange, minimum: Double) -> [AnalysisRange] {
        let dismissed = rejectedRallies.compactMap { clip -> AnalysisRange? in
            guard clip.start < gap.end, gap.start < clip.end else { return nil }
            return AnalysisRange(start: clip.start, end: clip.end)
        }
        return GameAudit.uncheckedParts(of: gap, excluding: dismissed, minimum: minimum)
    }

    func openingCoverageGap(for game: GameMark, includingReviewed: Bool = false) -> AnalysisRange? {
        let spans = selectedSpans(for: game)
        guard let span = spans.first(where: { $0.end > (game.openingServeTime ?? $0.start) }) else { return nil }
        let start = max(span.start, game.openingServeTime ?? span.start)
        let clips = rallies(in: game).filter {
            !$0.excludedAsDuplicate && (!scoreboard.isNonPoint($0) || scoreboard.isServiceLet($0)) &&
                $0.end > start && $0.start < span.end
        }
        let end = min(span.end, clips.map(\.start).min() ?? span.end)
        let minimum = game.openingServeTime == nil ? 4.0 : 2.5
        guard end - start >= minimum else { return nil }
        guard let range = uncheckedParts(AnalysisRange(start: start, end: end), minimum: minimum).first,
              range.start == start else { return nil }
        let finding = CoverageFinding(kind: .opening, range: range)
        return includingReviewed || !reviewedCoverage(in: game).contains(finding) ? range : nil
    }

    var offersOpeningCheck: Bool {
        showingEditor && lastAnalysisUsedVideo == false && rallies.contains(where: \.isAutomatic) &&
            !uncheckedOpeningRanges.isEmpty
    }

    private var uncheckedOpeningRanges: [AnalysisRange] {
        selectedGames.compactMap { game in
            guard let span = selectedSpans(for: game).first(where: { $0.end > (game.openingServeTime ?? $0.start) })
            else { return nil }
            let opening = max(span.start, game.openingServeTime ?? span.start)
            let range = AnalysisRange(start: max(span.start, opening - 0.65), end: min(span.end, opening + 60))
            guard range.duration >= Rally.minimumLength, !checkedOpeningRanges.contains(range) else { return nil }
            return range
        }
    }

    func previewCoverageGap(_ gap: AnalysisRange, in game: GameMark) {
        guard operation == nil else { return }
        setFoldedRallyTimeline(false)
        showReviewGame(game.start)
        selectedID = nil
        playPreview(from: gap.start, to: gap.end)
    }

    func audit(for game: GameMark) -> GameAudit {
        let clips = rallies(in: game)
        let active = clips.filter { !scoreboard.isNonPoint($0) }
        let coverage = clips.filter { !$0.excludedAsDuplicate && (!scoreboard.isNonPoint($0) || scoreboard.isServiceLet($0)) }
        let range = gameRange(game)
        let pending = active.filter { reviewStep(for: $0) == .winner }
        let pendingLoss = active.filter { reviewStep(for: $0) == .lossStage }
        let pendingBoundaries = active.filter { !$0.isBoundaryConfirmed }
        var confirmed = game.start == 0 ? GamePoints(left: scoreboard.openingScore.left,
                                                     right: scoreboard.openingScore.right) : GamePoints()
        let roundListScore: GamePoints?
        if scoreboard.format.pointTarget != nil {
            let all = Set(rallies.filter { !$0.excludedAsDuplicate && !scoreboard.isNonPoint($0) }.map(\.id))
            let scores = scoreboard.confirmedGameScores(for: all)
            let last = scores.last { $0.time < range.end }?.score ?? scoreboard.initialScore
            confirmed = GamePoints(left: last.left, right: last.right)
            let earned = scoreboard.segmentPoints(last, in: game, changes: scores)
            roundListScore = earned.left >= 0 && earned.right >= 0 ? earned : nil
        } else {
            for clip in active {
                guard let award = scoreboard.award(for: clip), !award.automatic else { continue }
                if award.winner == .left { confirmed.left += 1 } else { confirmed.right += 1 }
            }
            roundListScore = confirmed
        }
        var repeated: Set<UUID> = []
        for index in active.indices {
            let clip = active[index]
            for next in active[(index + 1)...] {
                let overlap = min(clip.end, next.end) - max(clip.start, next.start)
                if next.start >= clip.end { break }
                if overlap > 0 && (overlap >= min(clip.duration, next.duration) * 0.55 ||
                                   abs(clip.pointTime - next.pointTime) < 0.32) {
                    repeated.insert(clip.id)
                    repeated.insert(next.id)
                }
            }
        }
        let scopes = analysisScopes(duration: duration, ranges: detectionRanges(), gameStarts: scoreboard.gameStarts)
            .filter { range.start <= $0.start && $0.end <= range.end }
        let gaps = scopes.flatMap { scope -> [AnalysisRange] in
            var result: [AnalysisRange] = []
            var cursor = scope.start
            for clip in coverage where clip.start < scope.end && clip.end > scope.start {
                if clip.start - cursor >= (cursor == scope.start ? 4 : GameAudit.longGapSeconds) {
                    result.append(AnalysisRange(start: cursor, end: clip.start))
                }
                cursor = max(cursor, min(scope.end, clip.end))
            }
            if scope.end - cursor >= GameAudit.longGapSeconds { result.append(AnalysisRange(start: cursor, end: scope.end)) }
            return result.flatMap { uncheckedParts($0, minimum: $0.start == scope.start ? 4 : GameAudit.longGapSeconds) }
                .filter { !isGapReviewed($0, in: game) }
        }
        return GameAudit(confirmed: confirmed, roundListScore: roundListScore, pending: pending,
                         pendingLoss: pendingLoss, pendingBoundaries: pendingBoundaries,
                         duplicates: active.filter { repeated.contains($0.id) },
                         crossingBoundary: active.filter { $0.start < range.start || $0.end > range.end }, gaps: gaps)
    }

    func coverageFindings(for game: GameMark, audit: GameAudit) -> [CoverageFinding] {
        let opening = openingCoverageGap(for: game, includingReviewed: true)
        let gaps = audit.gaps.filter { gap in opening.map { min($0.end, gap.end) <= max($0.start, gap.start) } ?? true }
        let gapsToCheck = coverageScanRanges(for: game)
        let scan = currentScan.flatMap { $0.detectorVersion == TimelineEventScan.currentVersion ? $0 : nil }
        let recovered = (coverageCandidates[game.id] ?? []).filter { clip in
            guard !rejectedRallies.contains(where: { $0.matches(clip) }),
                  gapsToCheck.contains(where: { $0.start <= clip.start && clip.end <= $0.end + 0.001 }) else { return false }
            guard let scan else { return true }
            return !RallyReconstruction.isObstructedRecovery(in: AnalysisRange(start: clip.start, end: clip.end),
                                                            events: scan.events, decisions: scan.decisions)
        }
        var result = recovered.map {
            CoverageFinding(kind: .recovered, range: AnalysisRange(start: $0.start, end: $0.end),
                            shortRally: $0.reviewSuggestion?.shortRally == true)
        }
        if let opening, !recovered.contains(where: { opening.start <= $0.start && $0.end <= opening.end + 0.001 }) {
            result.append(CoverageFinding(kind: .opening, range: opening))
        }
        for gap in gaps {
            if recovered.contains(where: { gap.start <= $0.start && $0.end <= gap.end + 0.001 }) { continue }
            if let scan, scan.endingFlights != nil,
               scan.ranges.contains(where: { $0.start <= gap.start && gap.end <= $0.end }),
               !RallyReconstruction.hasGapEvidence(in: gap, events: scan.events, decisions: scan.decisions) { continue }
            result.append(CoverageFinding(kind: .gap, range: gap))
        }
        for rally in rallies(in: game) where canRepairCoverage(rally) {
            let bounds = AnalysisRange(start: rally.start, end: rally.end)
            if let split = rally.reviewSuggestion?.restart, split > rally.start + 0.2, split < rally.end - 0.2 {
                result.append(CoverageFinding(kind: .restart, range: bounds, rally: rally.id, split: split))
            } else if rally.duration >= 7, rally.detectedImpacts.count >= 4,
                      let split = audioPause(in: rally) {
                result.append(CoverageFinding(kind: .restart, range: bounds, rally: rally.id, split: split))
            } else if rally.reconstruction?.serviceStartRepair == nil &&
                        rally.softAudioRecovery == true && rally.impulseCount <= 2 &&
                        !rally.visualVerified && rally.reviewSuggestion?.exchange == nil &&
                        rally.reviewSuggestion?.finish == nil && observedPlay(for: rally) == nil {
                result.append(CoverageFinding(kind: .preparation, range: bounds, rally: rally.id))
            } else if needsRallyConfirmation(rally) {
                result.append(CoverageFinding(kind: .uncertainRally, range: bounds, rally: rally.id,
                                              shortRally: rally.reviewSuggestion?.shortRally == true))
            }
        }
        result += audit.duplicates.map { CoverageFinding(kind: .overlap, range: AnalysisRange(start: $0.start, end: $0.end), rally: $0.id) }
        result += audit.crossingBoundary.map { CoverageFinding(kind: .boundary, range: AnalysisRange(start: $0.start, end: $0.end), rally: $0.id) }
        let reviewed = reviewedCoverage(in: game)
        return result.filter { !reviewed.contains($0) }
            .sorted { $0.range.start == $1.range.start ? $0.kind.rawValue < $1.kind.rawValue : $0.range.start < $1.range.start }
    }

    private func reviewedCoverage(in game: GameMark) -> [CoverageFinding] {
        scoreboard.games.first(where: { $0.id == game.id })?.reviewedCoverage ?? []
    }

    private func coverageScanRanges(for game: GameMark) -> [AnalysisRange] {
        let clips = rallies.filter { !$0.excludedAsDuplicate }
        return selectedSpans(for: game).flatMap { scope in
            let opening = max(scope.start, game.openingServeTime ?? scope.start)
            let scanStart = max(scope.start, min(scope.end, opening - 0.85))
            var windows: [AnalysisRange] = []
            var cursor = scanStart
            @MainActor func appendGap(until end: Double) {
                let minimum = cursor < opening + 35 ? 1.4 : 2.8
                if end - cursor >= minimum {
                    windows += uncheckedParts(AnalysisRange(start: cursor, end: end), minimum: minimum)
                        .filter { !isGapReviewed($0, in: game) }
                }
            }
            for clip in clips where cursor < clip.end && clip.start < scope.end {
                appendGap(until: clip.start)
                cursor = max(cursor, min(clip.end, scope.end))
            }
            appendGap(until: scope.end)
            return windows
        }
    }

    private func audioPause(in rally: Rally) -> Double? {
        let hits = rally.detectedImpacts.sorted()
        guard hits.count >= 4 else { return nil }
        let pauses = (1..<(hits.count - 2)).filter { index -> Bool in
            let leftSpacing = hits[index] - hits[index - 1]
            let rightSpacing = hits[index + 2] - hits[index + 1]
            let gap = hits[index + 1] - hits[index]
            return leftSpacing <= 1.1 && rightSpacing <= 1.1 && (2.2...5.0).contains(gap)
        }
        guard pauses.count == 1, let pause = pauses.first else { return nil }
        return (hits[pause] + hits[pause + 1]) / 2
    }

    func canRepairCoverage(_ rally: Rally) -> Bool {
        !rally.keepsTimingOnAnalysis && rally.clipSpeed == nil && !rally.excludedAsDuplicate &&
            !scoreboard.isConfirmed(rally) && !scoreboard.isNonPoint(rally)
    }

    func previewCoverage(_ finding: CoverageFinding, in game: GameMark, focused: Bool = false,
                         context: Bool = false, rate: Float? = nil) {
        guard operation == nil, playbackReady else { return }
        showReviewGame(game.id)
        editorPane = .rallies
        let scope = selectedSpans(for: game).first { $0.start <= finding.range.start && finding.range.start < $0.end } ?? gameRange(game)
        if let rally = rallies.first(where: { $0.id == finding.rally }) {
            if !context {
                pausePlayback()
                beginRallyPreview(rally, rate: rate)
                return
            }
            locate(rally, at: finding.split ?? rally.start)
        } else { selectedID = nil }
        setFoldedRallyTimeline(false)
        let padding = context ? 3.0 : 0.9
        let start = (context ? nil : finding.split).map { $0 - 3 } ?? (finding.range.start - padding)
        let end = (context ? nil : finding.split).map { $0 + 3 } ?? (finding.range.end + padding)
        let previewEnd = focused && finding.split == nil ? min(end, start + 9) : end
        playPreview(from: max(scope.start, start), to: min(scope.end, previewEnd), rate: rate)
    }

    func repairCoverage(_ finding: CoverageFinding, in game: GameMark, choice: CoverageRepair.Choice = .suggested) {
        applyCoverageRepairs([CoverageRepair(finding: finding, game: game.id, position: position, choice: choice)])
    }

    func coverageRepairLabel(_ finding: CoverageFinding, choice: CoverageRepair.Choice = .suggested) -> String? {
        switch choice {
        case .keep:
            switch finding.kind {
            case .opening, .gap, .recovered: return "没漏球"
            case .preparation, .uncertainRally: return "是回合"
            case .restart: return "是同一球"
            case .overlap, .boundary: return "保留剪点"
            }
        case .serviceLet:
            guard finding.kind == .preparation,
                  let clip = rallies.first(where: { $0.id == finding.rally }),
                  canRepairCoverage(clip) else { return nil }
            return "发球擦网重发"
        case .suggested: break
        }
        switch finding.kind {
        case .recovered: return "补入回合"
        case .opening, .gap: return "从播放点补球"
        case .boundary: return nil
        case .preparation, .uncertainRally, .restart, .overlap:
            guard let clip = rallies.first(where: { $0.id == finding.rally }), canRepairCoverage(clip) else { return nil }
            switch finding.kind {
            case .preparation, .uncertainRally: return "移除误剪"
            case .restart: return "按建议点拆开"
            default: return "标为重复"
            }
        }
    }

    @discardableResult
    func applyCoverageRepairs(_ decisions: [CoverageRepair]) -> Int {
        guard operation == nil, !decisions.isEmpty else { return 0 }
        let gameIDs = Set(decisions.map(\.game))
        let valid = Dictionary(uniqueKeysWithValues: selectedGames.filter { gameIDs.contains($0.id) }.map { game in
            (game.id, coverageFindings(for: game, audit: audit(for: game)))
        })
        var updated = rallies
        var board = scoreboard
        var exclusions = rejectedRallies
        var treated: Set<UUID> = []
        var handled: Set<String> = []
        var firstChange: Rally?
        var applied = 0
        // A deliberate decision to keep a clip takes precedence over another finding's suggested edit.
        let ordered = decisions.filter { $0.choice == .serviceLet } + decisions.filter { $0.choice == .keep } +
            decisions.filter { $0.choice == .suggested }
        for decision in ordered where valid[decision.game]?.contains(decision.finding) == true {
            let finding = decision.finding
            guard handled.insert(finding.id).inserted else { continue }
            if decision.choice != .suggested {
                guard let gameIndex = board.games.firstIndex(where: { $0.id == decision.game }),
                      coverageRepairLabel(finding, choice: decision.choice) != nil else { continue }
                if let id = finding.rally {
                    guard let index = updated.firstIndex(where: { $0.id == id }), !treated.contains(id),
                          !updated[index].excludedAsDuplicate else { continue }
                    let clip = updated[index]
                    if decision.choice == .serviceLet {
                        guard canRepairCoverage(clip) else { continue }
                        updated[index].boundariesConfirmed = true
                        board.markServiceLet(clip)
                    } else if [.preparation, .uncertainRally, .restart].contains(finding.kind) {
                        updated[index].boundariesConfirmed = true
                        if needsRallyConfirmation(clip), clipMode == .allRallies { updated[index].included = true }
                    }
                    firstChange = firstChange ?? updated[index]
                    treated.insert(id)
                }
                if decision.choice == .keep {
                    board.games[gameIndex].reviewedCoverage = (board.games[gameIndex].reviewedCoverage ?? []) + [finding]
                }
                applied += 1
                continue
            }
            switch finding.kind {
            case .opening, .gap, .recovered:
                let gap = finding.range
                let position = decision.position.isFinite && gap.start <= decision.position && decision.position < gap.end
                    ? decision.position : gap.start
                let start = finding.kind == .recovered ? gap.start : min(position, gap.end - min(1, gap.duration))
                let end = finding.kind == .recovered ? gap.end : min(gap.end, start + 4)
                guard end - start >= Rally.minimumLength,
                      !updated.contains(where: { !$0.excludedAsDuplicate && $0.start < end - 0.001 && start < $0.end - 0.001 }) else { continue }
                let clip = Rally(start: start, end: end, score: 0, impulseCount: 0)
                updated.append(clip)
                firstChange = firstChange ?? clip
            case .preparation, .uncertainRally, .restart, .overlap:
                guard let index = updated.firstIndex(where: { $0.id == finding.rally }),
                      canRepairCoverage(updated[index]), !treated.contains(updated[index].id) else { continue }
                let clip = updated[index]
                if finding.kind == .restart {
                    guard let cut = finding.split, cut - clip.start >= Rally.minimumLength,
                          clip.end - cut >= Rally.minimumLength else { continue }
                    let parts = splitParts(of: clip, at: cut)
                    updated[index] = parts.original
                    updated.append(parts.added)
                    board.updateReviewTime(for: parts.original)
                    firstChange = firstChange ?? parts.second
                } else if finding.kind == .overlap {
                    guard updated.contains(where: { other in
                        !other.excludedAsDuplicate && other.id != clip.id && !board.isNonPoint(other) &&
                            min(other.end, clip.end) - max(other.start, clip.start) > 0
                    }) else { continue }
                    board.setNonPoint(clip, ignored: true)
                    updated[index].included = false
                    updated[index].excludedAsDuplicate = true
                } else {
                    exclusions.append(RallyExclusion(start: clip.start, end: clip.endWithoutReaction, point: clip.pointTime))
                    board.removeReview(for: clip)
                    updated.remove(at: index)
                }
                treated.insert(clip.id)
            case .boundary: continue
            }
            applied += 1
        }
        guard applied > 0 else {
            status = "暂存处理已失效，可重新打开疑点清单。"
            return 0
        }
        pausePlayback()
        recordEdit {
            rallies = updated.sorted { $0.start < $1.start }
            scoreboard = board
            rejectedRallies = exclusions
            if let firstChange { select(firstChange) }
            else if selection == nil { selectedID = nil }
        }
        status = applied == decisions.count ? "已应用 \(applied) 项疑点处理，可一次撤回。" :
            "已应用 \(applied) 项，\(decisions.count - applied) 项因片段已变化或重叠而跳过。"
        return applied
    }

    func scanCoverage(for game: GameMark) {
        guard operation == nil, source != nil else { return }
        coverageGame = game.id
        if let scoringTable { scanCoverage(table: scoringTable, game: game) }
        else {
            pausePlayback()
            calibrationAction = .reviewCoverage
            calibrationRequest = UUID()
        }
    }

    private func scanCoverage(table: TableCorners, game: GameMark) {
        guard operation == nil, let source else { return }
        let audit = audit(for: game)
        let gaps = coverageScanRanges(for: game)
        let clips = audit.pendingBoundaries.filter { canRepairCoverage($0) && $0.duration >= 3 }
        guard !gaps.isEmpty || !clips.isEmpty else { status = "本局没有待补查的片段。"; return }
        pausePlayback()
        let turns = scoreboard.turns
        let sensitivity = sensitivity
        let rallyGap = rallyGap
        let duration = duration
        let gameStarts = scoreboard.gameStarts
        let openings = [game.openingServeTime].compactMap { $0 }
        let gameID = game.id
        operation = "按画面补查本局"
        progress = 0
        job = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let reviews = try await PointDetector.reviewConfirmedRallies(source, rallies: clips, table: table, turns: turns) {
                    [weak self] fraction in await self?.setProgress(fraction * 0.35)
                }
                var extra: [Rally] = []
                if !gaps.isEmpty {
                    let audio: RallyDetector.AudioEvidence
                    do {
                        audio = try await RallyDetector.analyzeEvidence(source, duration: duration, sensitivity: sensitivity,
                                                                        ranges: gaps, rallyGap: rallyGap) {
                            [weak self] fraction in await self?.setProgress(0.35 + fraction * 0.15)
                        }
                    } catch MediaError.noAudio { audio = .init() }
                    extra = try await PointDetector.findRallies(source, duration: duration, ranges: gaps, audio: audio.rallies,
                                                               softImpacts: audio.softImpacts, table: table, gameStarts: gameStarts,
                                                               openingServes: openings, rallyGap: rallyGap,
                                                               checkingShortRallies: true, turns: turns) {
                        [weak self] fraction in await self?.setProgress(0.5 + fraction * 0.5)
                    }
                }
                try Task.checkCancellation()
                await self?.finishCoverageScan(game: gameID, reviews: reviews, extra: extra)
            } catch { await self?.endOperation(error) }
        }
    }

    private func finishCoverageScan(game: Double, reviews: [UUID: RallyReviewSuggestion], extra: [Rally]) {
        recordEdit {
            for index in rallies.indices where canRepairCoverage(rallies[index]) {
                guard var review = reviews[rallies[index].id] else { continue }
                review.sourceWinner = rallies[index].reviewSuggestion?.sourceWinner
                rallies[index].reviewSuggestion = review
            }
        }
        coverageCandidates[game] = extra
        let short = extra.count { $0.reviewSuggestion?.shortRally == true }
        status = "本局补查完成 · \(extra.count) 段疑似漏球（短球 \(short) 段）"
        endOperation()
    }

    var canRunMatchReview: Bool {
        showingEditor && clipMode == .allRallies && playbackReady && operation == nil && rangeStart == nil
    }

    func requestMatchReview() {
        guard canRunMatchReview, let source, source.isFileURL else { return }
        if let scoringTable {
            runMatchReview(table: scoringTable)
        } else if let table = matchingOpeningCalibration() {
            scoringTable = table
            runMatchReview(table: table)
        } else {
            pausePlayback()
            if let first = detectionRanges().first,
               !detectionRanges().contains(where: { $0.start <= position && position < $0.end }) {
                seek(to: min(first.start + 2, first.end - 0.05))
            }
            calibrationAction = .matchReview
            calibrationRequest = UUID()
        }
    }

    private func runMatchReview(table: TableCorners) {
        guard canRunMatchReview, table.layout != nil else { return }
        if rallies.isEmpty || (lastAnalysisUsedVideo == nil && matchReview != nil &&
            scoreboard.awards.isEmpty && !rallies.contains(where: { $0.isBoundaryConfirmed || scoreboard.isNonPoint($0) })) {
            let ranges = detectionRanges()
            guard !ranges.isEmpty else { return }
            runAnalysis(ranges: ranges, visualRanges: detectionRanges(leadIn: 0.65),
                        table: useVideoForRallies ? table : nil, reviewAfterCut: table)
        } else {
            reviewExistingCuts(table: table)
        }
    }

    private func reviewExistingCuts(table: TableCorners, added: [UUID] = []) {
        guard canRunMatchReview, let source else { return }
        let ranges = detectionRanges(leadIn: 0.85)
        guard !ranges.isEmpty else { return }
        let games = selectedGames
        let plan = MatchVideoReview.Plan(source: source, duration: duration, table: table, ranges: ranges,
                                        board: scoreboard, rallies: rallies)
        pausePlayback()
        operation = "\(MatchVideoReview.title) · 核对剪点和判分"
        progress = 0
        status = ""
        job = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let result = try await MatchVideoReview.run(plan) { [weak self] phase, fraction in
                    await self?.setMatchReviewProgress(phase: phase, fraction: fraction)
                }
                try Task.checkCancellation()
                await self?.finishMatchReview(result, games: games.map(\.id), ranges: plan.ranges,
                                              usedSourceScore: plan.board.sourceRegion != nil, added: added)
            } catch { await self?.endOperation(error) }
        }
    }

    private func setMatchReviewProgress(phase: String, fraction: Double) {
        let phaseTitle = "\(MatchVideoReview.title) · " + phase
        if operation != phaseTitle { operation = phaseTitle }
        setProgress(max(progress, fraction))
    }

    private func finishMatchReview(_ result: MatchVideoReview.Result, games: [Double], ranges: [AnalysisRange],
                                   usedSourceScore: Bool, added: [UUID]) {
        var filled: [UUID] = []
        var verified = Set<UUID>()
        let scan = currentScan.flatMap { $0.detectorVersion == TimelineEventScan.currentVersion ? $0 : nil }
        recordEdit {
            for index in rallies.indices {
                let clip = rallies[index]
                guard !scoreboard.isConfirmed(clip), var review = result.reviews[clip.id] else { continue }
                if let ending = review.ending {
                    if let visual = review.winnerEnd, visual != ending.winner { review.winnerEnd = nil }
                    else { review.winnerEnd = ending.winner }
                }
                if let scan, let flights = scan.endingFlights, review.ending != nil || review.finish != nil {
                    let local = scan.events.filter { clip.start <= $0.time && $0.time < clip.end }
                    if review.checkFinalExchange(clip, flights: flights, events: local),
                       !local.contains(where: { scan.decisions[$0.id] == .exclude }) {
                        verified.insert(clip.id)
                    }
                }
                let previous = clip.reviewSuggestion
                review.shortRally = previous?.shortRally
                review.reactionStrength = previous?.reactionStrength
                rallies[index].reviewSuggestion = review
            }
            // Evaluate each game independently. An undecided point still
            // advances the service rotation but never increments either score.
            for game in selectedGames where games.contains(game.id) {
                let audit = audit(for: game)
                let blocked = Set((audit.duplicates + audit.crossingBoundary).map(\.id))
                let clips = rallies(in: game)
                let turns = scoreboard.serviceTurns(in: clips)
                for index in rallies.indices {
                    let clip = rallies[index]
                    guard scoreboard.gameID(at: clip.pointTime) == game.id,
                          result.reviews[clip.id] != nil, let review = clip.reviewSuggestion,
                          !blocked.contains(clip.id), !scoreboard.isConfirmed(clip),
                          !clip.excludedAsDuplicate, review.restart == nil,
                          ranges.contains(where: { $0.start <= clip.pointTime && clip.pointTime < $0.end }) else { continue }
                    let turn = turns[clip.id]
                    if let observed = review.observedServer, clip.serverOverride == nil,
                       clip.serveReceiveNote == nil, clip.observedServeSide == nil,
                       turn?.conflictsWithOpeningOrder != true {
                        rallies[index].observedServeSide = observed
                    }
                    if scoreboard.acceptReviewedFinish(clip, review: review, service: turn,
                                                        unresolvedReturn: hasUnresolvedReturn(clip),
                                                        verifiedExchange: verified.contains(clip.id)) {
                        filled.append(clip.id)
                        rallies[index].boundariesConfirmed = true
                        fillTrackedReason(for: rallies[index], server: turn?.player)
                    }
                }
            }
            if selection == nil { selectedID = rallies.first?.id }
            matchReview = MatchReviewReceipt(games: games, added: added,
                                             usedSourceScore: usedSourceScore, sourceScoreFailed: result.sourceScoreFailed,
                                             ranges: ranges, checked: result.reviews.keys.sorted { $0.uuidString < $1.uuidString }, filled: filled)
            editorPane = .rallies
        }
        status = "\(MatchVideoReview.title)完成 · \(games.count) 局 · 自动记分 \(filled.count) 球"
        endOperation()
        matchReviewFinished = UUID()
        scheduleRecovery()
    }

    func matchPointEvidence(for rally: Rally) -> MatchPointEvidence {
        let source = scoreboard.sourceRegion == nil ? nil : rally.reviewSuggestion?.sourceWinner
        return MatchPointEvidence(visual: visualWinnerSuggestion(for: rally), source: source)
    }

    func matchReviewGames() -> [MatchReviewGame] {
        guard let receipt = matchReview else { return [] }
        let checked = receipt.checked.map(Set.init)
        return selectedGames.filter { receipt.games.contains($0.id) }.map { game in
            let selected = selectedSpans(for: game)
            let recorded = receipt.ranges ?? selected
            let clips = rallies(in: game).filter { clip in
                !clip.excludedAsDuplicate && !scoreboard.isNonPoint(clip) &&
                    selected.contains { $0.start <= clip.pointTime && clip.pointTime < $0.end } &&
                    recorded.contains { $0.start <= clip.pointTime && clip.pointTime < $0.end }
            }
            let clipIDs = Set(clips.map(\.id))
            let audit = audit(for: game)
            let findings = coverageFindings(for: game, audit: audit).filter { finding in
                if let id = finding.rally { return clipIDs.contains(id) }
                return selected.contains { $0.start <= finding.range.start && finding.range.end <= $0.end } &&
                    recorded.contains { $0.start <= finding.range.start && finding.range.end <= $0.end }
            }
            let turns = scoreboard.serviceTurns(in: rallies(in: game))
            let exclusions = Set(audit.duplicates.map(\.id) + audit.crossingBoundary.map(\.id))
            let pending = clips.filter { scoreboard.award(for: $0)?.automatic != false }
            let agreed = pending.filter {
                guard $0.isBoundaryConfirmed, !exclusions.contains($0.id),
                      checked?.contains($0.id) != false,
                      turns[$0.id]?.conflictsWithOpeningOrder != true,
                      !scoreboard.hasManualPoint(in: $0),
                      case .agreed = matchPointEvidence(for: $0) else { return false }
                let swapped = scoreboard.swapsEnds(at: $0.start, score: scoreboard.score(at: $0.start))
                let serving = turns[$0.id].map { swapped ? $0.player.opposite : $0.player }
                guard $0.reviewSuggestion?.consistentFinish(in: $0, serving: serving) == true else { return false }
                return true
            }
            let conflicts = pending.filter { matchPointEvidence(for: $0) == .conflict }
            let prioritized = conflicts + pending.filter { matchPointEvidence(for: $0) != .conflict }
            let pendingCuts = clips.filter { !$0.isBoundaryConfirmed }
            return MatchReviewGame(game: game, candidates: clips.count, pendingCuts: pendingCuts,
                                   findings: findings, pendingPoints: prioritized, agreed: agreed, conflicts: conflicts,
                                   checkedScore: audit.confirmed, serviceConflicts: clips.count { turns[$0.id]?.conflictsWithOpeningOrder == true })
        }
    }

    // Only call inside the edit that creates a new award. Existing human
    // annotations, including incomplete annotations, never enter this path.
    private func fillTrackedReason(for clip: Rally, server: MatchSide?) {
        guard let award = scoreboard.award(for: clip), award.strokeReviews == nil,
              let ending = clip.reviewSuggestion?.ending, ending.strokes != nil,
              let suggestion = pointReasonSuggestion(for: clip, server: server), suggestion.time == ending.time else { return }
        let player = pointReasonPlayer(for: award)
        guard suggestion.entry.complete(won: award.winner == player) else { return }
        scoreboard.setStrokeReview(suggestion.entry, for: clip.id, player: player, inferred: true)
    }

    func confirmMatchReviewScores(_ clips: [Rally]) {
        guard operation == nil, !clips.isEmpty else { return }
        let requested = Set(clips.map(\.id))
        let eligible = matchReviewGames().flatMap(\.agreed).filter { requested.contains($0.id) }
        var applied = 0
        recordEdit {
            for clip in eligible {
                guard scoreboard.award(for: clip)?.automatic != false,
                      case .agreed(let winner) = matchPointEvidence(for: clip) else { continue }
                recordWinner(winner, for: clip)
                applied += 1
            }
        }
        status = applied == 0 ? "暂时没有可采用的双证据判分。" : "已采用 \(applied) 条一致判分，可一次撤回。"
    }

    @Published var importMode: ClipMode?
    @Published var videoAwaitingMode: URL?

    func requestImport(_ url: URL) {
        guard operation == nil, url.isFileURL else { return }
        if importMode == nil {
            videoAwaitingMode = url
        } else {
            importVideo(url)
        }
    }

    private func importVideo(_ url: URL, project: Project? = nil, file: URL? = nil) {
        guard operation == nil else { return }
        if source != nil { saveRecovery() }
        pausePlayback()
        operation = "读取录像"
        progress = 0
        status = ""
        job = Task {
            defer { pendingFiles.removeAll() }
            do {
                let info = try await VideoInfo.load(url)
                try Task.checkCancellation()
                if let project, !project.isValid(duration: info.duration.seconds) {
                    throw ProjectError.invalid
                }
                if project == nil, let importMode { clipMode = importMode }
                self.importMode = nil
                libraryID = project == nil ? UUID() : project?.libraryID
                source = url
                sourceBookmark = try? url.bookmarkData(options: .minimalBookmark)
                projectURL = file
                projectTitleOverride = project?.title
                serveStudy = project?.serveStudy ?? ServeStudySettings()
                serveReviewGroups = project?.serveReviewGroups ?? []
                techniqueMontage = project?.techniqueMontage ?? []
                highlightFocus = HighlightFocus(rawValue: project?.highlightFocus ?? "") ?? .exchange
                coverageCandidates = [:]
                lastSavedProject = nil
                videoInfo = info
                duration = info.duration.seconds
                crop = .full
                rallies = []
                inactiveRallies = []
                rejectedRallies = []
                lastAnalysisUsedVideo = nil
                checkedOpeningRanges = []
                analysisRanges = []
                rangeStart = nil
                focusedRangeStart = nil
                scoreboard = Scoreboard(format: .bestOfThree, onlyConfirmedPoints: true)
                autoplay = nil
                foldsRallyTimeline = false
                timelineWindow = nil
                timelineEventScan = nil
                reconstruction = RallyReconstruction()
                reviewGameStart = 0
                supplementsScore = false
                calibrationRequest = nil
                pendingExportReview = nil
                scoringTable = nil
                matchReview = nil
                matchReviewFinished = nil
                coverageReviewReady = nil
                playerNameDrafts = [:]
                reactionSeconds = Rally.defaultReactionSeconds
                useVideoForRallies = true
                useVisualServeDetection = false
                undoStack.removeAll()
                redoStack.removeAll()
                editorPane = .rallies
                selectedID = nil
                exportedFile = nil
                position = 0
                savedSeek = project?.position
                preparePlayback(url)
                resumePage = .selectRanges
                page = .selectRanges
                status = "拖动时间轴两端的把手来选段。"
                if let project {
                    page = project.page == .importVideo ? project.resumePage : project.page
                    resumePage = project.resumePage
                    reviewGameStart = project.reviewGame
                    restore(project.edit)
                    if lastAnalysisUsedVideo == nil, (!project.useVideo || project.table == nil),
                       rallies.contains(where: \.isAutomatic),
                       !rallies.contains(where: { $0.visualVerified || $0.motionEnd != nil }) {
                        lastAnalysisUsedVideo = false
                    }
                    useVideoForRallies = project.useVideo
                    useVisualServeDetection = project.visualStarts ?? false
                    scoringTable = project.table
                    sensitivity = project.sensitivity
                    rallyGap = project.rallyGap
                    timelineEventScan = project.timelineEventScan
                    rebuildEvents()
                    reactionSeconds = project.reactionSeconds.map {
                        min(Rally.reactionOptions.upperBound, max(Rally.reactionOptions.lowerBound, $0))
                    } ?? Rally.defaultReactionSeconds
                    setPlaybackRate(project.playbackRate ?? 1)
                    autoAdvanceReview = project.autoAdvanceReview ?? true
                    if rallies.map(\.id) == project.edit.rallies.map(\.id) { restoreEditingWindow(project.timelineWindow) }
                    updatePlaybackCrop()
                    seek(to: project.position)
                    status = "已继续上次的复盘。"
                }
            } catch {
                finish(error)
            }
            operation = nil
            job = nil
        }
    }

    private func preparePlayback(_ url: URL) {
        let item = AVPlayerItem(url: url)
        let id = UUID()
        playbackID = id
        playbackReady = false
        playbackFailure = nil
        itemStatusObservation = item.observe(\.status, options: [.initial, .new]) {
            [weak self] item, _ in
            let ready = item.status == .readyToPlay
            let failure = item.status == .failed
                ? (item.error?.localizedDescription ?? "请检查录像是否能在其他播放器中打开。")
                : nil
            Task { @MainActor in
                guard let self, self.playbackID == id else { return }
                self.playbackReady = ready
                self.playbackFailure = failure
                if ready, let seconds = self.savedSeek {
                    self.savedSeek = nil
                    self.seek(to: seconds)
                }
            }
        }
        player.replaceCurrentItem(with: item)
    }

    private func updatePlaybackCrop(previewAngle: Double? = nil) {
        guard let item = player.currentItem, let videoInfo else { return }
        var leveling = scoreboard.leveling
        if let previewAngle { leveling.degrees = previewAngle }
        let presentation = videoInfo.geometry.rotated(scoreboard.turns).leveled(leveling)
        let geometry = presentation.geometry
        let visibleCrop = (showingEditor || page == .markGames) ? crop.preservingScore(presentation.sourceScore) : .full
        let framed = showingEditor ? rallies.filter { $0.framing != nil && !$0.excludedAsDuplicate } : []
        if !framed.isEmpty || (showingEditor && scoreboard.hasGameFraming) {
            let range = CMTimeRange(start: .zero, duration: videoInfo.duration)
            let spans = ClipExporter.framingSpans(framed, within: range, crop: visibleCrop,
                                                  sourceScore: presentation.sourceScore, games: scoreboard.games)
            item.videoComposition = geometry.composition(trackID: videoInfo.trackID, renderSize: geometry.renderSize(for: visibleCrop), spans: spans)
        } else if !visibleCrop.isFullFrame || scoreboard.turns != 0 || leveling.degrees != 0 {
            item.videoComposition = geometry.composition(
                trackID: videoInfo.trackID, crop: visibleCrop, duration: videoInfo.duration
            )
        } else {
            guard item.videoComposition != nil else { return }
            item.videoComposition = nil
        }
        // Refresh the frame even when the player is paused.
        player.seek(to: time(min(position, max(0, duration - 0.001))), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func togglePlayback() {
        guard playbackReady, operation == nil else { return }
        if let gap = currentGap {
            toggleGapPreview(gap)
        } else if isPreviewingRallies {
            toggleRallySequencePlayback()
        } else if player.timeControlStatus != .paused || previewRequest != nil || previewEnd != nil {
            pausePlayback()
        } else if autoplay != nil, showingEditor, editorPane == .rallies {
            startAutoplay()
        } else if let clock = foldedRallyClock {
            let start = clock.contains(position) ? position : clock.sourceTime(at: clock.offset(at: position))
            guard let rally = rally(at: start, folded: true) else { return }
            beginRallyPreview(rally, from: start)
        } else if usesSelectionClock, let first = analysisRanges.first {
            let range = analysisRanges.first { position < $0.end - 0.015 } ?? first
            let start = position < range.end - 0.015 ? max(range.start,position) : range.start
            playPreview(from:start,to:range.end, continueRanges:true)
        } else {
            previewEnd = nil
            if position >= duration - 0.05 { player.seek(to: .zero) }
            player.play()
        }
    }

    static let playbackRates: [Float] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2]

    func setPlaybackRate(_ rate: Float) {
        guard Self.playbackRates.contains(rate) else { return }
        playbackRate = rate
        player.defaultRate = rate
        if player.rate != 0 { player.rate = rallyPlaybackRate }
    }

    func markRangeStart() {
        guard canMarkRangeStart else { return }
        pausePlayback()
        recordEdit { rangeStart = position }
    }

    func finishRange() {
        guard operation == nil, let start = rangeStart, canFinishRange else { return }
        pausePlayback()
        saveRange(AnalysisRange(start: start, end: position), replacing: nil)
    }

    func cancelRange() { recordEdit { rangeStart = nil } }

    func focusRange(_ range: AnalysisRange) {
        focusedRangeStart = range.id
        seek(to: range.start)
    }

    func trimRange(_ range: AnalysisRange, replacing previous: AnalysisRange?) {
        guard canDragRange, range.start.isFinite, range.end.isFinite,
              range.start >= 0, range.end <= duration,
              range.duration >= AnalysisRange.minimumLength - 0.000_001,
              range != previous,
              previous != nil || range.start > 0 || range.end < duration else { return }
        saveRange(range, replacing: previous)
    }

    func preciseRange(start: String, end: String, replacing previous: AnalysisRange?) -> AnalysisRange? {
        guard canDragRange, let lower = AnalysisRange.parseTime(start), let upper = AnalysisRange.parseTime(end),
              upper - lower >= AnalysisRange.minimumLength - 0.000_001, upper <= duration,
              !analysisRanges.contains(where: { $0 != previous && lower <= $0.end && $0.start <= upper })
        else { return nil }
        return AnalysisRange(start: lower, end: upper)
    }

    func nudgedRange(start: Bool, by delta: Double) -> AnalysisRange? {
        guard canDragRange, delta.isFinite, let range = focusedAnalysisRange,
              let index = analysisRanges.firstIndex(of: range) else { return nil }
        // Keep a source time tick between adjacent selections so a nudge never merges them.
        let tick = 1.0 / 60_000
        let next: AnalysisRange
        if start {
            let lower = index > 0 ? analysisRanges[index - 1].end + tick : 0
            let upper = range.end - AnalysisRange.minimumLength
            guard lower <= upper else { return nil }
            next = AnalysisRange(start: max(lower, min(upper, range.start + delta)), end: range.end)
        } else {
            let lower = range.start + AnalysisRange.minimumLength
            let upper = index + 1 < analysisRanges.count ? analysisRanges[index + 1].start - tick : duration
            guard lower <= upper else { return nil }
            next = AnalysisRange(start: range.start, end: min(upper, max(lower, range.end + delta)))
        }
        let change = start ? next.start - range.start : next.end - range.end
        return change * delta > 0 && abs(change) > 0.000_001 ? next : nil
    }

    func nudgeAnalysisRange(start: Bool, by delta: Double) {
        guard let next = nudgedRange(start: start, by: delta) else { return }
        pausePlayback()
        trimRange(next, replacing: focusedAnalysisRange)
        seek(to: start ? next.start : next.end)
    }

    func rangeAdjustedToPlayhead(start: Bool) -> AnalysisRange? {
        guard let range = focusedAnalysisRange else {
            // With the whole video selected, O trims its end and keeps the source start.
            guard !start, canDragRange, position >= AnalysisRange.minimumLength, position < duration else { return nil }
            return AnalysisRange(start: 0, end: position)
        }
        let boundary = start ? range.start : range.end
        guard let next = nudgedRange(start: start, by: position - boundary),
              abs((start ? next.start : next.end) - position) < 0.000_001 else { return nil }
        return next
    }

    func setAnalysisRangeBoundaryAtPlayhead(start: Bool) {
        guard let next = rangeAdjustedToPlayhead(start: start) else { return }
        pausePlayback()
        trimRange(next, replacing: focusedAnalysisRange)
    }

    func addRangeNearPlayhead() {
        guard canDragRange, !analysisRanges.isEmpty else { return }
        let gapPadding = 0.05
        var gaps: [AnalysisRange] = []
        var start = 0.0
        for range in analysisRanges {
            gaps.append(AnalysisRange(start: start, end: range.start - gapPadding))
            start = range.end + gapPadding
        }
        gaps.append(AnalysisRange(start: start, end: duration))
        func distance(to gap: AnalysisRange) -> Double {
            max(0, gap.start - position, position - gap.end)
        }
        guard let gap = gaps.filter({ $0.duration >= AnalysisRange.minimumLength })
            .min(by: { distance(to: $0) < distance(to: $1) }) else {
            status = "当前没有可新增选段的空白。可以先缩短已选片段。"
            return
        }
        let length = min(gap.duration, max(1, min(12, duration * 0.06)))
        let near = min(gap.end - length, max(gap.start, position))
        saveRange(AnalysisRange(start: near, end: near + length), replacing: nil)
        seek(to: near)
    }

    private func saveRange(_ range: AnalysisRange, replacing previous: AnalysisRange?) {
        recordEdit {
            analysisRanges = AnalysisRange.merged(
                analysisRanges.filter { $0.id != previous?.id } + [range]
            )
            focusedRangeStart = analysisRanges.first { $0.start <= range.start && $0.end >= range.end }?.id
            rangeStart = nil
        }
        status = "已更新选段。拖动把手可继续调整。"
    }

    func removeRange(_ range: AnalysisRange) {
        recordEdit {
            analysisRanges.removeAll { $0.id == range.id }
            if focusedRangeStart == range.id { focusedRangeStart = analysisRanges.first?.id }
        }
    }

    func useFullVideo() {
        recordEdit {
            analysisRanges = []
            rangeStart = nil
            focusedRangeStart = nil
        }
    }

    func analyze(quickHighlights: Bool = true) {
        guard showingEditor, source != nil, operation == nil, rangeStart == nil else { return }
        if clipMode == .highlights && quickHighlights {
            if let scoringTable {
                runQuickHighlights(table: scoringTable)
            } else {
                pausePlayback()
                calibrationAction = .quickHighlights
                calibrationRequest = UUID()
            }
            return
        }
        if useVideoForRallies && scoringTable == nil, let table = currentScan?.table { scoringTable = table }
        if useVideoForRallies && scoringTable == nil {
            requestCutCalibration()
            return
        }
        let ranges = detectionRanges()
        guard !ranges.isEmpty else { return }
        let table = useVideoForRallies ? scoringTable : nil
        runAnalysis(ranges: ranges, visualRanges: detectionRanges(leadIn: 0.65), table: table)
    }

    private func runQuickHighlights(table: TableCorners) {
        guard let source, operation == nil else { return }
        let ranges = detectionRanges(leadIn: 0.65)
        guard !ranges.isEmpty else { return }
        pausePlayback()
        let turns = scoreboard.turns
        let sensitivity = sensitivity
        let cache = highlightCache
        operation = Self.highlightSearchOperation
        progress = 0
        status = ""
        job = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let result = try await PointDetector.findHighlights(source, ranges: ranges, table: table,
                                                                    turns: turns, sensitivity: sensitivity, cache: cache) {
                    [weak self] fraction in await self?.setProgress(fraction)
                }
                try Task.checkCancellation()
                await self?.finishQuickHighlights(result)
            } catch { await self?.endOperation(error) }
        }
    }

    private func finishQuickHighlights(_ result: PointDetector.HighlightSearchResult) {
        applyAnalysis(result.clips, checkedVideo: true, visualStarts: false, quick: true)
        if result.reusedBlocks > 0 { status += " · 复用了原片画面扫描" }
    }

    func reuseHighlightCalibration() {
        guard operation == nil, let source else { return }
        let original = source.resolvingSymlinksInPath().standardizedFileURL
        for entry in recentProjects where entry.id != currentProjectHistoryID {
            guard let project = try? readProject(at: entry.id),
                  project.source.resolvingSymlinksInPath().standardizedFileURL == original,
                  project.edit.scoreboard.turns == scoreboard.turns,
                  let table = project.table, table.layout != nil else { continue }
            scoringTable = table
            status = "已沿用「\(entry.title)」的球台，可以复用相同范围的画面扫描。"
            scheduleRecovery()
            return
        }
        status = "这段原片没有可沿用的同方向球台标记。"
    }

    func prepareHighlightIndex() {
        guard showingEditor, source != nil, operation == nil, rangeStart == nil else { return }
        if let scoringTable { prepareHighlightIndex(table: scoringTable) }
        else {
            pausePlayback()
            calibrationAction = .indexFullHighlights
            calibrationRequest = UUID()
        }
    }

    private func prepareHighlightIndex(table: TableCorners) {
        guard let source, operation == nil else { return }
        pausePlayback()
        let turns = scoreboard.turns
        let cache = highlightCache
        let ranges = analysisRanges
        operation = Self.highlightIndexOperation
        progress = 0
        status = ""
        job = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let count = try await PointDetector.prepareHighlightIndex(source, ranges: ranges, table: table, turns: turns, cache: cache) {
                    [weak self] fraction in await self?.setProgress(fraction)
                }
                try Task.checkCancellation()
                await self?.finishHighlightIndex(count)
            } catch { await self?.endOperation(error) }
        }
    }

    private func finishHighlightIndex(_ count: PointDetector.HighlightScanCount) {
        status = count.indexed == 0 ? "当前范围已有画面扫描。" : "当前范围已预扫，可复用画面结果。"
        endOperation()
    }

    func checkOpenings() {
        guard offersOpeningCheck, operation == nil, rangeStart == nil,
              let first = uncheckedOpeningRanges.first else { return }
        if let table = scoringTable ?? matchingOpeningCalibration() {
            checkOpenings(table: table)
        } else {
            seek(to: min(first.start + 2, first.end - 0.05))
            calibrationAction = .supplementOpening
            calibrationRequest = UUID()
        }
    }

    private func matchingOpeningCalibration() -> TableCorners? {
        guard let source, !analysisRanges.isEmpty else { return nil }
        for recent in recentProjects where recent.ranges == analysisRanges {
            guard let data = try? Data(contentsOf: recent.id),
                  let project = try? JSONDecoder().decode(Project.self, from: data),
                  project.source.standardizedFileURL == source.standardizedFileURL,
                  project.edit.crop == crop, project.edit.scoreboard.turns == scoreboard.turns,
                  let table = project.table, table.layout != nil else { continue }
            return table
        }
        return nil
    }

    private func checkOpenings(table: TableCorners) {
        guard offersOpeningCheck, operation == nil, rangeStart == nil else { return }
        let windows = uncheckedOpeningRanges
        let markers = scoreboard.games.compactMap(\.openingServeTime)
        let audio = windows.map { window in
            let start = markers.first { window.start <= $0 && $0 < window.end } ?? window.start
            return AnalysisRange(start: start, end: window.end)
        }
        runAnalysis(ranges: audio, visualRanges: windows, table: table, checkingOpenings: true)
    }

    private func runAnalysis(ranges: [AnalysisRange], visualRanges: [AnalysisRange], table: TableCorners?,
                             checkingOpenings: Bool = false, reviewAfterCut: TableCorners? = nil) {
        guard let source, !ranges.isEmpty, table == nil || !visualRanges.isEmpty else { return }
        pausePlayback()
        let length = duration
        let setting = sensitivity
        let tailSeconds = reactionSeconds
        let removed = rejectedRallies.map { AnalysisRange(start: $0.start, end: $0.end) }
        let gap = rallyGap
        let gameStarts = scoreboard.gameStarts
        let openingServes = scoreboard.games.compactMap(\.openingServeTime)
        let turns = scoreboard.turns
        let visualStarts = !checkingOpenings && table != nil && useVisualServeDetection
        let useRules = !checkingOpenings && !visualStarts && clipMode == .allRallies && table != nil
        let selectedRanges = analysisRanges
        let cachedScan = currentScan
        let fixed = protectedRallies
        let savedCuts = rallies.filter { !GameAudit.canDiscardCandidate($0, board: scoreboard) }
            .map { AnalysisRange(start: $0.start, end: $0.end) }
        let recheckedCuts = fixed.filter { $0.reconstruction?.serviceStartRepair != nil && !scoreboard.isNonPoint($0) }
        let serviceLets = rallies.filter(scoreboard.isServiceLet).map { AnalysisRange(start: $0.start, end: $0.end) }
        let reviewedGaps = scoreboard.games.flatMap { $0.reviewedCoverage ?? [] }.filter {
            [.opening, .gap, .recovered].contains($0.kind)
        }.map(\.range)
        if reviewAfterCut != nil {
            operation = "\(MatchVideoReview.title) · 查找回合"
        } else {
            operation = checkingOpenings ? "补查开局" : (table == nil ? "分析击球声" : "分析画面与声音")
        }
        progress = 0
        status = ""
        job = AnalysisVideoReport.job { [weak self] in
            do {
                let audio: RallyDetector.AudioEvidence
                do {
                    audio = try await RallyDetector.analyzeEvidence(
                        source, duration: length, sensitivity: setting, ranges: ranges, rallyGap: gap, gameStarts: gameStarts
                    ) { [weak self] fraction in await self?.setProgress(fraction * (table == nil ? 1 : 0.25)) }
                } catch MediaError.noAudio where table != nil {
                    audio = RallyDetector.AudioEvidence()
                }
                var candidates: [Rally]
                var scan: TimelineEventScan?
                if let table {
                    candidates = try await PointDetector.findRallies(
                        source, duration: length, ranges: visualRanges, audio: audio.rallies,
                        softImpacts: audio.softImpacts, table: table,
                        gameStarts: gameStarts, openingServes: openingServes,
                        rallyGap: gap, visualStarts: visualStarts, turns: turns
                    ) { [weak self] fraction in await self?.setProgress(0.25 + fraction * (useRules ? 0.40 : 0.60)) }
                    if useRules, let layout = table.rotated(turns).layout {
                        if let cachedScan, cachedScan.table == table, cachedScan.detectorVersion == TimelineEventScan.currentVersion {
                            scan = cachedScan
                        } else {
                            let video = try await PointDetector.scanTimelineEvents(source, duration: length, ranges: selectedRanges,
                                gameStarts: gameStarts, table: layout, turns: turns) { [weak self] fraction in
                                await self?.setProgress(0.65 + fraction * 0.16)
                            }
                            let fullAudio: RallyDetector.AudioEvidence
                            if openingServes.isEmpty { fullAudio = audio }
                            else {
                                do {
                                    fullAudio = try await RallyDetector.analyzeEvidence(source, duration: length, sensitivity: setting,
                                        ranges: selectedRanges, gameStarts: gameStarts) { _ in }
                                } catch MediaError.noAudio { fullAudio = .init() }
                            }
                            scan = TimelineEventScan(table: table, ranges: selectedRanges, gameStarts: gameStarts, turns: turns,
                                sensitivity: setting, events: (video.events + TimelineEvent.audioMarkers(fullAudio)).sorted { $0.time < $1.time },
                                endingFlights: video.flights, coordinated: video.coordinated, reaches: video.reaches, individual: video.individual)
                            if let cachedScan, cachedScan.table == table { scan?.decisions = cachedScan.decisions }
                        }
                    }
                    let servers = try await PointDetector.scan(source, duration: length, rallies: candidates, table: table, serving: true, turns: turns, ranges: selectedRanges) {
                        [weak self] fraction in await self?.setProgress(0.81 + fraction * (useRules ? 0.10 : 0.19))
                    }
                    for i in candidates.indices { candidates[i].observedServeSide = servers[candidates[i].id] }
                    if var observed = scan, let layout = table.rotated(turns).layout {
                        let gameScopes = analysisScopes(duration: length, ranges: selectedRanges, gameStarts: gameStarts)
                        let reconstruction = RallyReconstruction.evaluate(observed.events, scopes: gameScopes, gap: gap,
                                                                          decisions: observed.decisions, lets: serviceLets)
                        var ignored: Set<TimelineEvent.Key> = []
                        let flights = observed.endingFlights ?? []
                        let reconciled = reconstruction.reconcile(candidates, scopes: visualRanges, protected: fixed,
                                                                   flights: flights) { ignored.insert($0) }
                        let transferCrossings = Set(reconstruction.ballTransfers.map(\.crossing))
                        let evidence = observed.events.filter { event in
                            !transferCrossings.contains(event.id) && observed.decisions[event.id] != .exclude && !serviceLets.contains {
                                $0.start <= event.time && event.time < $0.end
                            }
                        }
                        let retained = Set(observed.decisions.compactMap { $0.value == .retain ? $0.key : nil })
                        // Protected cuts skip the local serve recheck. Their saved evidence can
                        // still disqualify a separate candidate built from the replaced toss.
                        let eventIDs = Set(observed.events.map(\.id))
                        let recheckedServes = recheckedCuts.reduce(into: [TimelineEvent.Key: Double]()) { starts, clip in
                            guard let repair = clip.verifiedServiceStart(observed.decisions),
                                  eventIDs.contains(repair.earlier), eventIDs.contains(repair.toss),
                                  repair.impact.map(eventIDs.contains) ?? true else { return }
                            starts[repair.earlier] = min(starts[repair.earlier] ?? clip.start, clip.start)
                        }
                        // Removed events are absent from evidence. Keep their times as
                        // barriers so the flight-only fallback cannot recreate them.
                        let exclusions = observed.decisions.compactMap { key, decision in
                            decision == .exclude ? AnalysisRange(start: key.time, end: key.time.nextUp) : nil
                        }
                        candidates = try await PointDetector.recheckRallyCuts(source, cuts: reconciled, scopes: visualRanges,
                            protected: fixed, evidence: evidence, baselineFlights: flights, retainedEvents: retained,
                            reviewedGaps: reviewedGaps + serviceLets + exclusions, recheckedServes: recheckedServes, table: layout, turns: turns) { [weak self] fraction in
                            await self?.setProgress(0.91 + fraction * 0.09)
                        }
                        let retainedRanges = retained.map { AnalysisRange(start: $0.time, end: $0.time.nextUp) }
                        let cutScopes = analysisScopes(duration: length, ranges: visualRanges, gameStarts: gameStarts)
                        let protected = savedCuts + reviewedGaps + serviceLets + exclusions + retainedRanges
                        let paired = observed.coordinated ?? []
                        let individual = observed.individual ?? []
                        candidates = GameAudit.consolidate(candidates, scopes: cutScopes, events: evidence,
                            flights: flights, blocked: protected, coordinated: paired,
                            reaches: observed.reaches ?? [], individual: individual)
                        candidates = ExchangeCutReview.refine(candidates, scopes: cutScopes, events: evidence,
                            tracks: flights, paired: paired, individual: individual, blocked: protected + removed,
                            reaction: tailSeconds)
                        observed.isolatedImpacts = ignored.isEmpty ? nil : ignored
                        scan = observed
                    }
                } else {
                    candidates = audio.rallies
                }
                try Task.checkCancellation()
                try AnalysisVideoReport.current?.checkReadable()
                if checkingOpenings, let table {
                    await self?.applyOpeningCheck(candidates, ranges: visualRanges, table: table)
                } else {
                    await self?.applyAnalysis(candidates, checkedVideo: table != nil, visualStarts: visualStarts,
                                              reviewAfterCut: reviewAfterCut, scan: scan)
                }
            } catch {
                await self?.endOperation(error)
            }
        }
    }

    private func applyOpeningCheck(_ candidates: [Rally], ranges: [AnalysisRange], table: TableCorners) {
        var added: [Rally] = []
        for var candidate in candidates.sorted(by: { $0.start < $1.start }) {
            guard candidate.visualVerified || candidate.motionEnd != nil,
                  let window = ranges.first(where: { $0.start <= candidate.pointTime && candidate.pointTime < $0.end }),
                  !rejectedRallies.contains(where: { $0.matches(candidate) }) else { continue }
            let point = candidate.pointTime
            let occupied = rallies + added
            guard !occupied.contains(where: { existing in
                abs(existing.pointTime - point) < 0.55 ||
                    (existing.start <= point && point < existing.end) ||
                    (candidate.start <= existing.pointTime && existing.pointTime <= candidate.endWithoutReaction)
            }) else { continue }
            let previousEnd = occupied.lazy.filter { $0.end <= point }.map(\.end).max() ?? window.start
            let nextStart = occupied.lazy.filter { $0.start > point }.map(\.start).min() ?? window.end
            candidate.start = max(window.start, previousEnd, candidate.start)
            candidate.end = min(window.end, nextStart, candidate.end)
            guard candidate.duration >= Rally.minimumLength, candidate.start < point, point < candidate.end else { continue }
            candidate.included = (clipMode == .allRallies || candidate.hasVisualHighlightEvidence) &&
                !needsRallyConfirmation(candidate)
            added.append(candidate)
        }
        // Establish every start before adding reaction time so the tail of
        // one recovered clip cannot cover the next serve.
        for i in added.indices {
            let point = added[i].pointTime
            let existingStart = rallies.first(where: { $0.start > point })?.start ?? duration
            let recoveredStart = added.indices.contains(i + 1) ? added[i + 1].start : duration
            let limit = reactionLimit(for: added[i], nextStart: min(existingStart, recoveredStart), scopes: ranges)
            added[i].extendForReaction(to: min(limit, point + reactionSeconds))
        }
        scoringTable = table
        recordEdit {
            checkedOpeningRanges.append(contentsOf: ranges)
            if !added.isEmpty {
                rallies = (rallies + added).sorted { $0.start < $1.start }
                editorPane = .rallies
            }
        }
        status = added.isEmpty ? "开局已补查，未发现新的回合。" : "开局已补回 \(added.count) 段，原有剪点和比分已保留。"
        endOperation()
        if let first = added.first {
            timelineWindow = nil
            select(first)
        }
    }

    private func applyAnalysis(_ candidates: [Rally], checkedVideo: Bool, visualStarts: Bool, quick: Bool = false,
                               reviewAfterCut: TableCorners? = nil, scan: TimelineEventScan? = nil) {
        let candidates = candidates.filter(includesRally)
        if quick && candidates.isEmpty {
            status = "没有找到画面证据足够的精彩候选。"
            endOperation()
            return
        }
        let previousIDs = Set(rallies.map(\.id))
        let kept = protectedRallies
        if let scan {
            timelineEventScan = scan
        }
        let keptIDs = Set(kept.map(\.id))
        var unmatched = rallies.filter { !keptIDs.contains($0.id) }
        let fresh = candidates.filter { candidate in
            !kept.contains { existing in
                if existing.start <= candidate.pointTime && candidate.pointTime <= existing.end { return true }
                if candidate.repeatsReviewedExchange(existing) { return true }
                // A recovered clip can trail a reviewed point with unrelated sound.
                // Keep the reviewed cut when the candidate covers nearly all of it.
                guard candidate.softAudioRecovery == true, existing.isBoundaryConfirmed else { return false }
                let overlap = min(existing.end, candidate.end) - max(existing.start, candidate.start)
                if candidate.impulseCount == 0, overlap >= 2,
                   existing.start <= candidate.start, candidate.start < existing.end {
                    return true
                }
                guard abs(existing.start - candidate.start) <= 2,
                      candidate.end <= existing.end + 4.5 else { return false }
                return overlap >= existing.duration * 0.8
            } && !rejectedRallies.contains { $0.matches(candidate) }
        }.map { candidate in
            var candidate = candidate
            let nearby = unmatched.indices.filter { index in
                let old = unmatched[index]
                guard old.start < candidate.end && candidate.start < old.end else { return false }
                if abs(old.pointTime - candidate.pointTime) < 0.28 { return true }
                if let repair = candidate.reconstruction?.serviceStartRepair,
                   old.reconstruction?.first == repair.earlier.time { return true }
                // Revising an audio ending can move the point by seconds. Keep
                // the original identity and reviews when the audio clip is unchanged.
                return (old.reconstruction?.originalAudioPoint != nil || candidate.reconstruction?.originalAudioPoint != nil)
                    && old.lastImpact != nil && old.lastImpact == candidate.lastImpact
                    && abs(old.start - candidate.start) < 0.28
            }
            if nearby.count == 1, let index = nearby.first {
                let old = unmatched.remove(at: index)
                candidate.id = old.id
                candidate.lossStage = old.lossStage
                candidate.serverOverride = old.serverOverride
                candidate.serviceRunOffset = old.serviceRunOffset
                candidate.serviceRunRevision = old.serviceRunRevision
                candidate.serveReceiveNote = old.serveReceiveNote
                if old.serveFramesReviewed == true || candidate.observedServeSide == nil {
                    candidate.observedServeSide = old.observedServeSide
                    candidate.serveFramesReviewed = old.serveFramesReviewed
                }
                if old.excludedAsDuplicate {
                    candidate.excludedAsDuplicate = true
                    candidate.included = false
                }
            }
            return candidate
        }
        let scopedEnds = analysisScopes(duration: duration, ranges: analysisRanges, gameStarts: scoreboard.gameStarts)
        let ordered = (kept + fresh).sorted { $0.start < $1.start }
        let adjusted = ordered.enumerated().map { index, item in
            guard !keptIDs.contains(item.id) else { return item }
            let next = index + 1 < ordered.count ? ordered[index + 1].start : duration
            var rally = item
            let nextBoundary = min(next, rally.reconstruction?.nextService ?? next, rally.reconstruction?.reactionEndLimit ?? next)
            let limit = reactionLimit(for: rally, nextStart: nextBoundary, scopes: scopedEnds)
            let anchor = reactionSeconds > 0 ? rally.reconstruction?.followThroughEnd ?? rally.pointTime : rally.pointTime
            rally.extendForReaction(to: min(limit, anchor + reactionSeconds))
            if var explanation = rally.reconstruction {
                let note = "自动剪点 " + sequenceTime(rally.start) + " – " + sequenceTime(rally.end) +
                    String(format: "，回合后保留设置 %.2f 秒", reactionSeconds)
                explanation.cutNotes = (explanation.cutNotes ?? []) + [note]
                rally.reconstruction = explanation
            }
            return rally
        }
        recordEdit {
            lastAnalysisUsedVideo = checkedVideo
            checkedOpeningRanges = []
            for old in unmatched { scoreboard.removeReview(for: old) }
            for clip in adjusted where !keptIDs.contains(clip.id) { scoreboard.updateReviewTime(for: clip) }
            rallies = adjusted
            if selection == nil { selectedID = rallies.first?.id }
            if let selection { reviewGameStart = scoreboard.gameID(at: selection.pointTime) }
            if quick {
                let picked = Set(rankedHighlights(from: fresh).prefix(10).map(\.id))
                for index in rallies.indices where !keptIDs.contains(rallies[index].id) {
                    rallies[index].included = picked.contains(rallies[index].id) && canExportRally(rallies[index])
                }
                if let first = rallies.first(where: { picked.contains($0.id) }) { selectedID = first.id }
            } else {
                applyModeSelection()
                if scan != nil {
                    for index in rallies.indices where keptIDs.contains(rallies[index].id) {
                        if let saved = kept.first(where: { $0.id == rallies[index].id }) { rallies[index].included = saved.included }
                    }
                }
            }
            editorPane = .rallies
        }
        coverageCandidates = [:]
        if scan != nil { rebuildEvents() }
        if quick {
            let matching = rankedHighlights(from: rallies).count
            status = matching == 0 ? "没有找到「\(highlightFocus.rawValue)」，可切换类型查看其他候选。" :
                "「\(highlightFocus.rawValue)」\(matching) 段 · 可直接切换精彩类型"
        } else if visualStarts {
            status = fresh.isEmpty ? "没有找到满足动作条件的回合。请检查选段和球台标记。" :
                "根据画面和击球声找到 \(fresh.count) 段回合候选。"
        } else if scan != nil {
            status = "事件复盘完成 · 新分析 \(fresh.count) 段 · 保留 \(kept.count) 段 · 选中回合后点「查看事件顺序图」。"
        } else if checkedVideo {
            if candidates.isEmpty {
                status = "未检出完整轨迹或清晰击球声。可查看球台标记，或手动添加片段。"
            } else {
                let verified = fresh.count(where: \.visualVerified)
                let suspected = fresh.count(where: needsRallyConfirmation)
                status = "完整球路 \(verified) 段，声音候选 \(fresh.count - verified) 段。\(suspected) 段证据较弱，待确认。"
            }
        } else if candidates.isEmpty {
            status = "没有找到清晰的击球声。可以提高灵敏度，或手动添加片段。"
        } else if clipMode == .highlights && !rallies.contains(where: { $0.isAutomatic && $0.included }) {
            status = "只找到短回合。可切换到「每个回合」，或手动勾选。"
        } else {
            status = "找到 \(fresh.count) 段候选。可逐段预览，再拖动剪点、拆分或合并。"
        }
        if let notice = AnalysisVideoReport.current?.notice, !notice.isEmpty {
            status = notice + " " + status
        }
        endOperation()
        if let reviewAfterCut {
            reviewExistingCuts(table: reviewAfterCut, added: adjusted.map(\.id).filter { !previousIDs.contains($0) })
            return
        }
        if quick {
            if let selection { select(selection) }
            return
        }
        if clipMode == .allRallies && !rallies.isEmpty { coverageReviewReady = UUID() }
        if scoreboard.sourceRegion != nil && showingEditor { readSourceScore() }
        else if supplementsScore && showingEditor && !rallies.isEmpty {
            startSupplementScoring()
        }
    }

    func setClipMode(_ mode: ClipMode) {
        guard operation == nil, mode != clipMode else { return }
        recordEdit {
            clipMode = mode
            if mode == .allRallies, let selection { reviewGameStart = scoreboard.gameID(at: selection.pointTime) }
            applyModeSelection()
        }
        if !rallies.isEmpty { status = "「\(mode.rawValue)」已勾选 \(includedCount) 段。" }
    }

    func resetModeSelection() {
        recordEdit { applyModeSelection() }
    }

    private func applyModeSelection() {
        if clipMode == .allRallies {
            for index in rallies.indices where rallies[index].isAutomatic && !rallies[index].excludedAsDuplicate {
                rallies[index].included = canExportRally(rallies[index])
            }
            return
        }
        let top = Set(rallies.filter {
            ($0.highlightReview ?? (!scoreboard.isNoServeSegment($0) && $0.hasVisualHighlightEvidence)) && canExportRally($0)
        }.sorted {
            $0.score == $1.score ? $0.start < $1.start : $0.score > $1.score
        }.prefix(10).map(\.id))
        for index in rallies.indices where rallies[index].isAutomatic {
            rallies[index].included = top.contains(rallies[index].id)
        }
    }

    func selectAll() {
        let include = rallies.contains { !$0.included && canExportRally($0) }
        recordEdit {
            for index in rallies.indices where canExportRally(rallies[index]) { rallies[index].included = include }
        }
    }

    func setIncluded(_ included: Bool, ids: Set<UUID>) {
        guard operation == nil else { return }
        recordEdit {
            for index in rallies.indices where ids.contains(rallies[index].id) && canExportRally(rallies[index]) {
                rallies[index].included = included
            }
        }
    }

    func toggle(_ id: UUID) {
        guard let index = rallies.firstIndex(where: { $0.id == id }), canExportRally(rallies[index]) else { return }
        recordEdit { rallies[index].included.toggle() }
    }

    private func locate(_ rally: Rally, at target: Double) {
        selectedID = rally.id
        reviewGameStart = scoreboard.gameID(at: rally.pointTime)
        if let window = timelineWindow, target < window.start || target > window.end {
            let start = max(0, min(duration - window.duration, target - window.duration / 2))
            timelineWindow = AnalysisRange(start: start, end: start + window.duration)
        }
    }

    func select(_ rally: Rally, at seconds: Double? = nil) {
        let target = seconds ?? rally.start
        locate(rally, at: target)
        seek(to: target)
    }

    func adjacentRally(offset: Int) -> Rally? {
        let clips = visibleRallies
        guard let index = clips.firstIndex(where: { $0.id == selectedID }),
              clips.indices.contains(index + offset) else { return nil }
        return clips[index + offset]
    }

    func seek(to seconds: Double) {
        pausePlayback()
        position = boundedSourceTime(seconds)
        player.seek(to: time(position), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func movePlayhead(by interval: Double) {
        guard playbackReady, operation == nil, interval.isFinite, interval != 0 else { return }
        if let gap = currentGap {
            seekInGap(gap, to: position + interval)
            return
        }
        if let clock = foldedRallyClock {
            let target = clock.offset(at: position) + interval
            scrubTimeline(to: clock.sourceTime(at: target, preferPreviousEnd: interval < 0))
            return
        }
        let offset = min(navigationDuration, max(0, navigationOffset(at: position) + interval))
        seek(to: sourceTime(atOffset: offset, preferPreviousEnd: interval < 0))
        if showingEditor, editorPane != .scope, timelineWindow == nil {
            let game = scoreboard.gameID(at: position)
            if reviewGameStart != game { reviewGameStart = game }
        }
    }

    func rally(at seconds: Double, folded: Bool = false) -> Rally? {
        func contains(_ rally: Rally) -> Bool {
            rally.start <= seconds && (folded ? seconds < rally.end && isFoldableRally(rally) : seconds <= rally.end)
        }
        if let selection, contains(selection) { return selection }
        if let clip = rallies.first(where: contains) { return clip }
        // The last frame of a folded rail can refer to an exact source out point.
        return folded ? rallies.last { isFoldableRally($0) && $0.end == seconds } : nil
    }

    func scrubTimeline(to seconds: Double) {
        let folded = foldsRallyTimeline && showingEditor && editorPane == .rallies
        if let rally = rally(at: seconds, folded: folded) {
            select(rally, at: seconds)
        } else {
            selectedID = nil
            if clipMode == .allRallies && timelineWindow != nil { reviewGameStart = scoreboard.gameID(at: seconds) }
            seek(to: seconds)
        }
    }

    func preview(_ rally: Rally) {
        guard playbackReady, operation == nil else { return }
        pausePlayback()
        playFromRally(rally)
    }

    // Keep scrubbing and playback on the same side of a shared cut.
    func seekInRally(_ clip: Rally, elapsed: Double) {
        guard playbackReady, operation == nil, selection == clip, elapsed.isFinite else { return }
        seek(to: max(clip.start, min(clip.start + elapsed, rallyPreviewEnd(clip).seconds)))
    }

    func atRallyEnd(_ clip: Rally) -> Bool {
        time(position) >= rallyPreviewEnd(clip)
    }

    func toggleRallyPlayback(_ clip: Rally) {
        guard playbackReady, operation == nil, selection == clip else { return }
        if isPreviewingRallies {
            toggleRallySequencePlayback()
        } else if player.timeControlStatus != .paused || previewRequest != nil || previewEnd != nil {
            pausePlayback()
        } else if let autoplay, autoplay.starsOnly {
            startAutoplay()
        } else {
            playFromRally(clip, from: atRallyEnd(clip) ? nil : position)
        }
    }

    func previewRange(_ range: AnalysisRange) {
        focusedRangeStart = range.id
        playPreview(from: range.start, to: range.end)
    }

    @Published private(set) var listPreviewIDs: Set<UUID> = []

    // A list is a temporary playback queue, independent of the global autoplay
    // mode and of the persistent export checkboxes.
    func toggleListPreview(_ ids: Set<UUID>) {
        guard !ids.isEmpty, showingEditor, playbackReady, operation == nil, editorPane != .scope else { return }
        if isPreviewingRallies, listPreviewIDs == ids {
            toggleRallySequencePlayback()
            return
        }
        let clips = rallies.filter { ids.contains($0.id) && includesRally($0) && isFoldableRally($0) }
        guard !clips.isEmpty else { return }
        playRallySequence(clips)
        listPreviewIDs = Set(clips.map(\.id))
    }

    func previewListItem(_ clip: Rally) {
        let queue = listPreviewIDs
        guard queue.contains(clip.id) else { preview(clip); return }
        let clips = rallies.filter { queue.contains($0.id) }
        guard let index = clips.firstIndex(where: { $0.id == clip.id }) else { return }
        let paused = isRallyPreviewPaused
        playRallySequence(Array(clips[index...]))
        listPreviewIDs = queue
        isRallyPreviewPaused = paused
    }

    func toggleRallyPreview(ids: Set<UUID>? = nil) {
        guard showingEditor, playbackReady, operation == nil, editorPane != .scope else { return }
        if isPreviewingRallies, ids == nil {
            toggleRallySequencePlayback()
            return
        }
        playRallySequence(exportClips(ids: ids))
    }

    func toggleAutoplay(_ mode: Autoplay) {
        if autoplay == mode {
            autoplay = nil
            guard isAutoplaying else { return }
            // Keep the in-flight seek and out point. Only cancel advancement.
            if isRallyPreviewPaused {
                pausePlayback()
            } else {
                isAutoplaying = false
                isPreviewingRallies = false
            }
            return
        }
        guard showingEditor, editorPane == .rallies, operation == nil, playbackReady,
              rallies.contains(where: { eligibleForAutoplay($0, mode: mode) }) else { return }
        autoplay = mode
        startAutoplay()
    }

    private func eligibleForAutoplay(_ clip: Rally, mode: Autoplay) -> Bool {
        switch mode {
        case .all: return isFoldableRally(clip)
        case .checked: return clip.included && canExportRally(clip)
        case .highlights: return clip.highlightStars > 0 && isFoldableRally(clip)
        case .exceptional: return clip.highlightStars == 2 && isFoldableRally(clip)
        }
    }

    func autoplayCount(_ mode: Autoplay) -> Int {
        rallies.lazy.filter { self.eligibleForAutoplay($0, mode: mode) }.count
    }

    // Playback may skip ordinary rallies. Editing always uses the real neighbors.
    func highlightNeighbor(of clip: Rally, previous: Bool) -> Rally? {
        guard let autoplay, autoplay.starsOnly,
              let i = rallies.firstIndex(where: { $0.id == clip.id }) else { return nil }
        if previous {
            return rallies[..<i].last { eligibleForAutoplay($0, mode: autoplay) }
        }
        return rallies[(i + 1)...].first { eligibleForAutoplay($0, mode: autoplay) }
    }

    private func startAutoplay() {
        guard let autoplay else { return }
        let playhead = time(position)
        let selected = selection.flatMap { clip in
            eligibleForAutoplay(clip, mode: autoplay) && time(clip.start) <= playhead &&
                playhead < rallyPreviewEnd(clip) ? clip : nil
        }
        let first = selected ?? rallies.first { playhead < rallyPreviewEnd($0) && eligibleForAutoplay($0, mode: autoplay) }
        pausePlayback()
        if let first {
            playFromRally(first, from: position)
        } else if autoplay.starsOnly, let restart = rallies.first(where: { eligibleForAutoplay($0, mode: autoplay) }) {
            // Only an explicit play action can restart after the last highlight.
            playFromRally(restart)
        }
    }

    private func playFromRally(_ clip: Rally, from start: Double? = nil) {
        if autoplay != nil, showingEditor, editorPane == .rallies {
            isAutoplaying = true
            isPreviewingRallies = true
        }
        beginRallyPreview(clip, from: start)
    }

    // Re-read edits and checkmarks at each cut, without replaying overlapping frames.
    private func nextAutoplayRally(after seam: CMTime) -> Rally? {
        guard let autoplay, let index = rallies.firstIndex(where: { $0.id == previewRallyID }) else { return nil }
        return rallies[(index + 1)...].first {
            rallyPreviewEnd($0) > seam && eligibleForAutoplay($0, mode: autoplay)
        }
    }

    private func toggleRallySequencePlayback() {
        isRallyPreviewPaused.toggle()
        if isRallyPreviewPaused {
            player.pause()
        } else if previewRequest == nil, !finishPreviewIfReached(player.currentTime()) {
            player.rate = rallyPlaybackRate
        }
    }

    var rankedHighlights: [Rally] { rankedHighlights(from: rallies) }
    var topHighlights: [Rally] { Array(rankedHighlights.prefix(10)) }

    private func rankedHighlights(from clips: [Rally]) -> [Rally] {
        clips.compactMap { rally -> (Rally, Double)? in
            guard canExportRally(rally), rally.highlightReview != false, !scoreboard.isNonPoint(rally),
                  let suggestion = rally.reviewSuggestion, let score = highlightFocus.score(suggestion) else { return nil }
            return (rally, score)
        }.sorted { $0.1 == $1.1 ? $0.0.start < $1.0.start : $0.1 > $1.1 }
            .map(\.0)
    }

    func previewTopHighlights() {
        guard clipMode == .highlights, showingEditor, editorPane == .rallies, playbackReady, operation == nil else { return }
        playRallySequence(topHighlights)
    }

    func previewReportRallies(_ ids: [UUID]) {
        guard showingEditor, playbackReady, operation == nil else { return }
        let included = Set(ids)
        playRallySequence(rallies.filter {
            included.contains($0.id) && !$0.excludedAsDuplicate && !scoreboard.isNonPoint($0) && scoreboard.isConfirmed($0)
        })
    }

    private func playRallySequence(_ clips: [Rally]) {
        guard let first = clips.first else { return }
        pausePlayback()
        remainingPreviewRallies = clips.dropFirst()
        isPreviewingRallies = true
        beginRallyPreview(first)
    }

    private func rallyPreviewEnd(_ rally: Rally) -> CMTime {
        rallyPreviewEnd(at: rally.end)
    }

    private func rallyPreviewEnd(at seconds: Double) -> CMTime {
        let end = time(seconds)
        // The out point is exclusive for adjacent clips.
        return end - CMTime(value: 1, timescale: end.timescale)
    }

    private func beginRallyPreview(_ rally: Rally, from position: Double? = nil, rate: Float? = nil) {
        let stop = rallyPreviewEnd(rally)
        let start = position.flatMap { rally.start <= $0 && time($0) < stop ? $0 : nil } ?? rally.start
        locate(rally, at: start)
        previewRallyID = rally.id
        beginPreview(from: start, to: stop, rate: rate)
    }

    func playPreview(from start: Double, to end: Double, continueRanges: Bool = false, rate: Float? = nil) {
        guard playbackReady, start < end else { return }
        let inPoint: Double
        let outPoint: CMTime
        if usesSelectionClock {
            guard let scope = analysisRanges.first(where: { $0.start < end && start < $0.end }) else { return }
            inPoint = max(start, scope.start)
            let upper = time(min(end, scope.end))
            outPoint = end >= scope.end ? upper - CMTime(value: 1, timescale: upper.timescale) : upper
        } else {
            inPoint = start
            outPoint = time(end)
        }
        pausePlayback()
        continuingThroughRanges = continueRanges
        beginPreview(from: inPoint, to: outPoint, rate: rate)
    }

    private func beginPreview(from start: Double, to end: CMTime, rate: Float? = nil) {
        guard time(start) < end else { pausePlayback(); return }
        let request = UUID()
        previewRequest = request
        player.seek(to: time(start), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] success in
            Task { @MainActor in
                guard let self, self.previewRequest == request else { return }
                self.previewRequest = nil
                guard success else { self.pausePlayback(); return }
                self.previewEnd = end
                self.player.currentItem?.forwardPlaybackEndTime = end
                guard !self.isRallyPreviewPaused else { return }
                self.player.rate = rate ?? self.rallyPlaybackRate
            }
        }
    }

    // Use the playback position even when seeking has left a stale row selected.
    var rallyUnderPlayhead: Rally? {
        rallies.first { !$0.excludedAsDuplicate && $0.start <= position && position < $0.end }
    }

    var quickRallyRange: AnalysisRange? {
        guard showingEditor, editorPane != .scope, source != nil, operation == nil,
              let game = scoreboard.games.last(where: { $0.start <= position }),
              let span = selectedSpans(for: game).first(where: { $0.start <= position && position < $0.end }) else { return nil }
        let start = rallyUnderPlayhead?.end ?? position
        let next = rallies.first { !$0.excludedAsDuplicate && $0.start >= start }
        let range = AnalysisRange(start: start, end: min(start + 6, span.end, next?.start ?? span.end))
        return canInsertRally(in: range) ? range : nil
    }

    func canInsertRally(in range: AnalysisRange) -> Bool {
        range.duration >= Rally.minimumLength && canPreviewGap(in: range)
    }

    // A gap can contain footage even when it is too short to insert a rally.
    func canPreviewGap(in range: AnalysisRange) -> Bool {
        guard canUseTimelineRange(range, minimumLength: min(frameStep, Rally.minimumLength)),
              let game = scoreboard.games.last(where: { $0.start <= range.start }),
              selectedSpans(for: game).contains(where: { $0.start <= range.start && range.end <= $0.end }) else { return false }
        return !rallies.contains { !$0.excludedAsDuplicate && $0.start < range.end && range.start < $0.end }
    }

    @discardableResult
    func addManual() -> Bool {
        guard let range = quickRallyRange else {
            status = "这里没有足够的空档。请在回合行空白处拖选，或拆分已有回合。"
            return false
        }
        insertManual(in: range)
        status = "已补入回合。拖动两端微调，或按 C 确认完整。"
        return true
    }

    func timelineRange(from anchor: Double, to edge: Double) -> AnalysisRange? {
        guard anchor.isFinite, edge.isFinite, anchor != edge else { return nil }
        let backwards = edge < anchor
        let start = sourceTime(atOffset: min(navigationDuration, max(0, anchor)), preferPreviousEnd: backwards)
        let finish = sourceTime(atOffset: min(navigationDuration, max(0, edge)), preferPreviousEnd: !backwards)
        let spans = usesSelectionClock ? analysisRanges : [AnalysisRange(start: 0, end: duration)]
        // A drag stops at the edge of the source span where it began. On the
        // selected-footage clock, another span can be adjacent despite a cut in the source.
        guard let span = spans.first(where: {
            backwards ? $0.start < start && start <= $0.end : $0.start <= start && start < $0.end
        }) else { return nil }
        let range = AnalysisRange(start: max(span.start, min(start, finish)), end: min(span.end, max(start, finish)))
        return range.duration >= Rally.minimumLength ? range : nil
    }

    private func canUseTimelineRange(_ range: AnalysisRange, minimumLength: Double = Rally.minimumLength) -> Bool {
        showingEditor && editorPane != .scope && source != nil && operation == nil &&
            range.start.isFinite && range.end.isFinite && range.start >= 0 && range.end <= duration &&
            range.duration >= minimumLength &&
            (analysisRanges.isEmpty || analysisRanges.contains { $0.start <= range.start && range.end <= $0.end })
    }

    func insertionGap(for review: JunctionReview) -> AnalysisRange? {
        let pair = review.draft
        let gap = AnalysisRange(start: pair.firstEnd, end: pair.secondStart)
        guard let next = pair.following, isCurrentPair(pair), canUseTimelineRange(gap),
              !conflictsWithScore(pair), review.fitsNeighbours(pair, at: review.index),
              !rallies.contains(where: { $0.id != pair.clip.id && $0.id != next.id &&
                  !$0.excludedAsDuplicate && $0.start < gap.end && gap.start < $0.end }) else { return nil }
        return gap
    }

    struct InsertionDraft: Equatable {
        let id = UUID()
        var score: DraftScore?
        var server: MatchSide?
        var lastServe = false
    }

    func gapScore(in range: AnalysisRange, draft: InsertionDraft, winner: MatchSide,
                  reason: StrokeReview?) -> DraftScore? {
        guard canInsertRally(in: range), !scoreboard.hasManualPoint(from: range.start, to: range.end) else { return nil }
        let finish = timelineEvents?.last {
            range.start <= $0.time && $0.time < range.end && $0.status != .excluded && $0.status != .uncertain &&
                [.tableExit, .net, .long, .doubleBounce, .end].contains($0.kind)
        }
        let latest = range.end - min(0.09, range.duration / 3)
        let cue = min(latest, finish?.time ?? (range.start + range.duration * 0.75))
        return DraftScore(id: draft.id, replacing: draft.score, suggestedTime: cue,
                          winner: winner, player: scoreboard.markedPlayer ?? winner.opposite, reason: reason)
    }

    struct InsertionPlayback {
        let added: Rally
        let board: Scoreboard
        let rallies: [Rally]
        let game: GameMark

        // Compute on demand for the controls, not on every video overlay update.
        var service: (current: Scoreboard.ServiceTurn?, next: Scoreboard.ServiceTurn?) {
            let rows = rallies.filter { board.gameID(at: $0.pointTime) == game.id }
            let turns = board.serviceTurns(in: rows)
            let next = rows.first { $0.start >= added.end && !$0.excludedAsDuplicate && !board.isNoServeSegment($0) }
            return (turns[added.id], next.flatMap { turns[$0.id] })
        }
    }

    func insertionPlayback(in range: AnalysisRange, draft: InsertionDraft, from review: JunctionReview? = nil) -> InsertionPlayback? {
        if let review {
            guard let gap = insertionGap(for: review), gap.start <= range.start, range.end <= gap.end else { return nil }
        }
        guard canInsertRally(in: range), !rallies.contains(where: { $0.id == draft.id }),
              let game = scoreboard.games.last(where: { $0.start <= range.start }) else { return nil }
        var added = Rally(id: draft.id, start: range.start, end: range.end, score: 0, impulseCount: 0,
                          boundariesConfirmed: true)
        var board = scoreboard
        if let server = draft.server {
            let rule = board.serviceRule(for: game)
            added.serverOverride = server
            added.serviceRunOffset = draft.lastServe ? max(0, rule.rawValue - 1) : 0
            added.serviceRunRevision = nextServiceRevision
        }
        if let point = draft.score?.point {
            let player = board.markedPlayer ?? point.winner.opposite
            guard point.strokeReviews.map({ $0[player.rawValue] != nil }) ?? true,
                  board.addDraftPoint(point, to: added) else { return nil }
        }
        var clips = rallies
        clips.insert(added, at: clips.firstIndex { $0.start > added.start } ?? clips.endIndex)
        return InsertionPlayback(added: added, board: board, rallies: clips, game: game)
    }

    func rallyNumber(before gap: AnalysisRange) -> Int? {
        let rows = visibleRallies
        guard let index = rows.indices.dropLast().first(where: {
            rows[$0].end == gap.start && rows[$0 + 1].start == gap.end
        }) else { return nil }
        return index + 1
    }

    @discardableResult
    func confirmInsertion(in range: AnalysisRange, draft: InsertionDraft, from review: JunctionReview? = nil,
                          continuingGap gap: AnalysisRange? = nil) -> Bool {
        if let gap {
            guard review == nil, gap.start <= range.start, range.end <= gap.end,
                  rallyNumber(before: gap) != nil, canPreviewGap(in: gap) else { return false }
        }
        guard let preview = insertionPlayback(in: range, draft: draft, from: review) else { return false }
        pausePlayback()
        if gap == nil { setFoldedRallyTimeline(false) }
        recordEdit {
            rallies = preview.rallies
            if draft.score != nil { scoreboard = preview.board }
            editorPane = .rallies
            // Select the new row without first seeking back to its in point.
            locate(preview.added, at: gap == nil ? range.start : range.end)
        }
        if let gap {
            let remainder = AnalysisRange(start: preview.added.end, end: gap.end)
            if playbackReady && canPreviewGap(in: remainder) {
                toggleGapPreview(remainder)
            } else {
                seek(to: rallyPreviewEnd(preview.added).seconds)
            }
        } else {
            seek(to: range.start)
        }
        status = draft.score == nil ? "已补球，⌘Z 可撤销。" : "已补球并记分，⌘Z 可一起撤销。"
        return true
    }

    @discardableResult
    func addManual(in range: AnalysisRange) -> Bool {
        guard canInsertRally(in: range) else { return false }
        insertManual(in: range, confirmed: true)
        status = "已添加回合，播放线已定位到入点。"
        return true
    }

    var gapAtEnd: Bool {
        guard let gap = pausedGap else { return false }
        return time(position) >= rallyPreviewEnd(at: gap.end)
    }

    func isGapReviewed(_ gap: AnalysisRange, in game: GameMark? = nil) -> Bool {
        reviewedCoverage(in: game ?? reviewGame).contains {
            $0.kind == .gap && $0.range.start <= gap.start && gap.end <= $0.range.end
        }
    }

    func confirmGapAndAdvance(_ gap: AnalysisRange) {
        guard playbackReady, currentGap == gap, clipMode == .allRallies, canPreviewGap(in: gap),
              let number = rallyNumber(before: gap),
              let index = scoreboard.games.firstIndex(where: { $0.id == reviewGame.id }) else { return }
        pausePlayback()
        if !isGapReviewed(gap) {
            let finding = CoverageFinding(kind: .gap, range: gap)
            let reviewed = scoreboard.games[index].reviewedCoverage ?? []
            recordEdit(coverageOnly: true) {
                scoreboard.games[index].reviewedCoverage = reviewed + [finding]
            }
        }

        // The number is one-based. Start with the rally following this gap,
        // using the full game even when the sidebar is filtered.
        let rows = visibleRallies.dropFirst(number)
        for (a, b) in zip(rows, rows.dropFirst()) where a.end >= gap.end {
            let next = AnalysisRange(start: a.end, end: b.start)
            guard canPreviewGap(in: next), !isGapReviewed(next) else { continue }
            toggleGapPreview(next)
            status = "已确认没漏球，正在预览下一处空档。"
            return
        }
        status = "已确认没漏球，本\(scoreboard.unit)后面没有待核对的空档了。"
    }

    func toggleGapPreview(_ gap: AnalysisRange) {
        guard playbackReady, canPreviewGap(in: gap) else { return }
        if previewingGap == gap {
            // The periodic observer can be a frame behind. A pending seek, on
            // the other hand, still reports the clock of the previous clip.
            player.pause()
            let clock = player.currentTime()
            seekInGap(gap, to: previewRequest == nil && clock.isNumeric ? clock.seconds : position)
            return
        }
        let end = rallyPreviewEnd(at: gap.end)
        let start = pausedGap == gap && time(position) < end ? position : gap.start
        pausePlayback()
        position = start
        previewingGap = gap
        beginPreview(from: start, to: end)
    }

    func seekInGap(_ gap: AnalysisRange, to seconds: Double) {
        guard playbackReady, seconds.isFinite, canPreviewGap(in: gap) else { return }
        seek(to: min(rallyPreviewEnd(at: gap.end).seconds, max(gap.start, seconds)))
        pausedGap = gap
    }

    // Keep the entire gap available for trimming. Only the initial selection
    // starts at the paused frame, with the same six-second limit as quick add.
    func prepareGapInsertion(in gap: AnalysisRange) -> AnalysisRange? {
        guard currentGap == gap, playbackReady, canInsertRally(in: gap) else { return nil }
        if previewingGap == gap { toggleGapPreview(gap) }
        let start = max(gap.start, min(position, (gap.end - Rally.minimumLength).nextDown))
        let bounds = AnalysisRange(start: start, end: min(start + 6, gap.end))
        guard canInsertRally(in: bounds) else { return nil }
        pausedGap = nil
        return bounds
    }

    func previewTimelineRange(_ range: AnalysisRange) {
        guard canUseTimelineRange(range) else { return }
        playPreview(from: range.start, to: range.end)
    }

    var gapForMissingRally: AnalysisRange? {
        guard showingEditor, operation == nil else { return nil }
        let anchor = position
        let game = scoreboard.games.last { $0.start <= anchor } ?? scoreboard.games[0]
        guard let bounds = selectedSpans(for: game).first(where: { $0.start <= position && position < $0.end }) else { return nil }
        let clips = rallies(in: game).filter { !$0.excludedAsDuplicate && $0.start < bounds.end && $0.end > bounds.start }
        let nextIndex: Int
        if let selection = rallyUnderPlayhead {
            guard let index = clips.firstIndex(where: { $0.id == selection.id }), index + 1 < clips.count else { return nil }
            nextIndex = index + 1
        } else {
            guard let index = clips.firstIndex(where: { $0.start > position }), index > 0 else { return nil }
            nextIndex = index
        }
        guard let previousEnd = clips[..<nextIndex].map(\.end).max() else { return nil }
        let start = max(bounds.start, previousEnd)
        let end = min(bounds.end, clips[nextIndex].start)
        guard end - start >= Rally.minimumLength, rallyUnderPlayhead != nil || position >= start else { return nil }
        return AnalysisRange(start: start, end: end)
    }

    func insertMissingRally() {
        guard let gap = gapForMissingRally else { return }
        insertManual(in: gap)
        timelineWindow = AnalysisRange(start: max(0, gap.start - 0.75), end: min(duration, gap.end + 0.75))
        status = "已补入片段。拖动剪点即可确认，也可直接点「确认完整」。"
    }

    private func insertManual(in bounds: AnalysisRange, confirmed: Bool = false) {
        setFoldedRallyTimeline(false)
        let rally = Rally(start: bounds.start, end: bounds.end, score: 0, impulseCount: 0,
                          boundariesConfirmed: confirmed ? true : nil)
        recordEdit {
            rallies.append(rally)
            rallies.sort { $0.start < $1.start }
            editorPane = .rallies
            select(rally)
        }
    }

    func rallyTrimLimits(for rally: Rally) -> RallyTrimLimits? {
        guard operation == nil, !rally.excludedAsDuplicate,
              let index = rallies.firstIndex(where: { $0.id == rally.id }) else { return nil }
        let gameID = scoreboard.gameID(at: rally.pointTime)
        let game = scoreboard.games.first { $0.id == gameID } ?? reviewGame
        let sourceLimit = selectedSpans(for: game).first { $0.start <= rally.pointTime && rally.pointTime <= $0.end }
            ?? gameRange(game)
        let previous = rallies[..<index].filter { !$0.excludedAsDuplicate }.map(\.end).max() ?? 0
        let next = rallies.dropFirst(index + 1).first { !$0.excludedAsDuplicate }?.start ?? duration
        // Existing overlaps can be shortened. Extending an edge stops at its neighbor.
        let start = min(rally.start, max(sourceLimit.start, previous))
        let end = max(rally.end, min(sourceLimit.end, next))
        return RallyTrimLimits(original: AnalysisRange(start: rally.start, end: rally.end),
                               available: AnalysisRange(start: start, end: end),
                               scoreTime: scoreboard.award(for: rally)?.time)
    }

    func canEditRallyBoundary(start: Bool, to time: Double) -> Bool {
        guard let rally = selection, let limits = rallyTrimLimits(for: rally) else { return false }
        return limits.moving(start: start, to: time) != limits.original
    }

    @discardableResult
    func editRallyBoundary(start: Bool, to time: Double, for id: UUID? = nil,
                           previewAfterDrag: Bool = false) -> AnalysisRange? {
        guard let id = id ?? selectedID, let rally = rallies.first(where: { $0.id == id }),
              let limits = rallyTrimLimits(for: rally) else { return nil }
        let range = limits.moving(start: start, to: time)
        if let cue = limits.scoreTime, start ? time > cue : time <= cue {
            status = "已保留原记分点。如需剪过这里，请先移动记分点。"
        }
        guard range != limits.original else { return nil }
        pausePlayback()
        trimRally(rally.id, to: range)
        guard let changed = rallies.first(where: { $0.id == id }),
              changed.start != rally.start || changed.end != rally.end else { return nil }
        if previewAfterDrag, playbackReady, selectedID == id {
            // Replay the committed cut, after neighbor and score limits have been applied.
            let from = start ? changed.start : max(changed.start, changed.end - 3)
            position = from
            beginRallyPreview(changed, from: from)
        } else {
            seek(to: start ? changed.start : max(changed.start, changed.end - 1.0 / 60_000))
        }
        return AnalysisRange(start: changed.start, end: changed.end)
    }

    func canSetRallyEdgeAtPlayhead(start: Bool) -> Bool {
        guard let rally = selection, let limits = rallyTrimLimits(for: rally) else { return false }
        let range = limits.moving(start: start, to: position)
        let edge = start ? range.start : range.end
        return range != limits.original && abs(edge - position) < 1.0 / 60_000
    }

    func setRallyEdgeAtPlayhead(start: Bool) {
        guard canSetRallyEdgeAtPlayhead(start: start) else { return }
        editRallyBoundary(start: start, to: position)
    }

    func locateRallyEdge(start: Bool) {
        guard playbackReady, operation == nil, let rally = selection else { return }
        // Keep the selected rally active at an exact join.
        let time = start ? rally.start : max(rally.start, rally.end - 1.0 / 60_000)
        seek(to: time)
    }

    func setBoundary(start: Bool, to seconds: Double) {
        guard let rally = selection, seconds.isFinite else { return }
        let minimum = min(Rally.minimumLength, duration)
        let from = start ? max(0, min(seconds, rally.end - minimum)) : rally.start
        let to = start ? rally.end : min(duration, max(seconds, rally.start + minimum))
        trimRally(rally.id, to: AnalysisRange(start: from, end: to))
    }

    private func reactionLimit(for rally: Rally, nextStart: Double, scopes: [AnalysisRange]) -> Double {
        let point = rally.pointTime
        let gameEnd = scoreboard.gameStarts.first { $0 > point } ?? duration
        let scopeEnd = scopes.first { $0.start <= point && point < $0.end }?.end ?? duration
        return min(duration, nextStart, gameEnd, scopeEnd)
    }

    private var selectionReactionLimit: Double? {
        guard operation == nil, let index = rallies.firstIndex(where: { $0.id == selectedID }),
              !rallies[index].excludedAsDuplicate else { return nil }
        let next = index + 1 < rallies.count ? rallies[index + 1].start : duration
        let scopes = analysisScopes(duration: duration, ranges: analysisRanges, gameStarts: scoreboard.gameStarts)
        return reactionLimit(for: rallies[index], nextStart: next, scopes: scopes)
    }

    var canExtendSelectionReaction: Bool {
        guard let selection, let limit = selectionReactionLimit else { return false }
        return limit - selection.end >= frameStep
    }

    func extendSelectionReaction() {
        guard canExtendSelectionReaction, let limit = selectionReactionLimit,
              let index = rallies.firstIndex(where: { $0.id == selectedID }) else { return }
        let oldEnd = rallies[index].end
        let newEnd = min(limit, oldEnd + 0.5)
        recordEdit {
            rallies[index].extendForReaction(to: newEnd)
            rallies[index].timingEdited = true
            rallies[index].boundariesConfirmed = true
        }
        status = String(format: "已保留回合后 %.2f 秒画面和原声。", newEnd - oldEnd)
    }

    func trimRally(_ id: UUID, to requested: AnalysisRange) {
        guard let clip = rallies.first(where: { $0.id == id }),
              let limits = rallyTrimLimits(for: clip) else { return }
        var bounds = limits.keepingScore(in: requested)
        if usesSelectionClock,
           let scope = analysisRanges.first(where: { $0.start < clip.end && clip.start < $0.end }) {
            bounds = AnalysisRange(start:max(scope.start,bounds.start),end:min(scope.end,bounds.end))
        }
        guard operation == nil, let index = rallies.firstIndex(where: { $0.id == id }),
              bounds.start >= 0, bounds.end <= duration,
              bounds.duration >= min(Rally.minimumLength, duration) - 0.000001,
              bounds.start != rallies[index].start || bounds.end != rallies[index].end else { return }
        recordEdit {
            applyManualBounds(bounds, at: index)
            if scoreboard.isNonPoint(rallies[index]) { scoreboard.updateReviewTime(for: rallies[index]) }
            if id == selectedID { reviewGameStart = scoreboard.gameID(at: rallies[index].pointTime) }
            rallies.sort { $0.start < $1.start }
        }
    }

    // Called inside recordEdit so both edges can be committed as a single undo step.
    private func applyManualBounds(_ bounds: AnalysisRange, at index: Int) {
        rallies[index].start = bounds.start
        rallies[index].end = bounds.end
        rallies[index].timingEdited = true
        // A committed manual cut is the boundary review. Stay on this rally.
        rallies[index].boundariesConfirmed = true
        rallies[index].suggestedLossStage = nil
        rallies[index].reviewSuggestion = nil
    }

    func isCurrentPair(_ draft: TwoRallyPreview) -> Bool {
        if let following = draft.following {
            guard let pair = adjacentPair([draft.clip.id, following.id]),
                  pair.first == draft.clip, pair.second == following else { return false }
            return scoreboard.award(for: pair.first) == draft.award &&
                scoreboard.award(for: pair.second) == draft.followingAward
        }
        if let other = draft.splitNeighbourID {
            guard selectedID == nil, let pair = adjacentPair([draft.clip.id, other]) else { return false }
            return (pair.first == draft.clip || pair.second == draft.clip) && scoreboard.award(for: draft.clip) == draft.award
        }
        return operation == nil && selection == draft.clip && scoreboard.award(for: draft.clip) == draft.award
    }

    func canScoreSplit(_ draft: TwoRallyPreview, first: Bool) -> Bool {
        guard draft.following == nil, !draft.removesPoint, draft.splitOwner != first,
              !scoreboard.isNonPoint(draft.clip) else { return false }
        let range = first ? draft.first : draft.second
        return !scoreboard.hasManualPoint(from: range.start, to: range.end)
    }

    func conflictsWithScore(_ draft: TwoRallyPreview) -> Bool {
        if draft.removesPoint { return true }
        guard let following = draft.following else {
            for first in [true, false] {
                guard let track = draft.newScoreTrack(first: first) else { continue }
                let point = track.point
                let player = scoreboard.markedPlayer ?? point.winner.opposite
                if !canScoreSplit(draft, first: first) ||
                    point.strokeReviews.map({ $0[player.rawValue] == nil }) == true ||
                    scoreboard.gameID(at: point.time) != scoreboard.gameID(at: draft.clip.pointTime) { return true }
            }
            return scoreboard.hasManualPoint(from: draft.firstEnd, to: draft.secondStart)
        }
        // Standalone timeline markers have no rally ID. Do not move either edge past one.
        return scoreboard.hasManualPoint(from: min(draft.firstEnd, draft.clip.end), to: max(draft.firstEnd, draft.clip.end)) ||
            scoreboard.hasManualPoint(from: min(draft.secondStart, following.start), to: max(draft.secondStart, following.start))
    }

    // Call inside the same undo step as the action that confirms these cuts.
    private func applyJunctionEdges(_ draft: TwoRallyPreview) {
        guard let following = draft.following, let index = rallies.firstIndex(where: { $0.id == draft.clip.id }) else { return }
        if draft.firstEnd != draft.clip.end { applyManualBounds(draft.first, at: index) }
        if draft.secondStart != following.start { applyManualBounds(draft.second, at: index + 1) }
    }

    @discardableResult
    func confirmJunction(_ draft: TwoRallyPreview, continuing: Bool = false) -> Bool {
        guard let following = draft.following, draft.hasChanges, isCurrentPair(draft),
              !conflictsWithScore(draft) else { return false }
        pausePlayback()
        recordEdit {
            applyJunctionEdges(draft)
            selectedID = continuing ? nil : following.id
        }
        if !continuing { seek(to: draft.secondStart) }
        status = "已调整两球衔接 · ⌘Z 撤销"
        return true
    }

    func previewPair(_ draft: TwoRallyPreview, part: TwoRallyPreview.Playback, nearEdge: Bool = false) {
        guard playbackReady, isCurrentPair(draft) else { return }
        pausePlayback()
        previewRallyID = part == .second ? (draft.following ?? draft.clip).id : draft.clip.id
        let connected = part == .both || part == .junction
        let queueSecond = connected && (draft.skipped > 0 || draft.following != nil)
        if queueSecond {
            var next = draft.following ?? draft.clip
            next.start = draft.secondStart
            if part == .junction { next.end = min(next.end, next.start + 3) }
            remainingPreviewRallies = [next]
        }
        let start = part == .second ? draft.secondStart : draft.clip.start
        let end = part == .second || (connected && !queueSecond) ? draft.end : draft.firstEnd
        let from = part == .junction || (nearEdge && part == .first) ? max(start, end - 3) : start
        let to = nearEdge && part == .second ? min(end, start + 3) : end
        beginPreview(from: from, to: rallyPreviewEnd(at: to))
    }

    func splitSelection() {
        guard let draft = splitPreview(at: position) else { return }
        applySplit(draft, confirmed: false)
    }

    func separateJoinedCut(_ clip: Rally) {
        guard selection == clip, GameAudit.canDiscardCandidate(clip, board: scoreboard),
              let seam = clip.reconstruction?.joinedAt, let draft = splitPreview(at: seam) else { return }
        applySplit(draft, confirmed: false)
    }

    @discardableResult
    func confirmSplit(_ draft: TwoRallyPreview) -> Bool {
        // Playback moved the playhead. Commit only the cut and score the user previewed.
        guard draft.following == nil, draft.splitNeighbourID == nil,
              isCurrentPair(draft), !conflictsWithScore(draft) else { return false }
        return applySplit(draft, confirmed: true) != nil
    }

    func confirmSplit(_ split: TwoRallyPreview, in review: JunctionReview) -> JunctionReview? {
        guard let other = split.splitNeighbourID, let next = review.draft.following,
              Set([split.clip.id, other]) == Set([review.draft.clip.id, next.id]),
              isCurrentPair(review.draft), isCurrentPair(split),
              !conflictsWithScore(split), review.fitsSplit(split) else { return nil }
        guard let added = applySplit(split, confirmed: true, continuing: true) else { return nil }
        return review.resuming(after: added, splitting: split, in: self)
    }

    struct SplitPlayback {
        let added: Rally
        let second: Rally
        let board: Scoreboard
        let rallies: [Rally]
    }

    // Project the split onto value copies. The overlay and the undoable commit
    // use the same two IDs, service order, score time and point annotations.
    func splitPlayback(_ draft: TwoRallyPreview, confirmed: Bool = true) -> SplitPlayback? {
        guard let addedID = draft.addedID, isCurrentPair(draft), !conflictsWithScore(draft) else { return nil }
        let parts = splitParts(of: draft.clip, at: draft.firstEnd, secondStart: draft.secondStart,
                               originalIsFirst: draft.originalIsFirst, confirmed: confirmed, addedID: addedID)
        var board = scoreboard
        if let track = draft.splitScoreTrack {
            board.applySplitTime(track.point.time, to: parts.original)
        } else if board.isNonPoint(parts.original) {
            board.updateReviewTime(for: parts.original)
        }
        for front in [true, false] {
            guard let track = draft.newScoreTrack(first: front) else { continue }
            let part = front == draft.originalIsFirst ? parts.original : parts.added
            guard board.addDraftPoint(track.point, to: part) else { return nil }
        }
        var clips = rallies.filter { $0.id != draft.clip.id }
        clips.append(contentsOf: [parts.original, parts.added])
        clips.sort { $0.start < $1.start }
        return SplitPlayback(added: parts.added, second: parts.second, board: board, rallies: clips)
    }

    @discardableResult
    private func applySplit(_ draft: TwoRallyPreview, confirmed: Bool, continuing: Bool = false) -> Rally? {
        guard let parts = splitPlayback(draft, confirmed: confirmed) else { return nil }
        pausePlayback()
        let target = confirmed && draft.award != nil ? parts.added : parts.second
        recordEdit {
            scoreboard = parts.board
            rallies = parts.rallies
            selectedID = continuing ? nil : target.id
            reviewGameStart = scoreboard.gameID(at: target.pointTime)
        }
        if confirmed && !continuing { seek(to: target.start) }
        status = "已拆成两个回合 · ⌘Z 撤销"
        return parts.added
    }

    private func splitParts(of rally: Rally, at cut: Double, secondStart: Double? = nil,
                            originalIsFirst: Bool? = nil, confirmed: Bool = false,
                            addedID: UUID = UUID()) -> (original: Rally, added: Rally, second: Rally) {
        let restart = secondStart ?? cut
        let pointIsInFirst = originalIsFirst ?? (rally.pointTime <= cut)
        var original = rally
        if original.reconstruction?.joinedAt != nil { original.reconstruction = nil }
        original.timingEdited = true
        original.boundariesConfirmed = confirmed ? true : nil
        original.suggestedLossStage = nil
        original.reviewSuggestion = nil
        if pointIsInFirst { original.end = cut } else {
            original.start = restart; original.observedServeSide = nil; original.serveFramesReviewed = nil; original.serverOverride = nil
            original.serviceRunOffset = nil
            original.serviceRunRevision = nil
            original.serveReceiveNote = nil
        }
        let added = Rally(id: addedID, start: pointIsInFirst ? restart : rally.start,
                          end: pointIsInFirst ? rally.end : cut,
                          score: 0, impulseCount: 0, framing: rally.framing, included: rally.included, timingEdited: true,
                          serverOverride: pointIsInFirst ? nil : rally.serverOverride,
                          serviceRunOffset: pointIsInFirst ? nil : rally.serviceRunOffset,
                          serviceRunRevision: pointIsInFirst ? nil : rally.serviceRunRevision,
                          serveReceiveNote: pointIsInFirst ? nil : rally.serveReceiveNote,
                          boundariesConfirmed: confirmed ? true : nil, clipSpeed: rally.clipSpeed)
        return (original, added, pointIsInFirst ? added : original)
    }

    func mergeSelectionWithNext(confirmCut: Bool = false) {
        if confirmCut {
            guard let selection, joinedNeighbor(for: selection) != nil else { return }
        }
        mergeRallies(mergeSelectionIDs)
    }

    @discardableResult
    func mergeRallies(_ ids: Set<UUID>) -> Rally? {
        guard let preview = mergePreview(ids) else { return nil }
        return confirmMerge(preview, bounds: preview.span)
    }

    struct MergePlayback {
        let joined: Rally
        let board: Scoreboard
        let rallies: [Rally]
    }

    // Preview and confirmation use exactly the same point, service rotation and reason overlay.
    func mergePlayback(_ pair: MergePreview, bounds: AnalysisRange, score: MergeScoring) -> MergePlayback? {
        guard mergePreview(pair.ids) == pair else { return nil }
        let kept = pair.scoreTrack(score, in: bounds)?.point
        if pair.firstPoint != nil || pair.secondPoint != nil {
            guard let kept, bounds.start <= kept.time, kept.time < bounds.end else { return nil }
        }
        let current = pair.first
        var next = pair.second
        next.observedServeSide = current.observedServeSide
        next.serveFramesReviewed = current.serveFramesReviewed
        if current.serverOverride != nil {
            next.serverOverride = current.serverOverride
            next.serviceRunOffset = current.serviceRunOffset
            next.serviceRunRevision = current.serviceRunRevision
        }
        next.serveReceiveNote = current.serveReceiveNote ?? next.serveReceiveNote
        next.start = bounds.start
        next.end = bounds.end
        next.included = current.included || next.included
        next.timingEdited = true
        next.boundariesConfirmed = true
        next.detectedImpacts = (current.detectedImpacts + next.detectedImpacts).sorted()
        next.impulseCount += current.impulseCount
        if bounds != pair.span {
            let before = next.detectedImpacts.count
            next.detectedImpacts.removeAll { $0 < bounds.start || $0 >= bounds.end }
            next.impulseCount = max(0, next.impulseCount - (before - next.detectedImpacts.count))
        }
        next.reconstruction = nil
        next.suggestedLossStage = nil
        next.reviewSuggestion = nil
        if kept?.id == current.id || (kept == nil && next.lossStage == nil) {
            next.lossStage = current.lossStage
        }
        if current.highlightStars > next.highlightStars {
            next.highlightReview = true
            next.doubleHighlight = current.doubleHighlight
        }
        if let rating = current.starRating, rating > (next.starRating ?? 0) { next.starRating = rating }
        if next.labelColor == nil { next.labelColor = current.labelColor }
        if next.framing == nil { next.framing = current.framing }
        if next.clipSpeed == nil { next.clipSpeed = current.clipSpeed }
        var board = scoreboard
        board.mergeReviews(from: current, into: next, keeping: kept)
        var clips = rallies.filter { $0.id != current.id && $0.id != next.id }
        clips.append(next)
        clips.sort { $0.start < $1.start }
        return MergePlayback(joined: next, board: board, rallies: clips)
    }

    func reviewHighlight(_ id: UUID, as highlight: Bool?) {
        guard operation == nil, let index = rallies.firstIndex(where: { $0.id == id }) else { return }
        recordEdit {
            rallies[index].highlightReview = highlight
            if highlight != true { rallies[index].doubleHighlight = nil }
        }
    }

    func togglePictureHighlight(_ id: UUID, double: Bool) {
        guard operation == nil, let index = rallies.firstIndex(where: { $0.id == id }),
              !rallies[index].excludedAsDuplicate else { return }
        let clear = rallies[index].highlightStars == (double ? 2 : 1)
        recordEdit {
            rallies[index].highlightReview = clear ? nil : true
            rallies[index].doubleHighlight = double && !clear ? true : nil
        }
    }

    func setClipSpeed(_ speed: ClipSpeed, for id: UUID) {
        guard operation == nil, let index = rallies.firstIndex(where: { $0.id == id }),
              rallies[index].speed != speed else { return }
        recordEdit { rallies[index].clipSpeed = speed == .normal ? nil : speed }
        if previewRallyID == id, player.rate != 0 { player.rate = rallyPlaybackRate }
    }

    func setRallyRating(_ rating: Int?, for id: UUID) {
        guard operation == nil, rating.map(Rally.starRatings.contains) ?? true,
              let index = rallies.firstIndex(where: { $0.id == id }) else { return }
        recordEdit { rallies[index].starRating = rating }
    }

    func setRallyLabelColor(_ color: RallyLabelColor?, for id: UUID) {
        guard operation == nil, let index = rallies.firstIndex(where: { $0.id == id }) else { return }
        recordEdit { rallies[index].labelColor = color }
    }

    // Touching the edge of a neighboring band must not delete that rally.
    func rallyIDs(inside range: AnalysisRange) -> Set<UUID> {
        Set(rallies.lazy.filter { range.start <= $0.start && $0.end <= range.end }.map(\.id))
    }

    func canDeleteImmediately(_ clip: Rally) -> Bool {
        canRepairCoverage(clip) && scoreboard.award(for: clip) == nil &&
            !scoreboard.hasManualPoint(in: clip) && clip.highlightReview == nil &&
            clip.starRating == nil && clip.labelColor == nil && clip.framing == nil &&
            clip.serveReceiveNote == nil && clip.serverOverride == nil && clip.lossStage == nil
    }

    func deleteSelection() {
        if let selectedID { deleteRallies([selectedID]) }
    }

    func deleteRallies(_ ids: Set<UUID>) {
        guard operation == nil, !ids.isEmpty else { return }
        let removed = rallies.filter { ids.contains($0.id) }
        guard removed.count == ids.count else { return }
        let visible = visibleRallies
        let index = visible.firstIndex { $0.id == selectedID && ids.contains($0.id) }
        let next = index.flatMap { visible.dropFirst($0 + 1).first { !ids.contains($0.id) } }
        let previous = index.flatMap { visible.prefix($0).last { !ids.contains($0.id) } }
        pausePlayback()
        recordEdit {
            for clip in removed {
                if clip.isAutomatic {
                    rejectedRallies.append(RallyExclusion(start: clip.start, end: clip.endWithoutReaction,
                                                          point: clip.pointTime))
                }
                scoreboard.removeReview(for: clip)
            }
            rallies.removeAll { ids.contains($0.id) }
            if let current = selectedID, ids.contains(current) { selectedID = (next ?? previous)?.id }
        }
        if let target = next ?? previous { seek(to: target.start) }
        status = "已删除 \(ids.count) 个回合 · ⌘Z 撤销"
    }

    func showScoreboard(_ enabled: Bool) {
        guard operation == nil, scoreboard.enabled != enabled else { return }
        recordEdit {
            scoreboard.enabled = enabled
            if !enabled { supplementsScore = false }
        }
    }

    func setSupplementScoring(_ enabled: Bool) {
        guard scoreboard.sourceRegion == nil, operation == nil, supplementsScore != enabled else { return }
        recordEdit {
            supplementsScore = enabled
            scoreboard.enabled = enabled
            if enabled && !rallies.isEmpty { editorPane = .rallies }
        }
        if enabled && !rallies.isEmpty { startSupplementScoring() }
    }

    private func startSupplementScoring() {
        scoringGame = nil
        if let scoringTable {
            detectWinners(table: scoringTable)
        } else {
            requestTableCalibration()
        }
    }

    func requestTableCalibration(game: GameMark? = nil) {
        if scoreboard.sourceRegion != nil { readSourceScore(); return }
        guard showingEditor, source != nil, operation == nil, !rallies.isEmpty,
              rallies.contains(where: {
                  !scoreboard.isNonPoint($0) && scoreboard.award(for: $0)?.automatic != false
              }) else { return }
        scoringGame = game?.id
        if game != nil, let scoringTable {
            detectWinners(table: scoringTable)
            return
        }
        calibrationAction = .scorePoints
        calibrationRequest = UUID()
    }

    func requestCutCalibration() {
        guard showingEditor, source != nil, operation == nil, rangeStart == nil else { return }
        pausePlayback()
        calibrationAction = .cutRallies
        calibrationRequest = UUID()
    }

    func completeCalibration(_ table: TableCorners) {
        guard table.layout != nil else { return }
        switch calibrationAction {
        case .cutRallies:
            scoringTable = table
            analyze(quickHighlights: false)
        case .quickHighlights:
            scoringTable = table
            runQuickHighlights(table: table)
        case .supplementOpening:
            checkOpenings(table: table)
        case .scorePoints:
            detectWinners(table: table)
        case .reviewRallies:
            reviewConfirmedRallies(table: table)
        case .reviewCoverage:
            scoringTable = table
            if let game = selectedGames.first(where: { $0.id == coverageGame }) { scanCoverage(table: table, game: game) }
        case .indexFullHighlights:
            scoringTable = table
            prepareHighlightIndex(table: table)
        case .matchReview:
            scoringTable = table
            runMatchReview(table: table)
        case .timelineEvents:
            scanTimelineEvents(table: table)
        }
    }

    var canReviewConfirmedRallies: Bool {
        showingEditor && clipMode == .allRallies && operation == nil && !confirmedRalliesForReview.isEmpty
    }

    private var confirmedRalliesForReview: [Rally] {
        rallies(in: reviewGame).filter {
            $0.isBoundaryConfirmed && !$0.excludedAsDuplicate && !scoreboard.isNonPoint($0)
        }
    }

    func requestRallySuggestions() {
        guard canReviewConfirmedRallies, let first = confirmedRalliesForReview.first else { return }
        if let scoringTable {
            reviewConfirmedRallies(table: scoringTable)
        } else {
            seek(to: (first.start + first.end) / 2)
            calibrationAction = .reviewRallies
            calibrationRequest = UUID()
        }
    }

    private func hasUnresolvedReturn(_ rally: Rally) -> Bool {
        let last = timelineEvents?.last {
            rally.start <= $0.time && $0.time <= rally.end && $0.status == .observed &&
                [.tableExit, .net, .long].contains($0.kind)
        }
        return last?.followedByReturn == true
    }

    func visualWinnerSuggestion(for rally: Rally) -> MatchSide? {
        guard let review = rally.reviewSuggestion, review.restart == nil,
              let side = review.winnerEnd, !hasUnresolvedReturn(rally),
              review.ending == nil || review.consistentFinish(in: rally, serving: nil) else { return nil }
        return scoreboard.swapsEnds(at: rally.start, score: scoreboard.score(at: rally.start)) ? side.opposite : side
    }

    func hasConflictingWinnerSuggestion(for rally: Rally) -> Bool {
        guard let fromVideo = visualWinnerSuggestion(for: rally),
              let fromScore = rally.reviewSuggestion?.sourceWinner else { return false }
        return fromVideo != fromScore
    }

    func suggestedRallyWinner(_ rally: Rally) -> MatchSide? {
        guard rally.reviewSuggestion?.restart == nil, !hasConflictingWinnerSuggestion(for: rally) else { return nil }
        if let suggestion = rally.reviewSuggestion {
            return visualWinnerSuggestion(for: rally) ?? suggestion.sourceWinner
        }
        let award = scoreboard.award(for: rally)
        return award?.automatic == true ? award?.winner : nil
    }

    func pointReasonSuggestion(for reference: Rally) -> PointReasonSuggestion? {
        guard let rally = rallies.first(where: { $0.id == reference.id }),
              let game = scoreboard.games.last(where: { $0.start <= rally.pointTime }) else { return nil }
        let clips = rallies(in: game)
        return pointReasonSuggestion(for: rally, server: scoreboard.serviceTurns(in: clips)[rally.id]?.player)
    }

    func pointReasonProposals() -> [PointReasonProposal] {
        let clips = rallies(in: reviewGame)
        let turns = scoreboard.serviceTurns(in: clips)
        return clips.compactMap { rally in
            guard let suggestion = pointReasonSuggestion(for: rally, server: turns[rally.id]?.player),
                  let award = scoreboard.award(for: rally),
                  suggestion.entry.complete(won: award.winner == pointReasonPlayer(for: award)) else { return nil }
            return PointReasonProposal(rally: rally, suggestion: suggestion)
        }
    }

    // A preview must not create an award or change the service rotation.
    func suggestedPointReason(for rally: Rally, winner: MatchSide, turn: Scoreboard.ServiceTurn?) -> StrokeReview? {
        guard !scoreboard.isConfirmed(rally), !scoreboard.hasManualPoint(in: rally),
              turn?.conflictsWithOpeningOrder != true, scoreboard.award(for: rally)?.strokeReviews == nil,
              let ending = rally.reviewSuggestion?.ending, ending.strokes != nil,
              visualWinnerSuggestion(for: rally) == winner else { return nil }
        let preview = PointAward(id: rally.id, time: ending.time, winner: winner, automatic: false)
        guard let item = pointReasonSuggestion(for: rally, server: turn?.player, proposedAward: preview),
              item.time == ending.time, item.entry.complete(won: winner == pointReasonPlayer(for: preview)) else { return nil }
        return item.entry
    }

    private func pointReasonSuggestion(for rally: Rally, server: MatchSide?,
                                       proposedAward: PointAward? = nil) -> PointReasonSuggestion? {
        guard rally.isBoundaryConfirmed || proposedAward != nil, !rally.excludedAsDuplicate, !scoreboard.isNonPoint(rally),
              let award = proposedAward ?? scoreboard.award(for: rally), !award.automatic else { return nil }
        let player = pointReasonPlayer(for: award)
        let won = award.winner == player
        let existing = award.strokeReviews?[player.rawValue]
        if existing?.complete(won: won) == true { return nil }
        func proposal(_ entry: StrokeReview, evidence: String, time: Double? = nil) -> PointReasonSuggestion? {
            guard existing.map({ $0.stroke == entry.stroke }) ?? true,
                  ReviewStroke.stages(won: won).contains(entry.stroke),
                  entry.scenario.map(entry.stroke.selectableScenarios(won: won).contains) ?? true else { return nil }
            if let server {
                let needsServe: Bool?
                switch entry.stroke {
                case .serve, .third: needsServe = true
                case .receive, .fourth, .opponentServe: needsServe = false
                default: needsServe = nil
                }
                if let needsServe, needsServe != (server == player) { return nil }
            }
            var result = entry
            if let position = existing?.recordedPosition {
                guard entry.mainScenario.map(ReviewStroke.supportsPosition) == true else { return nil }
                result.position = position
            }
            return PointReasonSuggestion(entry: result, evidence: evidence, time: time)
        }
        if let other = award.strokeReviews?[player.opposite.rawValue], other.complete(won: !won),
           let reflected = reflectedPointReason(other, won: won),
           let suggestion = proposal(reflected, evidence: "根据本球另一位选手已确认的记录") { return suggestion }
        if let ending = rally.reviewSuggestion?.ending {
            let swapped = scoreboard.swapsEnds(at: rally.start, score: scoreboard.score(at: rally.start))
            let serving = server.map { swapped ? $0.opposite : $0 }
            guard var review = rally.reviewSuggestion, !hasUnresolvedReturn(rally),
                  review.sourceWinner == nil || review.sourceWinner == award.winner,
                  (swapped ? ending.winner.opposite : ending.winner) == award.winner else { return nil }
            // Older reviews can contain just a terminal trace.
            if review.winnerEnd == nil { review.winnerEnd = ending.winner }
            guard review.consistentFinish(in: rally, serving: serving) else { return nil }
            let hit = ending.playerStroke(won: won)
            let strokeNumber = hit?.number
            if strokeNumber == 0 {
                return proposal(StrokeReview(stroke: .opponentServe), evidence: "根据本球发球和末尾球路", time: ending.time)
            }
            let trackedStroke = strokeNumber.flatMap(ReviewStroke.at)
            if let stroke = trackedStroke ?? existing?.stroke,
               let reason = trackedReason(ending.kind, at: stroke, won: won,
                                          exactStroke: trackedStroke != nil, receive: rally.serveReceiveNote?.response) {
                var entry = StrokeReview(stroke: stroke, scenario: reason)
                if stroke == .later { entry.exactStroke = strokeNumber }
                if scoreboard.matchKind != .doubles, scoreboard.lineup(at: rally.pointTime)?.isDoubles != true,
                   rally.reconstruction?.requiresReview != true, existing == nil {
                    entry = entry.atPosition(hit?.hand)
                }
                let evidence = entry.position == nil ? "根据回合末尾可见的球路" : "球路与击球侧手腕、肩肘动作一致"
                return proposal(entry, evidence: evidence, time: ending.time)
            }
            if let trackedStroke {
                return proposal(StrokeReview(stroke: trackedStroke), evidence: "根据本球可辨认的发球和过网顺序", time: ending.time)
            }
        }
        if won, let play = award.winningPlay {
            let stroke: ReviewStroke?
            switch play {
            case .serve: stroke = .serve
            case .receive: stroke = .receive
            case .thirdBall: stroke = .third
            case .rally, .error: stroke = nil
            }
            if let stroke { return proposal(StrokeReview(stroke: stroke), evidence: "根据本球已记录的得分类型") }
        }
        return nil
    }

    private func reflectedPointReason(_ other: StrokeReview, won: Bool) -> StrokeReview? {
        if !won, var result = MatchAnalysis.opponentLoss(from: other) {
            if let scene = result.scenario, !result.stroke.scenarios(won: false).contains(scene) { result.scenario = nil }
            return result
        }
        guard won else { return nil }
        switch (other.stroke, other.mainScenario) {
        case (.serve, "发球下网"), (.serve, "发球出台"), (.serve, "发球违例"):
            return StrokeReview(stroke: .opponentServe)
        case (.receive, "接发下网"): return StrokeReview(stroke: .serve, scenario: "对方接发下网")
        case (.receive, "接发出界"): return StrokeReview(stroke: .serve, scenario: "对方接发出界")
        case (.receive, "漏接发球"): return StrokeReview(stroke: .serve, scenario: "对方漏接发球")
        case (.fourth, "拉球失误"): return StrokeReview(stroke: .third, scenario: "对方第四板拉球失误")
        case (.third, ReviewStroke.returnNet): return StrokeReview(stroke: .receive, scenario: ReviewStroke.opponentReturnNet)
        case (.third, ReviewStroke.returnLong): return StrokeReview(stroke: .receive, scenario: ReviewStroke.opponentReturnLong)
        case (.fourth, ReviewStroke.returnNet): return StrokeReview(stroke: .third, scenario: ReviewStroke.opponentReturnNet)
        case (.fourth, ReviewStroke.returnLong): return StrokeReview(stroke: .third, scenario: ReviewStroke.opponentReturnLong)
        default: return nil
        }
    }

    private func trackedReason(_ kind: RallyEndingEvidence.Kind, at stroke: ReviewStroke, won: Bool,
                               exactStroke: Bool, receive: ServeReceiveNote.Return?) -> String? {
        switch kind {
        case .net:
            switch stroke {
            case .serve: return won ? "对方接发下网" : "发球下网"
            case .receive: return won ? ReviewStroke.opponentReturnNet : "接发下网"
            case .third, .fourth, .later: return won ? ReviewStroke.opponentReturnNet : ReviewStroke.returnNet
            default: return nil
            }
        case .long:
            switch stroke {
            case .serve: return won ? "对方接发出界" : exactStroke ? "发球出台" : nil
            case .receive: return won ? ReviewStroke.opponentReturnLong : "接发出界"
            case .third, .fourth, .later: return won ? ReviewStroke.opponentReturnLong : ReviewStroke.returnLong
            default: return nil
            }
        case .unreturned:
            guard exactStroke else { return nil }
            switch stroke {
            case .serve: return won ? "对方漏接发球" : nil
            case .receive:
                if !won { return "漏接发球" }
                switch receive {
                case .shortPush: return "摆短得分"
                case .flick: return "挑打得分"
                case .banana: return "拧拉得分"
                case .loop: return "接发抢拉得分"
                default: return ReviewStroke.receiveWinner
                }
            case .third, .fourth, .later: return won ? ReviewStroke.unansweredWinner : ReviewStroke.unansweredLoss
            default: return nil
            }
        }
    }

    func acceptPointReason(_ suggestion: PointReasonSuggestion, for rally: Rally) {
        guard let clip = rallies.first(where: { $0.id == rally.id }),
              pointReasonSuggestion(for: clip) == suggestion else { return }
        reviewStroke(suggestion.entry.stroke, scenario: suggestion.entry.scenario, position: suggestion.entry.position, for: clip)
    }

    func applyPointReasons(_ proposals: [PointReasonProposal]) {
        guard operation == nil, !proposals.isEmpty else { return }
        let offered = Dictionary(uniqueKeysWithValues: pointReasonProposals().map { ($0.id, $0.suggestion) })
        let checked = proposals.filter { offered[$0.id] == $0.suggestion }
        guard !checked.isEmpty else { return }
        recordEdit {
            for proposal in checked {
                guard let award = scoreboard.award(for: proposal.rally) else { continue }
                scoreboard.setStrokeReview(proposal.suggestion.entry, for: proposal.id, player: pointReasonPlayer(for: award))
            }
        }
        status = "已采用 \(checked.count) 条建议，可一次撤回。"
    }

    // Never re-read project files while playing video. The live edit wins
    // over history, including after an undo, correction or deletion.
    var reasonFrequency: ReasonFrequency {
        if let cachedReasonFrequency { return cachedReasonFrequency }
        let current = currentProjectHistoryID
        let history = recentProjects.filter { $0.id != current }.map(\.reasons)
        let result = ReasonFrequency(samples: [ReasonFrequency.Sample(board: scoreboard, clips: rallies)] + history)
        cachedReasonFrequency = result
        return result
    }

    func commonPointReasons(for stroke: ReviewStroke, won: Bool) -> [String] {
        Array(reasonFrequency.ranked(won: won).filter { $0.stroke == stroke }.compactMap(\.scenario).prefix(2))
    }

    func commonPointReasonPairs(award: PointAward) -> [StrokeReview] {
        let player = pointReasonPlayer(for: award)
        return Array(reasonFrequency.ranked(won: award.winner == player).prefix(2))
    }

    private func reviewConfirmedRallies(table: TableCorners) {
        guard canReviewConfirmedRallies, let source else { return }
        let candidates = confirmedRalliesForReview
        let board = scoreboard
        let clips = rallies
        let length = duration
        let scoresToRead = Set(candidates.filter { board.award(for: $0)?.automatic != false }.map(\.id))
        let ranges = analysisRanges
        let readScores = board.sourceRegion != nil && !scoresToRead.isEmpty
        scoringTable = table
        pausePlayback()
        operation = "分析已确认回合"
        progress = 0
        status = ""
        job = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                var results = try await PointDetector.reviewConfirmedRallies(source, rallies: candidates, table: table,
                                                                             turns: board.turns, refinePointReasons: true) {
                    [weak self] fraction in await self?.setProgress(fraction * (readScores ? 0.80 : 1))
                }
                if readScores {
                    let recognized = try? await SourceScoreReader.scan(source, board: board, rallies: clips, duration: length, ranges: ranges, only: scoresToRead) {
                        [weak self] fraction in await self?.setProgress(0.80 + fraction * 0.20)
                    }
                    for (id, side) in recognized ?? [:] { results[id]?.sourceWinner = side }
                }
                try Task.checkCancellation()
                await self?.applyRallySuggestions(results)
            } catch { await self?.endOperation(error) }
        }
    }

    private func applyRallySuggestions(_ results: [UUID: RallyReviewSuggestion]) {
        recordEdit {
            for index in rallies.indices {
                if var result = results[rallies[index].id] {
                    let previous = rallies[index].reviewSuggestion
                    result.sourceWinner = result.sourceWinner ?? previous?.sourceWinner
                    result.shortRally = previous?.shortRally
                    result.reactionStrength = previous?.reactionStrength
                    rallies[index].reviewSuggestion = result
                }
            }
        }
        let exchanges = results.values.count { $0.exchange != nil }
        let proposed = rallies.count {
            results[$0.id] != nil && !hasConflictingWinnerSuggestion(for: $0) &&
                ($0.reviewSuggestion?.sourceWinner != nil || $0.reviewSuggestion?.winnerEnd != nil)
        }
        status = "已分析 \(results.count) 球 · 得失分建议 \(pointReasonProposals().count) · 判分建议 \(proposed) · 多拍 \(exchanges)"
        endOperation()
    }

    func setOpeningScore(left: Int, right: Int, leftGames: Int = 0, rightGames: Int = 0) {
        recordEdit {
            scoreboard.openingScore = MatchScore(left: min(999, max(0, left)), right: min(999, max(0, right)),
                                                 leftGames: min(scoreboard.format.winsRequired - 1, max(0, leftGames)),
                                                 rightGames: min(scoreboard.format.winsRequired - 1, max(0, rightGames)))
        }
    }

    func setNonPoint(_ rally: Rally, ignored: Bool, noServe: Bool = false) {
        guard operation == nil, rallies.contains(where: { $0.id == rally.id }) else { return }
        let wasNonPoint = scoreboard.isNonPoint(rally)
        recordEdit {
            scoreboard.setNonPoint(rally, ignored: ignored, noServe: noServe)
            if !ignored { restoreDuplicate(rally) }
        }
        if ignored && !wasNonPoint { advanceIfReviewed(rally) }
    }

    func markServiceLet(_ rally: Rally) {
        guard operation == nil, rallies.contains(where: { $0.id == rally.id }) else { return }
        recordEdit { scoreboard.markServiceLet(rally) }
    }

    func excludeDuplicate(_ rally: Rally) {
        guard let index = rallies.firstIndex(where: { $0.id == rally.id }) else { return }
        recordEdit {
            scoreboard.setNonPoint(rally, ignored: true)
            rallies[index].included = false
            rallies[index].excludedAsDuplicate = true
        }
    }

    private func restoreDuplicate(_ rally: Rally) {
        guard let index = rallies.firstIndex(where: { $0.id == rally.id }), rallies[index].excludedAsDuplicate else { return }
        rallies[index].excludedAsDuplicate = false
        rallies[index].included = true
    }

    func playerNameInput(_ side: MatchSide) -> String {
        if let draft = playerNameDrafts[side] { return draft }
        let name = side == .left ? scoreboard.leftName : scoreboard.rightName
        return name == defaultPlayerName(side) ? "" : name
    }

    func setPlayerNameInput(_ value: String, for side: MatchSide) {
        playerNameDrafts[side] = value
    }

    func commitPlayerNames() {
        guard !playerNameDrafts.isEmpty else { return }
        setScoreboardNames(left: playerNameInput(.left), right: playerNameInput(.right))
    }

    private func defaultPlayerName(_ side: MatchSide) -> String { side == .left ? "选手 A" : "选手 B" }

    private func cleanPlayerName(_ text: String, side: MatchSide) -> String {
        let name = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(16))
        return name.isEmpty ? defaultPlayerName(side) : name
    }

    func setScoreboardNames(left: String, right: String) {
        let first = cleanPlayerName(left, side: .left)
        let second = cleanPlayerName(right, side: .right)
        if !playerNameDrafts.isEmpty { playerNameDrafts = [:] }
        guard first != scoreboard.leftName || second != scoreboard.rightName else { return }
        recordEdit {
            scoreboard.leftName = first
            scoreboard.rightName = second
        }
    }

    func setPlayerProfiles(left: PlayerProfile, right: PlayerProfile, match: MatchDetails? = nil) {
        recordEdit {
            if let match { scoreboard.matchDetails = match == MatchDetails() ? nil : match }
            scoreboard.leftProfile = left == PlayerProfile() ? nil : left
            scoreboard.rightProfile = right == PlayerProfile() ? nil : right
        }
    }

    // The list can edit a different rally while the current one is playing.
    // Bind the edit to the point and perspective shown when the popover opened.
    private func editableReasonClip(for point: PointAward, player: MatchSide) -> Rally? {
        guard operation == nil, clipMode == .allRallies, !point.automatic,
              let clip = visibleRallies.first(where: { $0.id == point.id }),
              clip.isBoundaryConfirmed, !clip.excludedAsDuplicate, !scoreboard.isNonPoint(clip),
              scoreboard.award(for: clip) == point, pointReasonPlayer(for: point) == player else { return nil }
        return clip
    }

    @discardableResult
    func clearPointReason(for point: PointAward, player: MatchSide, legacyStage: LossStage?) -> Bool {
        guard let clip = editableReasonClip(for: point, player: player),
              let index = rallies.firstIndex(where: { $0.id == clip.id }) else { return false }
        let won = player == point.winner
        guard won || clip.lossStage == legacyStage,
              point.strokeReviews?[player.rawValue] != nil || (won ? point.winningPlay != nil : clip.lossStage != nil)
        else { return false }
        recordEdit {
            scoreboard.clearPointReason(for: point.id, player: player)
            // Loss stages in older projects live on the clip, separate from the award.
            if !won && clip.lossStage != nil { rallies[index].lossStage = nil }
        }
        return true
    }

    @discardableResult
    func editPointReason(_ entry: StrokeReview, for point: PointAward, player: MatchSide) -> Bool {
        guard editableReasonClip(for: point, player: player) != nil else { return false }
        let won = point.winner == player
        guard ReviewStroke.stages(won: won).contains(entry.stroke), entry.complete(won: won),
              entry.position == nil || entry.mainScenario.map(ReviewStroke.supportsPosition) == true else { return false }
        recordEdit { scoreboard.setStrokeReview(entry, for: point.id, player: player) }
        return true
    }

    func reviewStroke(_ stroke: ReviewStroke, scenario: String? = nil, position: ReviewStroke.CourtPosition? = nil,
                      for rally: Rally) {
        guard operation == nil, let index = rallies.firstIndex(where: { $0.id == rally.id }) else { return }
        let rally = rallies[index]
        guard rally.isBoundaryConfirmed, let award = scoreboard.award(for: rally), !award.automatic else { return }
        let player = pointReasonPlayer(for: award)
        let won = award.winner == player
        let wasPending = reviewStep(for: rally) == .lossStage
        let group = scenario.map(ReviewStroke.groupedScenario)
        guard ReviewStroke.stages(won: won).contains(stroke),
              group.map(stroke.scenarios(won: won).contains) ?? true,
              position == nil || group.map(ReviewStroke.supportsPosition) == true else { return }
        let entry = StrokeReview(stroke: stroke, scenario: scenario, position: position)
        recordEdit {
            scoreboard.setStrokeReview(entry, for: rally.id, player: player)
        }
        if wasPending, entry.complete(won: won) { advanceIfReviewed(rally) }
    }

    func setServeReceiveNote(_ note: ServeReceiveNote, for rally: Rally) {
        guard operation == nil, let index = rallies.firstIndex(where: { $0.id == rally.id }),
              rallies[index].isBoundaryConfirmed, !rallies[index].excludedAsDuplicate,
              !scoreboard.isNoServeSegment(rallies[index]) else { return }
        let serverChanged = note.server != activeServeNote(for: rallies[index])?.server
        recordEdit {
            var note = note
            if !serverChanged {
                // Editing spin or placement must not reactivate a superseded server.
                note.server = rallies[index].serveReceiveNote?.server
            } else {
                if note.server != nil { rallies[index].serverOverride = nil }
                if rallies[index].serverOverride == nil {
                    rallies[index].serviceRunRevision = note.server == nil ? nil : nextServiceRevision
                    rallies[index].serviceRunOffset = note.server == nil ? nil : 0
                }
            }
            rallies[index].serveReceiveNote = note.hasDetails || note.server != nil ? note : nil
        }
    }

    func setInitiative(_ review: InitiativeReview, for rally: Rally) {
        guard operation == nil, let clip = rallies.first(where: { $0.id == rally.id }),
              clip.isBoundaryConfirmed, !clip.excludedAsDuplicate, !scoreboard.isNonPoint(clip),
              !scoreboard.isNoServeSegment(clip) else { return }
        recordEdit { scoreboard.setInitiative(review, for: clip.id) }
    }

    func recordThirdBall(_ id: UUID, server: MatchSide, outcome: InitiativeReview.Landing?) {
        guard let rally = rallies.first(where: { $0.id == id }),
              let point = scoreboard.award(for: rally), !point.automatic else { return }
        var review = point.initiative ?? InitiativeReview()
        review.landing = outcome.map { .init(server: server, outcome: $0) }
        setInitiative(review, for: rally)
    }

    func setWinningPlay(_ play: WinningPlay?, for rally: Rally) {
        recordEdit { scoreboard.setWinningPlay(play, for: rally.id) }
    }

    func setFeaturedPlayer(_ side: MatchSide?) {
        recordEdit { scoreboard.featuredPlayer = side }
    }

    func setFirstGameLeftPlayer(_ player: MatchSide) {
        recordEdit { scoreboard.firstGameLeftPlayer = player }
    }

    func toggleStripOrder(in game: GameMark, at time: Double) {
        guard operation == nil, time < duration else { return }
        recordEdit { scoreboard.toggleStripOrder(in: game.id, at: time) }
    }

    func resetStripOrder(in game: GameMark) {
        guard operation == nil, let i = scoreboard.games.firstIndex(where: { $0.id == game.id }) else { return }
        recordEdit { scoreboard.games[i].stripSwitches = nil }
    }

    func setScoreboardPosition(_ placement: ScoreboardPosition) {
        recordEdit { scoreboard.position = placement }
    }

    func setScoreFade(_ enabled: Bool) {
        recordEdit { scoreboard.fadesScoreChanges = enabled }
    }

    func showPointReasons(_ enabled: Bool) {
        recordEdit { scoreboard.showsPointReasons = enabled }
    }

    func setScoreboardSize(_ size: CGFloat) {
        recordEdit { scoreboard.sizeFactor = min(Scoreboard.sizes.upperBound, max(Scoreboard.sizes.lowerBound, size)) }
    }

    func setMatchFormat(_ format: MatchFormat) {
        guard scoreboard.format != format else { return }
        recordEdit {
            scoreboard.format = format
            if format.showsGames {
                scoreboard.openingScore.leftGames = min(format.winsRequired - 1, scoreboard.openingScore.leftGames)
                scoreboard.openingScore.rightGames = min(format.winsRequired - 1, scoreboard.openingScore.rightGames)
            }
        }
    }

    func adjustScore(left: Bool, by delta: Int) {
        player.pause()
        recordEdit { scoreboard.adjustPoint(for: left ? .left : .right, by: delta, at: position) }
    }

    func resetScore() {
        player.pause()
        recordEdit { scoreboard.resetPoints(at: position) }
    }

    func removeScore(_ cue: ScoreCue) {
        recordEdit { scoreboard.remove(cue) }
    }

    @discardableResult
    func moveScoreChange(from time: Double, to requested: Double) -> Double {
        guard operation == nil, requested.isFinite else { return time }
        let target = self.time(min(duration, max(0, requested))).seconds
        recordEdit { scoreboard.moveManualCue(from: time, to: target) }
        return target
    }

    // The preview rail never creates a point or promotes a suggested score.
    func singleScoreTrack(for clip: Rally) -> JunctionReview.ScoreTrack? {
        guard operation == nil, selection == clip, clipMode == .allRallies,
              !clip.excludedAsDuplicate, clip.isBoundaryConfirmed,
              scoreboard.gameID(at: clip.pointTime) == reviewGame.id,
              let point = scoreboard.award(for: clip), !point.automatic,
              clip.start <= point.time, point.time < clip.end else { return nil }
        let first = scoreboard.awardTime(for: clip, near: clip.start)
        let last = scoreboard.awardTime(for: clip, near: clip.end)
        guard first < last else { return nil }
        return .init(origin: point.time, point: point, range: AnalysisRange(start: first, end: clip.end), latest: last)
    }

    @discardableResult
    func adjustSingleScore(_ track: JunctionReview.ScoreTrack, for clip: Rally, to seconds: Double) -> Bool {
        guard seconds.isFinite, singleScoreTrack(for: clip) == track, seconds != track.point.time else { return false }
        let target = track.target(seconds)
        guard target != track.point.time else { return false }
        pausePlayback()
        moveRallyScore(clip, to: target)
        previewScoreChange(track, at: target)
        return true
    }

    private func previewScoreChange(_ track: JunctionReview.ScoreTrack, at target: Double) {
        guard playbackReady else { return }
        previewRallyID = track.point.id
        let start = max(track.range.start, target - 1.5)
        let end = min(track.range.end, target + 1.5)
        beginPreview(from: start, to: rallyPreviewEnd(at: end))
    }

    func rallyScoreTime(for id: UUID, near seconds: Double) -> Double? {
        guard operation == nil, seconds.isFinite, let clip = rallies.first(where: { $0.id == id }),
              clip.isBoundaryConfirmed, scoreboard.award(for: clip)?.automatic == false else { return nil }
        return scoreboard.awardTime(for: clip, near: seconds)
    }

    func moveRallyScore(_ rally: Rally, to seconds: Double) {
        guard let target = rallyScoreTime(for: rally.id, near: seconds),
              let clip = rallies.first(where: { $0.id == rally.id }) else { return }
        recordEdit { scoreboard.moveAward(for: clip, to: target) }
    }

    func pendingCuts(in game: GameMark) -> [Rally] {
        let spans = selectedSpans(for: game)
        return rallies(in: game).filter { clip in
            !clip.isBoundaryConfirmed && !clip.excludedAsDuplicate && !scoreboard.isConfirmed(clip) &&
                !scoreboard.hasManualPoint(in: clip) && spans.contains { $0.start <= clip.start && clip.end <= $0.end }
        }
    }

    func cutQueue(in game: GameMark, doubtsOnly: Bool) -> [Rally] {
        let pending = pendingCuts(in: game)
        return doubtsOnly ? pending.filter(needsRallyConfirmation) : pending
    }

    func joinedNeighbor(for clip: Rally) -> Rally? {
        guard selection == clip, canMergeSelection, let next = adjacentRally(offset: 1),
              GameAudit.canGroup(clip, next, board: scoreboard),
              selectedSpans(for: reviewGame).contains(where: { $0.start <= clip.start && next.end <= $0.end }) else { return nil }
        return next
    }

    func cutEvidence(for clip: Rally) -> String {
        guard let scan = currentScan, scan.detectorVersion == TimelineEventScan.currentVersion,
              let flights = scan.endingFlights else { return "没有最新球路数据，请看画面" }
        if clip.reconstruction?.joinedAt != nil { return "已接回相邻片段，请检查交界处" }
        if GameAudit.hasReturn(in: clip, flights: flights) {
            if reviewGame.openingServeTime == nil, !openingCandidates(before: clip).isEmpty {
                return "有往返球路，若此前是热身可从这球开局"
            }
            return "有往返球路，检查发球和收尾是否完整"
        }
        if clip.reconstruction?.hasExchange == true { return "有过网线索，来回球路未连上" }
        return "没跟到连续回球，留意短球或递球"
    }

    // Only offer a bulk opening correction when every preceding clip is
    // untouched and in this same selected span. This is one undoable edit.
    func openingCandidates(before clip: Rally) -> [Rally] {
        let game = reviewGame
        guard clipMode == .allRallies, game.openingServeTime == nil, selection == clip, !clip.isBoundaryConfirmed,
              !scoreboard.isReviewed(clip), !clip.excludedAsDuplicate,
              let scope = selectedSpans(for: game).first, scope.start <= clip.start, clip.end <= scope.end,
              !scoreboard.hasManualPoint(from: scope.start, to: clip.end) else { return [] }
        let earlier = rallies(in: game).prefix { $0.id != clip.id }
        guard !earlier.isEmpty, earlier.allSatisfy({
            scope.start <= $0.start && $0.end <= clip.start + 0.001 && GameAudit.canDiscardCandidate($0, board: scoreboard)
        }) else { return [] }
        return Array(earlier)
    }

    @discardableResult
    func startGameAtCut(_ clip: Rally) -> Bool {
        let prior = openingCandidates(before: clip)
        guard operation == nil, !prior.isEmpty,
              let index = scoreboard.games.firstIndex(where: { $0.id == reviewGame.id }) else { return false }
        let ids = Set(prior.map(\.id))
        pausePlayback()
        recordEdit {
            scoreboard.games[index].openingServeTime = clip.start
            rallies.removeAll { ids.contains($0.id) }
        }
        status = "已从这球开局，排除前 \(prior.count) 段 · ⌘Z 撤销"
        return true
    }

    func quickPoints(in game: GameMark) -> [Rally] {
        let spans = selectedSpans(for: game)
        return rallies(in: game).filter { clip in
            !clip.excludedAsDuplicate && !scoreboard.isConfirmed(clip) && !scoreboard.hasManualPoint(in: clip) &&
                spans.contains { $0.start <= clip.start && clip.end <= $0.end }
        }
    }

    func previewFinish(_ clip: Rally, rate: Float? = nil) {
        guard operation == nil, let current = rallies.first(where: { $0.id == clip.id }) else { return }
        let window = current.finishPreview(awardTime: scoreboard.award(for: current)?.time).range
        locate(current, at: window.start)
        playPreview(from: window.start, to: window.end, rate: rate)
    }

    // Score and approve this cut as one undoable action. Do not duplicate
    // independent scoreboard edits, or reopen an already decided point.
    @discardableResult
    func quickScore(_ clip: Rally, winner: MatchSide, reason: StrokeReview? = nil,
                    inferReason: Bool = true) -> Bool {
        guard selectedID == clip.id else { return false }
        return applyQuickScore(clip, winner: winner, reason: reason, inferReason: inferReason)
    }

    private func applyQuickScore(_ clip: Rally, winner: MatchSide, reason: StrokeReview?, inferReason: Bool) -> Bool {
        guard operation == nil, clipMode == .allRallies,
              let index = rallies.firstIndex(where: { $0.id == clip.id }),
              rallies[index] == clip, quickPoints(in: reviewGame).contains(clip) else { return false }
        let player = scoreboard.markedPlayer ?? winner.opposite
        let won = player == winner
        if let reason {
            guard ReviewStroke.stages(won: won).contains(reason.stroke), reason.complete(won: won) else { return false }
        }
        let include = needsRallyConfirmation(clip)
        pausePlayback()
        recordEdit {
            rallies[index].boundariesConfirmed = true
            if include { rallies[index].included = true }
            if scoreboard.sourceRegion == nil { scoreboard.enabled = true }
            recordWinner(winner, for: rallies[index], reason: reason, inferReason: inferReason)
        }
        status = scoreboard.name(winner) + "得分 · 已确认本球，可撤销"
        return true
    }

    private func reviewTurn(for clip: Rally) -> Scoreboard.ServiceTurn? {
        guard let game = scoreboard.games.last(where: { $0.start <= clip.pointTime }) else { return nil }
        return scoreboard.serviceTurns(in: rallies(in: game))[clip.id]
    }

    // Use the same evidence for +1, quick review and multi-select approval.
    // An existing time or an explicit choice always takes priority.
    private func recordWinner(_ winner: MatchSide, for clip: Rally, reason: StrokeReview? = nil,
                              inferReason: Bool = true) {
        let prior = scoreboard.award(for: clip)
        let turn = reviewTurn(for: clip)
        let swapped = scoreboard.swapsEnds(at: clip.start, score: scoreboard.score(at: clip.start))
        let serving = turn.map { swapped ? $0.player.opposite : $0.player }
        let review = clip.reviewSuggestion
        let supported = turn?.conflictsWithOpeningOrder != true &&
            review?.consistentFinish(in: clip, serving: serving) == true &&
            visualWinnerSuggestion(for: clip) == winner && suggestedRallyWinner(clip) == winner
        scoreboard.setWinner(winner, for: clip, automatic: false)
        if prior == nil {
            let moment = supported ? (review?.ending?.time ?? review?.finish) : nil
            if let stamp = moment ?? clip.visualEnd ?? clip.motionEnd, stamp.isFinite,
               clip.start <= stamp, stamp < clip.end, scoreboard.awardTime(for: clip, near: stamp) == stamp {
                scoreboard.moveAward(for: clip, to: stamp)
            }
        }
        if let reason {
            scoreboard.setStrokeReview(reason, for: clip.id, player: scoreboard.markedPlayer ?? winner.opposite)
        } else if inferReason && supported && prior?.automatic != false && prior?.strokeReviews == nil {
            fillTrackedReason(for: clip, server: turn?.player)
        }
    }

    // A list correction targets the displayed point, even while a different rally plays.
    // Reject a stale row rather than flipping the point a second time.
    @discardableResult
    func correctRallyWinner(_ point: PointAward) -> Bool {
        guard operation == nil, clipMode == .allRallies, !point.automatic,
              let clip = rallies.first(where: { $0.id == point.id }),
              !clip.excludedAsDuplicate, !scoreboard.isNonPoint(clip),
              scoreboard.gameID(at: clip.pointTime) == reviewGame.id,
              scoreboard.award(for: clip) == point else { return false }
        let winner = point.winner.opposite
        recordEdit { scoreboard.setWinner(winner, for: clip, automatic: false) }
        status = "已改判给\(scoreboard.lineupName(winner, in: reviewGame)) · 记分时间未变，可撤销"
        return true
    }

    func markWinner(_ winner: MatchSide, for rally: Rally) {
        guard operation == nil, let rally = rallies.first(where: { $0.id == rally.id }), rally.isBoundaryConfirmed else { return }
        let wasPending = needsReview(rally)
        recordEdit {
            restoreDuplicate(rally)
            if scoreboard.sourceRegion == nil { scoreboard.enabled = true }
            recordWinner(winner, for: rally)
        }
        if wasPending, clipMode == .highlights { advanceIfReviewed(rally) }
    }

    func scoreAtPlayhead(_ side: MatchSide) {
        guard showingEditor, operation == nil else { return }
        let seconds = position
        pausePlayback()
        let clip = rally(at: seconds)
        if let clip { select(clip, at: seconds) }
        if let clip, !clip.isBoundaryConfirmed {
            editorPane = .rallies
            status = "先确认这一球的起点和终点，再记分。"
            return
        }
        let wasPending = clip.map(needsReview) ?? false
        recordEdit {
            if scoreboard.sourceRegion == nil { scoreboard.enabled = true }
            if let clip {
                restoreDuplicate(clip)
                scoreboard.setWinner(side, for: clip, automatic: false)
                scoreboard.moveAward(for: clip, to: seconds)
            } else {
                scoreboard.adjustPoint(for: side, by: 1, at: seconds)
            }
        }
        if let clip, wasPending, clipMode == .highlights { advanceIfReviewed(clip) }
    }

    func removeAward(_ award: PointAward) {
        recordEdit { scoreboard.removeAward(award.id) }
    }

    private var nextServiceRevision: Int {
        let latest = max(rallies.compactMap(\.serviceRunRevision).max() ?? 0,
                         inactiveRallies.compactMap(\.serviceRunRevision).max() ?? 0)
        return latest < Int.max ? latest + 1 : latest
    }

    // Confirming a projected server keeps the run's position and precedence.
    // Only switching sides should supersede later manual corrections.
    @discardableResult
    func setPictureServer(_ side: MatchSide, for clip: Rally) -> Bool {
        guard operation == nil, clipMode == .allRallies, selection == clip,
              pictureRally?.id == clip.id, scoreboard.gameID(at: clip.pointTime) == reviewGame.id,
              !clip.excludedAsDuplicate, !scoreboard.isNonPoint(clip), !scoreboard.isNoServeSegment(clip) else { return false }
        if let turn = reviewTurn(for: clip), turn.player == side {
            guard !turn.isConfirmed(for: clip) else { return false }
            setServer(side, for: clip, offset: max(0, (turn.numberInRun ?? 1) - 1), revision: turn.anchorRevision)
        } else {
            setServer(side, for: clip)
        }
        return true
    }

    func setServer(_ player: MatchSide?, for rally: Rally, offset: Int = 0, revision: Int? = nil) {
        guard operation == nil, let i = rallies.firstIndex(where: { $0.id == rally.id }),
              !rallies[i].excludedAsDuplicate, !scoreboard.isNoServeSegment(rallies[i]) else { return }
        recordEdit {
            // Keep any spin, placement and receive annotations. Only one
            // explicit server should be active when switching entry points.
            if player != nil || rallies[i].serverOverride == nil {
                rallies[i].serveReceiveNote?.server = nil
                if rallies[i].serveReceiveNote?.hasDetails == false { rallies[i].serveReceiveNote = nil }
            }
            rallies[i].serviceRunRevision = player == nil ? nil : (revision ?? nextServiceRevision)
            rallies[i].serverOverride = player
            rallies[i].serviceRunOffset = player == nil ? nil : offset
        }
    }

    func identifyServers() {
        guard let source, let table = scoringTable, operation == nil else { return }
        let clips = rallies(in: reviewGame).filter { !$0.excludedAsDuplicate && !scoreboard.isNoServeSegment($0) }
        guard !clips.isEmpty else { return }
        let length = duration
        let turns = scoreboard.turns
        let ranges = analysisRanges
        operation = "识别本局发球方"
        progress = 0
        job = Task { [weak self] in
            do {
                let found = try await PointDetector.scan(source, duration: length, rallies: clips, table: table, serving: true, turns: turns, ranges: ranges) {
                    [weak self] fraction in await self?.setProgress(fraction)
                }
                try Task.checkCancellation()
                guard let self else { return }
                self.recordEdit {
                    for i in self.rallies.indices where self.rallies[i].observedServeSide == nil {
                        self.rallies[i].observedServeSide = found[self.rallies[i].id]
                    }
                }
                self.status = "本次从画面识别出 \(found.count) 球的发球方。"
                self.endOperation()
            } catch { self?.endOperation(error) }
        }
    }

    func detectWinners(table: TableCorners) {
        guard let source, operation == nil else { return }
        guard table.layout != nil else {
            status = "请沿球台边缘依次标记四个角。"
            return
        }
        let selectedGame = scoringGame
        scoringGame = nil
        let candidates = rallies.filter {
            (selectedGame == nil || scoreboard.gameID(at: $0.pointTime) == selectedGame) &&
                !needsRallyConfirmation($0) && !scoreboard.isNonPoint($0) && scoreboard.award(for: $0)?.automatic != false
        }
        guard !candidates.isEmpty else {
            status = rallies.isEmpty ? "先剪出回合，再开始自动判分。" : "当前回合已经全部确认。"
            return
        }
        player.pause()
        let length = duration
        scoringTable = table
        let turns = scoreboard.turns
        let ranges = analysisRanges
        operation = "追踪回合末尾的球"
        progress = 0
        status = ""
        job = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let points = try await PointDetector.scan(source, duration: length, rallies: candidates, table: table, turns: turns, ranges: ranges) {
                    [weak self] fraction in await self?.setProgress(fraction)
                }
                try Task.checkCancellation()
                await self?.applyDetectedWinners(points, candidates: candidates)
            } catch {
                await self?.endOperation(error)
            }
        }
    }

    private func applyDetectedWinners(_ points: [UUID: MatchSide], candidates: [Rally]) {
        let blocked = Set(candidates.filter(hasUnresolvedReturn).map(\.id))
        let points = points.filter { !blocked.contains($0.key) }
        recordEdit {
            scoreboard.applyInferred(points, to: candidates)
            if !points.isEmpty {
                if scoreboard.sourceRegion == nil { scoreboard.enabled = true }
                editorPane = .rallies
            }
        }
        if points.isEmpty {
            status = "这些回合没看清球的落台和出界，可手动确认得分方。"
        } else {
            let unresolved = candidates.count { !scoreboard.isReviewed($0) }
            status = "已生成 \(points.count) 条得分建议，另有 \(unresolved) 段需手动判分。"
        }
        endOperation()
    }

    func undoEdit() {
        guard canUndo, let previous = undoStack.popLast() else { return }
        let selectedBeforeUndo = selectedID
        redoStack.append(editSnapshot)
        restore(previous)
        if selectedID != selectedBeforeUndo, let selection { select(selection) }
        status = "已撤销上一步。"
    }

    func redoEdit() {
        guard canRedo, let next = redoStack.popLast() else { return }
        let selectedBeforeRedo = selectedID
        undoStack.append(editSnapshot)
        restore(next)
        if selectedID != selectedBeforeRedo, let selection { select(selection) }
        status = "已重做上一步。"
    }

    private struct EditSnapshot: Equatable, Codable {
        let rallies: [Rally]
        let inactiveRallies: [Rally]?
        let rejectedRallies: [RallyExclusion]?
        let lastAnalysisUsedVideo: Bool?
        let checkedOpeningRanges: [AnalysisRange]?
        let selectedID: UUID?
        let ranges: [AnalysisRange]
        let rangeStart: Double?
        let focusedRangeStart: Double?
        let crop: FrameCrop
        var scoreboard: Scoreboard
        let pane: EditorPane
        let mode: ClipMode
        let supplementsScore: Bool
        let matchReview: MatchReviewReceipt?
    }

    private struct RallyExclusion: Equatable, Codable {
        let start: Double
        let end: Double
        let point: Double

        func matches(_ clip: Rally) -> Bool {
            let trimmedEnd = clip.endWithoutReaction
            let overlap = min(end, trimmedEnd) - max(start, clip.start)
            let difference = abs(point - clip.pointTime)
            if difference <= 0.45 && overlap >= (trimmedEnd - clip.start) * 0.70 { return true }
            if let originalPoint = clip.reconstruction?.originalAudioPoint,
               let originalEnd = clip.reconstruction?.originalAudioEnd,
               abs(point - originalPoint) <= 0.45,
               min(end, originalEnd) - max(start, clip.start) >= (originalEnd - clip.start) * 0.70 {
                return true
            }

            // The same rejected crossing pair can acquire a longer lead-in
            // after a new scan. Match both actual contacts and the same end.
            if difference <= 0.45, let proof = clip.reconstruction, let cues = proof.qualification?.sources,
               cues.count >= 2, cues.allSatisfy({ $0.kind == .crossing && start <= $0.time && $0.time <= end }),
               trimmedEnd <= end + 0.45, overlap >= (end - start) * 0.85,
               proof.joinedAt == nil, proof.serviceStartRepair == nil, !clip.visualVerified { return true }

            // Added lead-in must not revive a rejected sound-only cut. Match
            // the old ending and its last contact, while allowing new visual evidence.
            if clip.softAudioRecovery == true, !clip.visualVerified, clip.motionEnd == nil,
               let last = clip.lastImpact, start <= last, last <= end,
               difference <= 0.45, trimmedEnd <= end + 0.45,
               overlap >= (end - start) * 0.85 {
                return true
            }

            // A motion-only recheck can grow a previously rejected pickup
            // around its old cut. An independent contact or trace stays eligible.
            return clip.motionEnd != nil && !clip.visualVerified && clip.detectedImpacts.isEmpty &&
                difference <= 1.5 && overlap >= (end - start) * 0.85 &&
                clip.start >= start - 1.6 && trimmedEnd <= end + 1.6
        }
    }

    private enum ProjectError: LocalizedError {
        case invalid, missingVideo(String), emptyTitle, savedProjectChanged, openElsewhere
        var errorDescription: String? {
            switch self {
            case .invalid: "项目格式不兼容，或里面的剪点已超出原录像范围。"
            case .missingVideo(let name): "找不到原录像「\(name)」。把录像放回原位置，再打开项目。"
            case .emptyTitle: "请输入项目名称。"
            case .openElsewhere: "这个项目已在其他窗口打开，请在原窗口操作。"
            case .savedProjectChanged: "这个路径上的项目已更换。请打开对应项目后再重命名。"
            }
        }
    }

    private struct Project: Codable {
        let schema: Int
        let source: URL
        let bookmark: Data?
        let edit: EditSnapshot
        let page: StudioPage
        let resumePage: StudioPage
        let position: Double
        let reviewGame: Double
        let table: TableCorners?
        let useVideo: Bool
        let visualStarts: Bool?
        let sensitivity: Double
        let rallyGap: Double
        let reactionSeconds: Double?
        let playbackRate: Float?
        let autoAdvanceReview: Bool?
        let timelineWindow: AnalysisRange?
        var libraryID: UUID?
        let savedFile: URL?
        var title: String?
        let serveStudy: ServeStudySettings?
        let techniqueMontage: [TechniqueMontageItem]?
        let serveReviewGroups: [ServeReviewGroup]?
        let highlightFocus: String?
        var timelineEventScan: TimelineEventScan?

        var displayTitle: String { title ?? (savedFile ?? source).deletingPathExtension().lastPathComponent }

        func encoded() throws -> Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return try encoder.encode(self)
        }

        func isValid(duration: Double) -> Bool {
            func valid(_ start: Double, _ end: Double) -> Bool { start >= 0 && end > start && end <= duration + 0.001 }
            let marks = edit.scoreboard.games.map(\.start)
            let cuts = edit.rallies + (edit.inactiveRallies ?? [])
            return schema == 1 && source.isFileURL && marks.first == 0 && marks == marks.sorted() &&
                Set(marks).count == marks.count && marks.allSatisfy { $0 >= 0 && $0 < duration } &&
                position >= 0 && position <= duration + 0.001 && FrameCrop.valid(edit.crop.rect) &&
                edit.scoreboard.games.allSatisfy { $0.framing.map(FrameCrop.valid) ?? true } &&
                cuts.allSatisfy { valid($0.start, $0.end) && ($0.framing.map(FrameCrop.valid) ?? true) } &&
                Set(cuts.map(\.id)).count == cuts.count &&
                edit.ranges.allSatisfy { valid($0.start, $0.end) }
        }

        func locateSource() throws -> URL {
            var stale = false
            if let bookmark, let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                                relativeTo: nil, bookmarkDataIsStale: &stale),
               url.isFileURL, FileManager.default.fileExists(atPath: url.path) { return url }
            guard source.isFileURL, FileManager.default.fileExists(atPath: source.path) else {
                throw ProjectError.missingVideo(source.lastPathComponent)
            }
            return source
        }
    }

    private func projectSnapshot(savedFile: URL?) throws -> Project {
        guard let source else { throw ProjectError.invalid }
        var savedEdit = editSnapshot
        if !playerNameDrafts.isEmpty {
            savedEdit.scoreboard.leftName = cleanPlayerName(playerNameInput(.left), side: .left)
            savedEdit.scoreboard.rightName = cleanPlayerName(playerNameInput(.right), side: .right)
        }
        return Project(schema: 1, source: source, bookmark: sourceBookmark, edit: savedEdit,
                       page: page, resumePage: resumePage, position: position, reviewGame: reviewGameStart,
                       table: scoringTable, useVideo: useVideoForRallies, visualStarts: useVisualServeDetection,
                       sensitivity: sensitivity, rallyGap: rallyGap, reactionSeconds: reactionSeconds,
                       playbackRate: playbackRate, autoAdvanceReview: autoAdvanceReview, timelineWindow: timelineWindow,
                       libraryID: libraryID, savedFile: savedFile, title: projectTitleOverride,
                       serveStudy: serveStudy == ServeStudySettings() ? nil : serveStudy,
                       techniqueMontage: techniqueMontage.isEmpty ? nil : techniqueMontage,
                       serveReviewGroups: serveReviewGroups.isEmpty ? nil : serveReviewGroups,
                       highlightFocus: highlightFocus.rawValue, timelineEventScan: timelineEventScan)
    }

    func renameProject(_ name: String, historyID: URL) throws {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw ProjectError.emptyTitle }
        guard operation == nil, historyID.deletingLastPathComponent().resolvingSymlinksInPath().path == historyFolder.path else {
            throw ProjectError.invalid
        }
        let files = FileManager.default
        guard owner(of: [historyID.resolvingSymlinksInPath()]) == nil else { throw ProjectError.openElsewhere }
        let current = historyID.resolvingSymlinksInPath() == currentProjectHistoryID?.resolvingSymlinksInPath()
        var project = try current ? projectSnapshot(savedFile: projectURL) : readProject(at: historyID)
        project.title = title
        let snapshot = try project.encoded()
        var updates: [(url: URL, data: Data)] = [(historyID, snapshot)]
        if current {
            try files.createDirectory(at: historyFolder, withIntermediateDirectories: true)
            if writesLastProject { updates.append((recoveryURL, snapshot)) }
            if let projectURL { updates.append((projectURL, snapshot)) }
        } else {
            if var recovery = try? readProject(at: recoveryURL),
               historyURL(source: recovery.source, saved: recovery.savedFile, id: recovery.libraryID).resolvingSymlinksInPath() == historyID.resolvingSymlinksInPath() {
                recovery.title = title
                updates.append((recoveryURL, try recovery.encoded()))
            }
            if let savedFile = project.savedFile, files.fileExists(atPath: savedFile.path) {
                var saved = try readProject(at: savedFile)
                guard saved.source.standardizedFileURL == project.source.standardizedFileURL,
                      saved.libraryID == project.libraryID else { throw ProjectError.savedProjectChanged }
                saved.title = title
                updates.append((savedFile, try saved.encoded()))
            }
        }
        try writeRenamedProjects(updates)
        if current {
            projectTitleOverride = title
            lastSavedProject = snapshot
        }
        status = "已将项目重命名为「\(title)」。"
        loadProjectHistory()
    }

    private func readProject(at file: URL) throws -> Project {
        let project = try JSONDecoder().decode(Project.self, from: Data(contentsOf: file))
        guard project.schema == 1 else { throw ProjectError.invalid }
        return project
    }

    private func writeRenamedProjects(_ updates: [(url: URL, data: Data)]) throws {
        let files = FileManager.default
        var seen = Set<URL>()
        let backups = try updates.filter { seen.insert($0.url.standardizedFileURL).inserted }.map { update in
            let original = try files.fileExists(atPath: update.url.path) ? Data(contentsOf: update.url) : nil
            return (url: update.url, data: update.data, original: original)
        }
        var written = 0
        do {
            for update in backups {
                try update.data.write(to: update.url, options: .atomic)
                written += 1
            }
        } catch {
            for update in backups.prefix(written).reversed() {
                if let original = update.original { try? original.write(to: update.url, options: .atomic) }
                else { try? files.removeItem(at: update.url) }
            }
            throw error
        }
    }

    func saveProject(to file: URL) throws {
        guard owner(of: [file.resolvingSymlinksInPath()]) == nil else { throw ProjectError.openElsewhere }
        commitPlayerNames()
        try projectSnapshot(savedFile: file).encoded().write(to: file, options: .atomic)
        projectURL = file
        status = "已保存项目「\(file.lastPathComponent)」。"
    }

    func chooseProjectDestination(saveAs: Bool = false) {
        guard let projectTitle, operation == nil else { return }
        if let projectURL, !saveAs {
            do { try saveProject(to: projectURL) } catch { finish(error) }
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.rallyProject]
        panel.canCreateDirectories = true
        panel.begin(suggesting: projectTitle + ".rallyproject") { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                guard let self else { return }
                do { try self.saveProject(to: url) } catch { self.finish(error) }
            }
        }
    }

    func chooseReviewedCopy() {
        guard showingEditor, operation == nil else { return }
        pausePlayback()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.rallyProject]
        panel.message = "从同一项目的副本补入本局已确认的发球、得分和无发球片段。保留已有记分和剪点，可撤销。"
        panel.prompt = "补入本局"
        let game = reviewGame.id
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                guard let self, self.reviewGame.id == game else { return }
                do { try self.fillFromReviewedCopy(url) }
                catch { self.finish(error) }
            }
        }
    }

    func fillFromReviewedCopy(_ file: URL) throws {
        guard showingEditor, operation == nil else { return }
        let copy = try readProject(at: file)
        let board = copy.edit.scoreboard
        let game = reviewGame
        guard let libraryID, libraryID == copy.libraryID, copy.isValid(duration: duration),
              source?.standardizedFileURL == copy.source.standardizedFileURL,
              let mark = board.games.first(where: { $0.id == game.id }),
              board.kind == scoreboard.kind, board.format == scoreboard.format,
              [MatchSide.left, .right].allSatisfy({
                  board.name($0) == scoreboard.name($0) &&
                  board.lineupName($0, in: mark) == scoreboard.lineupName($0, in: game)
              }) else {
            status = "副本与当前项目、分局或选手不匹配，未补入。"
            return
        }
        let matches = Dictionary(uniqueKeysWithValues: copy.edit.rallies
            .filter { board.gameID(at: $0.pointTime) == game.id }.map { ($0.id, $0) })
        var clips = rallies
        var updated = scoreboard
        var serves = 0, skips = 0
        for i in clips.indices where scoreboard.gameID(at: clips[i].pointTime) == game.id {
            guard let other = matches[clips[i].id] else { continue }
            updated.fillReviewedPoint(for: &clips[i], from: other, board: board)
            if clips[i].serverOverride != rallies[i].serverOverride { serves += 1 }
            if updated.isNoServeSegment(clips[i]) && !scoreboard.isNoServeSegment(clips[i]) { skips += 1 }
        }
        let points = updated.awards.count - scoreboard.awards.count
        guard serves + points + skips > 0 else {
            status = "本局没有可补入的新记录。已有记分和剪点已保留。"
            return
        }
        recordEdit {
            rallies = clips
            scoreboard = updated
        }
        status = "本局补入发球 \(serves) 条、得分 \(points) 条、无发球 \(skips) 段。⌘Z 可撤销。"
    }

    func chooseProjectToOpen() {
        guard operation == nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.rallyProject]
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in self?.openProject(url) }
        }
    }

    func openProject(_ file: URL, recovering: Bool = false) {
        guard operation == nil else { return }
        do {
            let path = file.resolvingSymlinksInPath()
            let project = try readProject(at: file)
            let isHistory = recovering || path.deletingLastPathComponent().path == historyFolder.path
            let destination = isHistory ? project.savedFile : file
            let history = historyURL(source: project.source, saved: destination, id: project.libraryID)
            let files = Set([path, history, destination].compactMap { $0?.resolvingSymlinksInPath() })
            if let other = owner(of: files) {
                other.continueEditing()
                other.projectWindow?.makeKeyAndOrderFront(nil)
                return
            }
            if let currentProjectHistoryID, files.contains(currentProjectHistoryID.resolvingSymlinksInPath()) {
                continueEditing()
                return
            }
            let source = try project.locateSource()
            pendingFiles = files
            importVideo(source, project: project, file: destination)
        } catch { finish(error) }
    }

    func resumeLastProject() {
        guard !attemptedRecovery else { return }
        attemptedRecovery = true
        guard source == nil, operation == nil, FileManager.default.fileExists(atPath: recoveryURL.path) else { return }
        openProject(recoveryURL, recovering: true)
    }

    func scheduleRecovery() {
        guard !closed, source != nil, autosaveTask == nil else { return }
        autosaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.autosaveTask = nil
            self.saveRecovery()
        }
    }

    func saveRecovery() {
        guard !closed, source != nil, operation != "读取录像" else { return }
        do {
            let data = try projectSnapshot(savedFile: projectURL).encoded()
            guard data != lastSavedProject else { return }
            let recovery = recoveryURL
            try FileManager.default.createDirectory(at: recovery.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard let source else { return }
            let file = historyURL(source: source, saved: projectURL, id: libraryID)
            try FileManager.default.createDirectory(at: historyFolder, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            if writesLastProject { try data.write(to: recovery, options: .atomic) }
            if let projectURL { try data.write(to: projectURL, options: .atomic) }
            lastSavedProject = data
        } catch {
            if status != "自动保存失败。可以用「保存项目…」另存一份。" {
                status = "自动保存失败。可以用「保存项目…」另存一份。"
            }
        }
    }

    private var editSnapshot: EditSnapshot {
        EditSnapshot(rallies: rallies, inactiveRallies: inactiveRallies.isEmpty ? nil : inactiveRallies,
                     rejectedRallies: rejectedRallies, lastAnalysisUsedVideo: lastAnalysisUsedVideo,
                     checkedOpeningRanges: checkedOpeningRanges.isEmpty ? nil : checkedOpeningRanges,
                     selectedID: selectedID, ranges: analysisRanges,
                     rangeStart: rangeStart, focusedRangeStart: focusedRangeStart, crop: crop,
                     scoreboard: scoreboard, pane: editorPane == .gameHighlights ? .rallies : editorPane, mode: clipMode,
                     supplementsScore: supplementsScore, matchReview: matchReview)
    }

    private func recordEdit(coverageOnly: Bool = false, _ edit: () -> Void) {
        let before = editSnapshot
        edit()
        if before.ranges != analysisRanges {
            scopeRalliesAndScores()
            timelineWindow = nil
            lastAnalysisUsedVideo = rallies.isEmpty ? nil : lastAnalysisUsedVideo
            matchReview = nil
            coverageCandidates = [:]
            checkedOpeningRanges = []
            coverageReviewReady = nil
            matchReviewFinished = nil
        }
        let after = editSnapshot
        guard before.rallies != after.rallies || before.inactiveRallies != after.inactiveRallies ||
                before.rejectedRallies != after.rejectedRallies || before.ranges != after.ranges ||
                before.lastAnalysisUsedVideo != after.lastAnalysisUsedVideo ||
                before.checkedOpeningRanges != after.checkedOpeningRanges ||
                before.rangeStart != after.rangeStart || before.crop != after.crop ||
                before.scoreboard != after.scoreboard ||
                before.mode != after.mode || before.supplementsScore != after.supplementsScore ||
                before.matchReview != after.matchReview else { return }
        undoStack.append(before)
        if (!coverageOnly && before.scoreboard != after.scoreboard) || before.ranges != after.ranges ||
            (before.rallies != after.rallies && rallies.contains(where: scoreboard.isServiceLet)) {
            rebuildEvents()
        }
        if undoStack.count > 60 { undoStack.removeFirst() }
        redoStack.removeAll()
        if showingEditor, before.scoreboard.games.map(\.framing) != after.scoreboard.games.map(\.framing) ||
            before.rallies.filter({ $0.framing != nil }) != after.rallies.filter({ $0.framing != nil }) {
            updatePlaybackCrop()
        }
    }

    private func restore(_ edit: EditSnapshot) {
        pausePlayback()
        if !playerNameDrafts.isEmpty { playerNameDrafts = [:] }
        let refresh = crop != edit.crop || scoreboard.turns != edit.scoreboard.turns || scoreboard.leveling != edit.scoreboard.leveling ||
            scoreboard.gameStarts != edit.scoreboard.gameStarts ||
            scoreboard.games.map(\.framing) != edit.scoreboard.games.map(\.framing) ||
            rallies.filter { $0.framing != nil } != edit.rallies.filter { $0.framing != nil }
        if analysisRanges != edit.ranges { timelineWindow = nil; coverageCandidates = [:] }
        rallies = edit.rallies
        inactiveRallies = edit.inactiveRallies ?? []
        rejectedRallies = edit.rejectedRallies ?? []
        lastAnalysisUsedVideo = edit.lastAnalysisUsedVideo
        matchReview = edit.matchReview
        checkedOpeningRanges = edit.checkedOpeningRanges ?? []
        selectedID = edit.selectedID
        analysisRanges = edit.ranges
        rangeStart = edit.rangeStart
        focusedRangeStart = edit.focusedRangeStart
        crop = edit.crop
        scoreboard = edit.scoreboard
        scopeRalliesAndScores()
        if rallies.count != edit.rallies.count { matchReview = nil }
        if refresh { updatePlaybackCrop() }
        scoreboard.onlyConfirmedPoints = true
        if let selection {
            reviewGameStart = scoreboard.gameID(at: selection.pointTime)
        } else if !scoreboard.games.contains(where: { $0.id == reviewGameStart }) {
            reviewGameStart = 0
        }
        editorPane = edit.pane == .scoreboard ? .rallies : edit.pane
        clipMode = edit.mode
        supplementsScore = edit.supplementsScore
        rebuildEvents()
    }

    func needsRallyConfirmation(_ clip: Rally) -> Bool {
        guard (useVideoForRallies || clip.motionEnd != nil), !scoreboard.isNoServeSegment(clip),
              clip.isAutomatic, !clip.isBoundaryConfirmed, !clip.visualVerified else { return false }
        if clip.reconstruction?.joinedAt != nil { return true }
        // Older projects already carry the verified repair, even if they saved a review flag.
        if clip.reconstruction?.serviceStartRepair != nil { return !hasVerifiedServiceStart(clip) }
        let suspect = clip.reconstruction?.requiresReview == true || clip.softAudioRecovery == true ||
            (clip.motionEnd == nil && clip.impulseCount <= 2)
        return suspect && observedPlay(for: clip) == nil
    }

    func observedPlay(for clip: Rally) -> RallyReconstruction.ObservedPlay? {
        guard !clip.excludedAsDuplicate, !scoreboard.isNonPoint(clip), let scan = currentScan,
              let flights = scan.endingFlights, !flights.isEmpty else { return nil }
        return RallyReconstruction.observedPlay(in: clip, events: scan.events, flights: flights,
                                                decisions: scan.decisions)
    }

    func hasVerifiedServiceStart(_ clip: Rally) -> Bool {
        clip.verifiedServiceStart(currentScan?.decisions ?? [:]) != nil
    }

    func canExportRally(_ clip: Rally) -> Bool {
        includesRally(clip) && !clip.excludedAsDuplicate && !needsRallyConfirmation(clip)
    }

    func exportClips(ids: Set<UUID>?) -> [Rally] {
        rallies.compactMap { clip in
            guard ids?.contains(clip.id) ?? clip.included, canExportRally(clip) else { return nil }
            var chosen = clip
            chosen.included = true
            return chosen
        }
    }

    var hasPlayableHighlights: Bool {
        rallies.contains { eligibleForAutoplay($0, mode: .highlights) }
    }

    func isHighlight(_ clip: Rally, in scope: HighlightScope) -> Bool {
        eligibleForAutoplay(clip, mode: scope == .all ? .highlights : .exceptional)
    }

    // Start with the same ordered set as playback. Only the exported copies
    // receive an inclusion flag, even when every original is unchecked.
    func highlightExport(_ scope: HighlightScope, ids picks: Set<UUID>? = nil) -> (clips: [Rally], skipped: Int) {
        let ids = Set(rallies.lazy.filter {
            (picks?.contains($0.id) ?? true) && self.isHighlight($0, in: scope)
        }.map(\.id))
        let clips = exportClips(ids: ids)
        return (clips, ids.count - clips.count)
    }

    var canExportSourceRanges: Bool {
        showingEditor && playbackReady && operation == nil && rangeStart == nil && !analysisRanges.isEmpty
    }

    func gameExportClips(_ id: Double) -> [Rally] {
        guard let mark = selectedGames.first(where: { $0.id == id }) else { return [] }
        let span = gameRange(mark)
        return rallies(in: mark).compactMap { clip in
            guard canExportRally(clip), !scoreboard.isNoServeSegment(clip) else { return nil }
            var copy = clip
            copy.start = max(span.start, clip.start)
            copy.end = min(span.end, clip.end)
            copy.included = true
            return copy.end > copy.start ? copy : nil
        }
    }

    func requestGameExport(_ id: Double, analysis: Bool) {
        requestExport(.share(scoreboard: true, analysis: analysis, game: id))
    }

    func requestExport(_ mode: ExportMode, ids: Set<UUID>? = nil) {
        if mode == .sourceRanges {
            guard canExportSourceRanges else { return }
            let clips = analysisRanges.map { Rally(start: $0.start, end: $0.end, score: 0, impulseCount: 0) }
            chooseExportDestination(mode, selection: clips)
            return
        }
        guard showingEditor, operation == nil else { return }
        let selection: [Rally]
        var notes: [String] = []
        if case .highlights(let scope, _, _) = mode {
            let result = highlightExport(scope, ids: ids)
            selection = result.clips
            if result.skipped > 0 {
                notes.append("有 \(result.skipped) 个精彩球需先核对剪点，继续将只导出其余 \(selection.count) 球")
            }
            guard !selection.isEmpty else {
                errorMessage = result.skipped > 0 ? "精彩球剪点待核对，请先确认后再导出。" : "没有符合星级的精彩球。"
                return
            }
            pausePlayback()
        } else {
            selection = mode.gameID.map(gameExportClips) ?? exportClips(ids: ids)
        }
        guard !selection.isEmpty else {
            if mode.gameID != nil { errorMessage = "本" + scoreboard.unit + "没有可导出的回合，请先核对剪点。" }
            return
        }
        if mode != .original, let notice = exportReviewNotice(for: selection) { notes.append(notice) }
        if !notes.isEmpty {
            pendingExportReview = ScoreExportReview(mode: mode, clips: selection, notice: notes.joined(separator: "。"))
        } else {
            chooseExportDestination(mode, selection: selection)
        }
    }

    var canCropSelectedClip: Bool {
        selection.map(canCropClip) == true
    }

    func cropSelectedClip() {
        if let selection { cropClip(from: selection) }
    }

    func canCropClip(_ rally: Rally) -> Bool {
        showingEditor && playbackReady && operation == nil && clipExportDraft == nil &&
            !rally.excludedAsDuplicate && includesRally(rally)
    }

    func cropClip(from rally: Rally) {
        guard let draft = rallyClipDraft(for: rally) else { return }
        pausePlayback()
        clipExportDraft = draft
    }

    func rallyClipDraft(for rally: Rally) -> ClipCropDraft? {
        guard canCropClip(rally), let source else { return nil }
        return ClipCropDraft(id: rally.id, source: source, turns: scoreboard.turns,
                             range: AnalysisRange(start: rally.start, end: rally.end),
                             crop: crop.framed(rally.framing ?? scoreboard.gameFraming(for: rally), preserving: leveledSourceScore), leveling: scoreboard.leveling,
                             clipSpeed: rally.speed)
    }

    func timelineClipDraft(for range: AnalysisRange) -> ClipCropDraft? {
        guard canUseTimelineRange(range), let source else { return nil }
        return ClipCropDraft(id: UUID(), source: source, turns: scoreboard.turns, range: range,
                             crop: crop.framed(scoreboard.gameFraming(from: range.start, to: range.end), preserving: leveledSourceScore),
                             leveling: scoreboard.leveling)
    }

    func cropTimelineClip(_ range: AnalysisRange) {
        guard let draft = timelineClipDraft(for: range), clipExportDraft == nil else { return }
        pausePlayback()
        clipExportDraft = draft
    }

    func exportFocusedRange() {
        guard page == .selectRanges, canDragRange, playbackReady,
              let range = focusedAnalysisRange, let source else { return }
        let clip = ClipCropDraft(id: UUID(), source: source, turns: scoreboard.turns,
                                 range: range, crop: .full, leveling: scoreboard.leveling)
        saveCroppedClip(clip, as: .mp4)
    }

    func saveCroppedClip(_ clip: ClipCropDraft, as format: CroppedClipFormat, reopenOnCancel: Bool = false) {
        guard source == clip.source, operation == nil, containsSourceRange(clip.range),
              FrameCrop.valid(clip.crop.rect) else { return }
        pausePlayback()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format == .gif ? .gif : .mpeg4Movie]
        let title = projectTitle ?? clip.source.deletingPathExtension().lastPathComponent
        let start = filenameTime(navigationOffset(at: clip.range.start))
        let end = filenameTime(navigationOffset(at: clip.range.end))
        let filename = "\(title)-片段-\(start)至\(end).\(format.rawValue.lowercased())"
        panel.prompt = "保存 " + format.rawValue
        let projectID = currentProjectHistoryID
        panel.canCreateDirectories = true
        panel.begin(suggesting: filename) { [weak self] response in
            Task { @MainActor in
                guard let self, self.currentProjectHistoryID == projectID else { return }
                if response == .OK, let destination = panel.url {
                    self.exportCroppedClip(clip, as: format, to: destination)
                } else if reopenOnCancel, self.clipExportDraft == nil {
                    self.clipExportDraft = clip
                }
            }
        }
    }

    private func filenameTime(_ seconds: Double) -> String {
        let tenths = Int((max(0, seconds) * 10).rounded())
        if tenths >= 36_000 {
            return String(format: "%02d-%02d-%02d.%d", tenths / 36_000, tenths / 600 % 60, tenths / 10 % 60, tenths % 10)
        }
        return String(format: "%02d-%02d.%d", tenths / 600, tenths / 10 % 60, tenths % 10)
    }

    func dismissScoreExport() { pendingExportReview = nil }

    func reviewScoresBeforeExport(_ review: ScoreExportReview? = nil) {
        let clips = review?.clips ?? pendingExportReview?.clips ?? []
        dismissScoreExport()
        editorPane = .rallies
        let ids = Set(clips.map(\.id))
        if clipMode == .allRallies, let (game, gap) = selectedGames.lazy.compactMap({ game -> (GameMark, AnalysisRange)? in
            let gameClips = self.rallies(in: game).filter { self.canExportRally($0) }
            guard !gameClips.isEmpty, gameClips.allSatisfy({ ids.contains($0.id) }),
                  let gap = self.openingCoverageGap(for: game) ??
                    self.audit(for: game).gaps.first(where: { $0.duration >= 24 }) else { return nil }
            return (game, gap)
        }).first {
            previewCoverageGap(gap, in: game)
            return
        }
        if let first = clips.first(where: {
            let step = reviewStep(for: $0)
            return step != .complete && step != .nonPoint
        }) { select(first) }
    }

    func confirmScoreExport(_ review: ScoreExportReview) {
        dismissScoreExport()
        chooseExportDestination(review.mode, selection: review.clips)
    }

    private func chooseExportDestination(_ exportMode: ExportMode, selection: [Rally], preserveOrder: Bool = false) {
        guard let source, operation == nil, !selection.isEmpty else { return }
        if exportMode == .separate {
            chooseSeparateExportFolder(selection)
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = exportMode == .original ? [.quickTimeMovie] : [.mpeg4Movie]
        let suffix = exportMode == .sourceRanges ? "\(selection.count)段" :
            (selection.count == 1 ? "回合" : "\(selection.count)个回合")
        let title = projectTitle ?? source.deletingPathExtension().lastPathComponent
        let format: String
        let shareScoreboard: Bool?
        switch exportMode {
        case .original: format = "-原画.mov"; shareScoreboard = nil
        case .highQualityBoard: format = "-高清记分牌.mp4"; shareScoreboard = nil
        case .analysisVideo: format = "-赛后分析.mp4"; shareScoreboard = nil
        case .sourceRanges: format = "-原片选段.mp4"; shareScoreboard = false
        case let .highlights(scope, board, analysis):
            format = "-" + scope.rawValue + (analysis ? "-含分析片尾.mp4" : ".mp4")
            shareScoreboard = board
        case let .share(board, analysis, _):
            format = analysis ? "-赛后分析.mp4" : "-高清分享.mp4"
            shareScoreboard = board
        default: format = ".mp4"; shareScoreboard = nil
        }
        let gameLabel = exportMode.gameID.flatMap { id in
            selectedGames.firstIndex { $0.id == id }.map { "第\($0 + 1)\(scoreboard.unit)-" }
        } ?? ""
        let filename = preserveOrder ? "\(title)-得失分集锦.mp4" : "\(title)-\(gameLabel)\(suffix)\(format)"
        let projectID = currentProjectHistoryID
        panel.canCreateDirectories = true
        panel.begin(suggesting: filename) { [weak self] response in
            guard response == .OK, let destination = panel.url else { return }
            Task { @MainActor in
                guard self?.currentProjectHistoryID == projectID else { return }
                self?.export(selection, to: destination, separate: false, original: exportMode == .original,
                             highQualityBoard: exportMode == .highQualityBoard || exportMode == .analysisVideo,
                             analysis: exportMode.includesAnalysis, preserveOrder: preserveOrder,
                             shareScoreboard: shareScoreboard, game: exportMode.gameID,
                             branded: (shareScoreboard != nil && exportMode != .sourceRanges) || exportMode == .analysisVideo)
            }
        }
    }

    private func exportCroppedClip(_ clip: ClipCropDraft, as format: CroppedClipFormat, to destination: URL) {
        guard let source, source == clip.source, operation == nil, containsSourceRange(clip.range) else { return }
        guard destination.standardizedFileURL.resolvingSymlinksInPath() !=
                source.standardizedFileURL.resolvingSymlinksInPath() else {
            errorMessage = "请选择其他文件名，避免覆盖原录像。"
            return
        }
        pausePlayback()
        operation = "导出 " + format.rawValue
        progress = 0
        status = ""
        exportedFile = nil
        job = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let progress: @Sendable (Double) async -> Void = { [weak self] fraction in
                    await self?.setProgress(fraction)
                }
                switch format {
                case .gif:
                    try await ClipExporter.exportGIF(clip.range, source: source, to: destination, crop: clip.crop,
                                                     turns: clip.turns, leveling: clip.leveling, caption: clip.caption,
                                                     speed: clip.clipSpeed, progress: progress)
                case .mp4:
                    try await ClipExporter.exportCroppedMP4(clip.range, source: source, to: destination, crop: clip.crop,
                                                            turns: clip.turns, leveling: clip.leveling, caption: clip.caption,
                                                            speed: clip.clipSpeed, progress: progress)
                }
                await self?.finishExport(destination)
            } catch { await self?.endOperation(error) }
        }
    }

    private func chooseSeparateExportFolder(_ selection: [Rally]) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "导出到此文件夹"
        panel.message = "将在所选位置新建文件夹，按录像顺序保存 \(selection.count) 个 MP4 文件，每个回合一个。"
        let projectID = currentProjectHistoryID
        panel.begin { [weak self] response in
            guard response == .OK, let destination = panel.url else { return }
            Task { @MainActor in
                guard self?.currentProjectHistoryID == projectID else { return }
                self?.export(selection, to: destination, separate: true)
            }
        }
    }

    private func export(_ selection: [Rally], to destination: URL, separate: Bool, original: Bool = false,
                        highQualityBoard: Bool = false, analysis: Bool = false, preserveOrder: Bool = false,
                        shareScoreboard: Bool? = nil, game: Double? = nil, branded: Bool = false) {
        let selection = selection.filter(includesRally)
        guard let source, operation == nil, !selection.isEmpty else { return }
        guard destination.standardizedFileURL.resolvingSymlinksInPath() !=
                source.standardizedFileURL.resolvingSymlinksInPath() else {
            errorMessage = "请选择其他文件名，避免覆盖原录像。"
            return
        }
        let board = scoreboard
        if let game, !selectedGames.contains(where: { $0.id == game }) { return }
        let logo = branded && (UserDefaults.standard.object(forKey: "shareStudioLogo") as? Bool ?? true)
        let cards = analysis ? exportReport(game: game).videoCards(board: board, studioLogo: logo) : []
        if analysis && cards.isEmpty { errorMessage = "生成分析片尾失败"; return }
        let turns = board.serviceSpans(for: rallies)
        let crop = crop
        player.pause()
        operation = analysis ? "导出视频与分析片尾" : highQualityBoard ? "导出高清记分牌" :
            original ? "导出原画 MOV" : (separate ? "逐回合导出" : "导出 MP4")
        progress = 0
        status = ""
        exportedFile = nil
        job = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let progress: @Sendable (Double) async -> Void = {
                    [weak self] fraction in await self?.setProgress(fraction)
                }
                let result: URL
                if separate {
                    result = try await ClipExporter.exportSeparate(
                        selection, source: source, to: destination, scoreboard: board, crop: crop, service: turns, progress: progress
                    )
                } else {
                    try await ClipExporter.export(
                        selection, source: source, to: destination, scoreboard: board, crop: crop, service: turns,
                        original: original, highQualityBoard: highQualityBoard, analysisCards: cards,
                        preserveOrder: preserveOrder, shareScoreboard: shareScoreboard, studioLogo: logo, progress: progress
                    )
                    result = destination
                }
                await self?.finishExport(result)
            } catch {
                await self?.endOperation(error)
            }
        }
    }

    func cancel() { job?.cancel() }

    func pausePlayback() {
        player.pause()
        if player.currentItem?.forwardPlaybackEndTime.isValid == true { player.currentItem?.forwardPlaybackEndTime = .invalid }
        continuingThroughRanges = false
        previewEnd = nil
        if previewingGap != nil { previewingGap = nil }
        if pausedGap != nil { pausedGap = nil }
        previewRallyID = nil
        previewRequest = nil
        remainingPreviewRallies = []
        if !listPreviewIDs.isEmpty { listPreviewIDs = [] }
        if isRallyPreviewPaused { isRallyPreviewPaused = false }
        if isPreviewingRallies { isPreviewingRallies = false }
        if isAutoplaying { isAutoplaying = false }
    }

    @discardableResult
    private func finishPreviewIfReached(_ clock: CMTime) -> Bool {
        guard !isRallyPreviewPaused, let end = previewEnd, clock.isNumeric, clock >= end else { return false }
        let seam = end + CMTime(value: 1, timescale: end.timescale)
        let next = isAutoplaying ? nextAutoplayRally(after: seam) : remainingPreviewRallies.popFirst()
        if let next {
            player.pause()
            previewEnd = nil
            player.currentItem?.forwardPlaybackEndTime = .invalid
            if isPreviewingRallies {
                beginRallyPreview(next, from: isAutoplaying ? max(next.start, seam.seconds) : nil)
            } else {
                // Draft playback must not select a row and dismiss the editing controls.
                previewRallyID = next.id
                beginPreview(from: next.start, to: rallyPreviewEnd(next))
            }
        } else if usesSelectionClock, continuingThroughRanges,
                  let next = analysisRanges.first(where: { time($0.start) >= end }) {
            playPreview(from: next.start, to: next.end, continueRanges: true)
        } else {
            // Keep the controls mounted at the out point. Watching alone does
            // not confirm a gap, and replay still starts at its original in point.
            let completedGap = previewingGap
            pausePlayback()
            position = boundedSourceTime(end.seconds)
            if let completedGap { pausedGap = completedGap }
            player.seek(to: end, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        return true
    }

    private func updatePlayhead(_ clock: CMTime) {
        let seconds = clock.seconds
        guard source != nil, seconds.isFinite else { return }
        if finishPreviewIfReached(clock) { return }
        // AVPlayer returns the quantized seek time. The exact same tick can
        // be a few microseconds before the stored cut and hide the score controls.
        if let clip = selection, clock == time(clip.start) {
            position = boundedSourceTime(clip.start)
        } else {
            position = boundedSourceTime(seconds)
        }
        if player.rate > 0, previewRequest == nil, (previewEnd == nil || continuingThroughRanges),
           showingEditor, editorPane != .scope,
           let clip = rally(at: position), clip.id != selectedID {
            selectedID = clip.id
            reviewGameStart = scoreboard.gameID(at: clip.pointTime)
        }
    }

    private func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 60_000)
    }

    private func setProgress(_ fraction: Double) { progress = fraction }

    private func finishExport(_ destination: URL) {
        exportedFile = destination
        status = "已导出 \(destination.lastPathComponent)"
        endOperation()
    }

    private func finish(_ error: Error) {
        if error is CancellationError || Task.isCancelled {
            status = "操作已取消。"
        } else {
            errorMessage = error.localizedDescription
        }
    }

    private func endOperation(_ error: Error? = nil) {
        if let error { finish(error) }
        operation = nil
        job = nil
    }
}

private final class PlayerTimeObservation {
    let player: AVPlayer
    let token: Any

    init(player: AVPlayer, token: Any) {
        self.player = player
        self.token = token
    }

    deinit { player.removeTimeObserver(token) }
}
// The queue is rebuilt after each decision. Splits and recovered rallies
// receive new IDs, and skipped items stay skipped only for this pass.
struct GuidedReview {
    enum Step: Identifiable, Equatable {
        case coverage(CoverageFinding)
        case score(UUID, whole: Bool)
        case reason(UUID)

        var rallyID: UUID? {
            switch self {
            case .coverage(let finding): finding.rally
            case .score(let id, _), .reason(let id): id
            }
        }

        var id: String {
            switch self {
            case .coverage(let finding): "gap-" + finding.id
            case .score(let id, _): "point-" + id.uuidString
            case .reason(let id): "reason-" + id.uuidString
            }
        }
    }

    let game: Double
    let reasonsOnly: Bool
    var skipped: Set<String> = []
    var steps: [Step] = []
    var current: Step? { steps.first }

    func updated(with pending: [Step], skipping: Bool) -> Self {
        var next = self
        if skipping, let current { next.skipped.insert(current.id) }
        next.skipped.formIntersection(pending.map(\.id))
        next.steps = pending.filter { !next.skipped.contains($0.id) }
        return next
    }
}

extension StudioModel {
    func guidedSteps(in game: GameMark, reasonsOnly: Bool = false) -> [GuidedReview.Step] {
        let spans = selectedSpans(for: game)
        if reasonsOnly {
            return rallies(in: game).compactMap { clip in
                guard !clip.excludedAsDuplicate, reviewStep(for: clip) == .lossStage,
                      let award = scoreboard.award(for: clip),
                      award.strokeReviews?[pointReasonPlayer(for: award).rawValue] == nil,
                      spans.contains(where: { $0.start <= clip.start && clip.end <= $0.end }) else { return nil }
                return .reason(clip.id)
            }
        }
        let candidates = quickPoints(in: game)
        let eligible = Set(candidates.map(\.id))
        var items: [(time: Double, step: GuidedReview.Step)] = []
        var structural: Set<UUID> = []
        var whole: Set<UUID> = []
        for finding in coverageFindings(for: game, audit: audit(for: game)) {
            if let id = finding.rally {
                guard eligible.contains(id), let clip = candidates.first(where: { $0.id == id }),
                      canRepairCoverage(clip) else { continue }
                if finding.kind == .preparation || finding.kind == .uncertainRally {
                    whole.insert(id)
                    continue
                }
                guard structural.insert(id).inserted else { continue }
            } else {
                guard spans.contains(where: { $0.start <= finding.range.start && finding.range.end <= $0.end }),
                      !scoreboard.hasManualPoint(from: finding.range.start, to: finding.range.end) else { continue }
            }
            items.append((finding.range.start, .coverage(finding)))
        }
        let turns = scoreboard.serviceTurns(in: rallies(in: game))
        for clip in candidates where !structural.contains(clip.id) {
            let full = whole.contains(clip.id) || needsRallyConfirmation(clip) ||
                clip.reviewSuggestion?.restart != nil || hasConflictingWinnerSuggestion(for: clip) ||
                turns[clip.id]?.conflictsWithOpeningOrder == true
            items.append((clip.start, .score(clip.id, whole: full)))
        }
        return items.sorted { $0.time < $1.time }.map(\.step)
    }

    // The reason-only pass cannot create an award or replace an existing entry.
    func supplyMissingReason(for clip: Rally, winner: MatchSide, reason: StrokeReview) -> Bool {
        guard operation == nil, selection == clip, clipMode == .allRallies,
              guidedSteps(in: reviewGame, reasonsOnly: true).contains(.reason(clip.id)),
              let award = scoreboard.award(for: clip), award.winner == winner else { return false }
        let player = pointReasonPlayer(for: award)
        let won = player == winner
        guard ReviewStroke.stages(won: won).contains(reason.stroke), reason.complete(won: won) else { return false }
        recordEdit { scoreboard.setStrokeReview(reason, for: clip.id, player: player) }
        return true
    }
}

// A draft picks the scoring side. A reason is saved in one action, with or
// without a hand, and never needs an intermediate selection on the project.
struct PicturePointDraft: Equatable {
    let clipID: UUID
    let winner: MatchSide
    let player: MatchSide

    var won: Bool { player == winner }
}

// A rally contributes at most once to each player's reason. Count the
// stage + scene, never the hand, project filename, or the side on screen.
struct ReasonFrequency {
    struct Sample {
        let ids: Set<UUID>
        let choices: [(id: UUID, won: Bool, reason: StrokeReview)]

        init(board: Scoreboard, clips: [Rally]) {
            ids = Set(clips.map(\.id))
            let eligible = Set(clips.filter { !$0.excludedAsDuplicate && !board.isNonPoint($0) }.map(\.id))
            var records: [(UUID, Bool, StrokeReview)] = []
            for point in board.awards where !point.automatic && eligible.contains(point.id) {
                guard let reviews = point.strokeReviews else { continue }
                for (key, entry) in reviews {
                    guard let player = MatchSide(rawValue: key), player != point.inferredReasonPlayer,
                          entry.stroke != .unclear, entry.mainScenario != "只记拍次" else { continue }
                    let won = point.winner == player
                    let reason = StrokeReview(stroke: entry.stroke, scenario: entry.mainScenario)
                    if reason.complete(won: won) { records.append((point.id, won, reason)) }
                }
            }
            choices = records
        }
    }

    private let wins: [StrokeReview]
    private let losses: [StrokeReview]

    init(samples: [Sample]) {
        var seen = Set<UUID>()
        var counts: [Bool: [StrokeReview: Int]] = [:]
        for sample in samples {
            for item in sample.choices where !seen.contains(item.id) {
                counts[item.won, default: [:]][item.reason, default: 0] += 1
            }
            seen.formUnion(sample.ids)
        }
        func top(_ won: Bool) -> [StrokeReview] {
            guard let scores = counts[won] else { return [] }
            // Stable catalogue order breaks ties without shuffling on each render.
            return ReasonPins.catalog(won: won).filter { scores[$0] != nil }
                .sorted { scores[$0, default: 0] > scores[$1, default: 0] }
        }
        wins = top(true)
        losses = top(false)
    }

    func ranked(won: Bool) -> [StrokeReview] { won ? wins : losses }
}

// The slots are user preferences, never project or score data. Keep separate
// layouts for each column and perspective (both can describe the losing side).
struct ReasonPins {
    private var slots: [String: [Int: StrokeReview]] = [:]

    init(data: Data) {
        let decoder = JSONDecoder()
        if let saved = try? decoder.decode([String: [Int: StrokeReview]].self, from: data) {
            slots = saved
        } else if let legacy = try? decoder.decode([String: [StrokeReview]].self, from: data) {
            // Earlier versions saved all four slots after a single customization.
            for side in [MatchSide.left, .right] {
                for won in [true, false] {
                    let k = key(won, side)
                    guard let items = legacy[k], items.count == 4 else { continue }
                    let defaults = Self.defaults(won: won)
                    for i in items.indices where items[i] != defaults[i] {
                        slots[k, default: [:]][i] = items[i]
                    }
                }
            }
        }
    }

    var data: Data { (try? JSONEncoder().encode(slots)) ?? Data() }

    private func key(_ won: Bool, _ side: MatchSide) -> String {
        side.rawValue + (won ? ".won" : ".lost")
    }

    static func catalog(won: Bool) -> [StrokeReview] {
        ReviewStroke.stages(won: won).flatMap { stroke -> [StrokeReview] in
            let options = stroke.selectableScenarios(won: won)
            if options.isEmpty { return [StrokeReview(stroke: stroke)] }
            return options.map { StrokeReview(stroke: stroke, scenario: $0) }
        }
    }

    private static func defaults(won: Bool) -> [StrokeReview] {
        return won ? [
            StrokeReview(stroke: .serve, scenario: "对方接发出界"),
            StrokeReview(stroke: .serve, scenario: "对方接发下网"),
            StrokeReview(stroke: .third, scenario: "拉球得分"),
            StrokeReview(stroke: .receive, scenario: "对方第三板抢攻失误")
        ] : [
            StrokeReview(stroke: .receive, scenario: "接发出界"),
            StrokeReview(stroke: .receive, scenario: "接发下网"),
            StrokeReview(stroke: .third, scenario: "搓球失误"),
            StrokeReview(stroke: .third, scenario: "拉球失误")
        ]
    }

    func entries(won: Bool, side: MatchSide, ranked: [StrokeReview] = []) -> [StrokeReview] {
        let fixed = slots[key(won, side)] ?? [:]
        let defaults = Self.defaults(won: won)
        var used = Set(fixed.values)
        var available = (ranked + defaults).filter { used.insert($0).inserted }.makeIterator()
        return defaults.indices.map { fixed[$0] ?? available.next() ?? defaults[$0] }
    }

    // Row shortcuts use the same pins as the score pad. Never offer a change
    // that would discard a hand already recorded on this side of the point.
    func rowChoices(won: Bool, side: MatchSide, ranked: [StrokeReview], current: StrokeReview?) -> [StrokeReview] {
        let hand = current?.recordedPosition
        let preferred = entries(won: won, side: side, ranked: ranked)
        var choices: [StrokeReview] = []
        // Keep the first screen in pad order, then let the user scroll through
        // the remaining ranked and less frequently used reasons.
        var seen = Set<StrokeReview>()
        for entry in preferred + ranked + Self.defaults(won: won) + Self.catalog(won: won) {
            let candidate = StrokeReview(stroke: entry.stroke, scenario: entry.mainScenario).atPosition(hand)
            guard candidate.stroke != .unclear, candidate.mainScenario != "只记拍次",
                  candidate.complete(won: won), candidate.recordedPosition == hand,
                  candidate.stroke != current?.stroke || candidate.mainScenario != current?.mainScenario,
                  seen.insert(candidate).inserted else { continue }
            choices.append(candidate)
        }
        return choices
    }

    func isFixed(_ index: Int, won: Bool, side: MatchSide) -> Bool {
        slots[key(won, side)]?[index] != nil
    }

    mutating func unpin(_ index: Int, won: Bool, side: MatchSide) {
        slots[key(won, side)]?[index] = nil
    }

    mutating func replace(_ index: Int, with entry: StrokeReview, won: Bool, side: MatchSide,
                          ranked: [StrokeReview] = []) {
        let list = entries(won: won, side: side, ranked: ranked)
        guard list.indices.contains(index), Self.catalog(won: won).contains(entry) else { return }
        let k = key(won, side)
        if let other = list.firstIndex(of: entry), other != index, isFixed(other, won: won, side: side) {
            slots[k]?[other] = list[index]
        }
        slots[k, default: [:]][index] = entry
    }
}

extension StudioModel {
    // Seeking the source does not always change the selected row. Never
    // attribute the picture at the playhead to a stale selection.
    var pictureRally: Rally? {
        if let clip = selection, !clip.excludedAsDuplicate,
           clip.start <= position, position < clip.end { return clip }
        return rallyUnderPlayhead
    }

    func isPadCandidate(_ clip: Rally) -> Bool {
        clipMode == .allRallies && operation == nil && !clip.excludedAsDuplicate &&
            !scoreboard.isConfirmed(clip) && !scoreboard.hasManualPoint(in: clip) &&
            scoreboard.gameID(at: clip.pointTime) == reviewGame.id &&
            selectedSpans(for: reviewGame).contains { $0.start <= clip.start && clip.end <= $0.end }
    }

    // A proposed point is only actionable for the live, selected cut. When
    // footage is disputed, the operator must choose a side explicitly.
    func padSuggestion(for clip: Rally) -> (winner: MatchSide, reason: StrokeReview?)? {
        guard selection == clip, isPadCandidate(clip), !needsRallyConfirmation(clip),
              clip.reconstruction?.joinedAt == nil, !hasUnresolvedReturn(clip),
              let winner = suggestedRallyWinner(clip) else { return nil }
        let turn = scoreboard.serviceTurns(in: rallies(in: reviewGame))[clip.id]
        guard turn?.conflictsWithOpeningOrder != true else { return nil }
        return (winner, suggestedPointReason(for: clip, winner: winner, turn: turn))
    }

    func canScrollTrim(_ clip: Rally) -> Bool {
        selection == clip && editorPane == .rallies && isPadCandidate(clip) &&
            !clip.keepsTimingOnAnalysis && scoreboard.award(for: clip) == nil
    }

    @discardableResult
    func scrollTrim(_ clip: Rally, start: Bool, frames: Int) -> Bool {
        guard frames != 0, canScrollTrim(clip) else { return false }
        let time = (start ? clip.start : clip.end) + Double(frames) * frameStep
        return editRallyBoundary(start: start, to: time, for: clip.id) != nil
    }
}
