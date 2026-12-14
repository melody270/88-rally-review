import CryptoKit
import Foundation

/// 仅在用户逐球点选选手时记录。保留当时的画面方向，后续改剪点或调整换边时不复用旧标签。
struct ScoreFeedback: Codable, Equatable, Sendable {
    let start: Double
    let end: Double
    let turns: Int
    let predicted: MatchSide?
    let reviewed: MatchSide

    init(clip: Rally, winner: MatchSide, board: Scoreboard, advice: ScoreAdvice) {
        start = clip.start
        end = clip.end
        turns = board.turns
        let swapped = board.swapsEnds(at: clip.start, score: board.score(at: clip.start))
        reviewed = swapped ? winner.opposite : winner
        predicted = advice.winner(for: clip, board: board).map { swapped ? $0.opposite : $0 }
    }

    static func confirmed(_ clip: Rally, board: Scoreboard) -> Self? {
        guard clip.isBoundaryConfirmed, clip.included, !clip.excludedAsDuplicate, !board.isNonPoint(clip),
              let point = board.award(for: clip), !point.automatic, point.fromSourceScore != true,
              let label = point.feedback, label.start == clip.start, label.end == clip.end,
              label.turns == board.turns else { return nil }
        let swapped = board.swapsEnds(at: clip.start, score: board.score(at: clip.start))
        return label.reviewed == (swapped ? point.winner.opposite : point.winner) ? label : nil
    }
}

struct ScoreSamples: Encodable, Sendable {
    struct Row: Encodable {
        let label: ScoreFeedback
        let observations: [BallSample]
        let events: [TimelineEvent.Key]
    }

    let schema = 1
    let sourceGroup: String
    let table: TableCorners
    let rows: [Row]

    // 对同一原片的副本使用同一个分组，不写入文件名、路径、球员姓名或媒体。
    static func group(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let size = try file.seekToEnd()
        var hash = SHA256()
        hash.update(data: Data(String(size).utf8))
        for offset in [0, size / 2, size - min(size, 65536)] {
            try file.seek(toOffset: offset)
            hash.update(data: try file.read(upToCount: 65536) ?? Data())
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    init(source: URL, table: TableCorners, labels: [ScoreFeedback], tracks: [[BallSample]], events: [TimelineEvent]) throws {
        sourceGroup = try Self.group(source)
        self.table = table
        let observed = events.filter { $0.status == .observed &&
            [.swing, .strike, .racketSound, .bounceSound, .crossing, .bounce].contains($0.kind) }
        rows = labels.map { label in
            let window = max(label.start, label.end - 5)...label.end
            return Row(label: label, observations: tracks.flatMap { $0.filter { window.contains($0.time) } },
                       events: observed.filter { window.contains($0.time) }.map(\.id))
        }
    }
}
