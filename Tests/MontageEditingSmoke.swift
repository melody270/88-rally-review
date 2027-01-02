import Foundation
import AVFoundation

@main
struct MontageEditingSmoke {
    static func main() throws {
        let source = UUID()
        let legacy = Data(#"{"id":"\#(source.uuidString)"}"#.utf8)
        let item = try JSONDecoder().decode(TechniqueMontageItem.self, from: legacy)
        let clip = ClipCropDraft(id: source, source: URL(fileURLWithPath: "/test.mov"), turns: 0,
                                 range: AnalysisRange(start: 10, end: 18), crop: .full,
                                 exportLimits: AnalysisRange(start: 8, end: 20))
        let candidate = TechniqueMontageCandidate(draft: clip, game: 3, number: 7, won: nil, technique: nil)
        precondition(candidate.draft(for: item) == clip)
        var copy = candidate.duplicate(item)
        precondition(copy.id != source && copy.originalID == source)
        copy.range = AnalysisRange(start: 11, end: 15)
        copy.speed = .double
        let replay = candidate.duplicate(copy, replay: true)
        let tail = candidate.draft(for: replay)
        precondition(tail.range == AnalysisRange(start: 12, end: 15) && tail.outputDuration == 6)
        precondition(tail.id != copy.id && replay.originalID == source)
        let pieces = candidate.split(copy, at: 13)!
        precondition(pieces.0.id == copy.id && pieces.1.id != copy.id)
        precondition(candidate.split(copy, at: 11.01) == nil)
        let shortReplay = candidate.duplicate(pieces.1, replay: true)
        precondition(candidate.draft(for: shortReplay).outputDuration == 4)
        let items = [item, replay, pieces.1, shortReplay, pieces.0]
        let restored = try JSONDecoder().decode([TechniqueMontageItem].self, from: JSONEncoder().encode(items))
        precondition(restored == items && Set(restored.map(\.id)).count == items.count)
        precondition(restored.map { candidate.draft(for: $0).outputDuration } == [8, 6, 1, 4, 1])
        precondition(candidate.draft(for: item) == clip)
        print("PASS legacy, duplicate, split, replay, speed, round trip")
    }
}
