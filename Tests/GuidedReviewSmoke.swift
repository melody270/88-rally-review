import AVFoundation
import Foundation

@main
@MainActor
struct GuidedReviewSmoke {
    static func main() async throws {
        try checkStrokeMotion()
        checkUncertainReturn()
        checkBrokenTracks()
        checkCharts()
        try checkFrequency()
        try checkReasonRemoval()
        checkRowChoices()
        checkEditingWindow()
        checkJunctionMotion()
        checkRallyEndScores()
        checkInlineTrim()
        checkMergePreview()
        checkSplitPreview()
        checkListNumbering()
        checkGameStartChanges()
        for won in [true, false] {
            var pins = ReasonPins(data: Data())
            let defaults = pins.entries(won: won, side: .left)
            precondition(defaults.count == 4 && defaults.allSatisfy { $0.complete(won: won) })
            let choice = StrokeReview(stroke: .fourth, scenario: won ? "擦边得分" : "对方擦网得分")
            pins.replace(1, with: choice, won: won, side: .left)
            let loaded = ReasonPins(data: pins.data)
            precondition(loaded.entries(won: won, side: .left)[1] == choice)
            precondition(loaded.entries(won: won, side: .right) == defaults)
            pins.replace(0, with: choice, won: won, side: .left)
            precondition(pins.entries(won: won, side: .left)[1] == defaults[0])
        }

        let violation = StrokeReview(stroke: .serve, scenario: "发球违例")
        precondition(violation.atPosition(.forehand) == violation)
        let legacy = StrokeReview(stroke: .later, scenario: "对方变线正手位")
        precondition(legacy.recordedPosition == .forehand)
        let changed = legacy.atPosition(.backhand)
        precondition(changed.recordedPosition == .backhand && changed.scenario == legacy.scenario)
        precondition(changed.reasonLabel == "被对方变线 · 反手位")
        for entry in [legacy, changed, StrokeReview(stroke: .third, scenario: "对方变线反手位")] {
            let cleared = entry.clearingPosition()
            precondition(cleared.recordedPosition == nil && cleared.stroke == entry.stroke)
            precondition(cleared.reasonLabel == ReviewStroke.lineChange && cleared.complete(won: false))
            let stored = try JSONEncoder().encode(cleared)
            let restored = try JSONDecoder().decode(StrokeReview.self, from: stored)
            precondition(restored == cleared && restored.recordedPosition == nil)
        }
        let id = UUID()
        let draft = PicturePointDraft(clipID: id, winner: .right, player: .left)
        precondition(!draft.won && draft != PicturePointDraft(clipID: UUID(), winner: .right, player: .left))
        precondition(draft != PicturePointDraft(clipID: id, winner: .right, player: .right))
        for won in [false, true] {
            let entry = StrokeReview(stroke: .third, scenario: won ? "拉球得分" : "拉球失误")
            precondition(entry.complete(won: won) && entry.recordedPosition == nil)
            precondition(entry.atPosition(.forehand).recordedPosition == .forehand)
            precondition(entry.atPosition(.backhand).recordedPosition == .backhand)
            precondition(entry.atPosition(.forehand).clearingPosition() == entry)
            precondition(entry.atPosition(.backhand).clearingPosition() == entry)
        }
        let gap = GuidedReview.Step.coverage(CoverageFinding(kind: .gap, range: AnalysisRange(start: 1, end: 4)))
        let point = GuidedReview.Step.score(id, whole: true)
        let session = GuidedReview(game: 0, reasonsOnly: false, steps: [gap, point])
        let next = session.updated(with: [gap, point], skipping: true)
        precondition(next.steps == [point] && next.skipped == [gap.id])
        let split = GuidedReview.Step.score(UUID(), whole: false)
        precondition(next.updated(with: [gap, point, split], skipping: false).steps == [point, split])
        let finished = next.updated(with: [], skipping: true)
        precondition(finished.current == nil && finished.skipped.isEmpty)
        for folder in CommandLine.arguments.dropFirst() {
            try await checkProject(URL(fileURLWithPath: folder, isDirectory: true))
        }
        print("Guided review and chart checks passed")
    }


    static func checkStrokeMotion() throws {
        typealias Pose = ServeActivityDetector.Pose
        typealias Joint = ServeActivityDetector.Joint
        let bounds = ServePoseBounds(near: .zero, far: .zero, nearOnLeft: true, aspect: 1)
        func hand(leftHand: Bool, far: Bool, cross: Bool, still: Bool = false, weak: Bool = false,
                  wrongBall: Bool = false, occluded: Bool = false) -> ReviewStroke.CourtPosition? {
            let direction = (far ? -1.0 : 1.0) * (leftHand ? -1.0 : 1.0)
            let contactX = 0.5 + direction * (cross ? -0.06 : 0.1)
            let ball = BallSample(time: 1, point: CGPoint(x: wrongBall ? 0.96 : contactX, y: 0.46))
            var frames: [ServeActivityDetector.Frame] = []
            for i in -2...2 {
                func joint(_ x: Double, _ y: Double) -> Joint { Joint(x: x, y: y, confidence: 0.95) }
                var body = Pose(neck: joint(0.5, 0.36), root: joint(0.5, 0.56))
                body.rightShoulder = joint(far ? 0.44 : 0.56, 0.36)
                body.leftShoulder = joint(far ? 0.56 : 0.44, 0.36)
                let wrist = Joint(x: contactX, y: 0.46 + (still ? 0 : Double(i) * 0.025), confidence: weak ? 0.2 : 0.96)
                let elbow = joint(0.5 + direction * 0.035, 0.435)
                if leftHand { body.leftWrist = wrist; body.leftElbow = elbow }
                else { body.rightWrist = wrist; body.rightElbow = elbow }
                if occluded { body.leftWrist = wrist }
                frames.append(.init(time: 1 + Double(i) / 15, near: far ? Pose() : body, far: far ? body : Pose()))
            }
            return ServeActivityDetector.strokePosition(in: frames, bounds: bounds, side: far ? .right : .left, ball: ball)
        }
        for left in [true, false] {
            for far in [true, false] {
                precondition(hand(leftHand: left, far: far, cross: false) == .forehand)
                precondition(hand(leftHand: left, far: far, cross: true) == .backhand)
            }
        }
        precondition(hand(leftHand: false, far: true, cross: false, still: true) == nil)
        precondition(hand(leftHand: false, far: true, cross: false, weak: true) == nil)
        precondition(hand(leftHand: false, far: false, cross: true, wrongBall: true) == nil)
        precondition(hand(leftHand: false, far: false, cross: true, occluded: true) == nil)
        let net = RallyEndingEvidence(kind: .net, time: 4, hitter: .left, strokes: 7, server: .left,
                                      finalHand: .forehand, priorHand: .backhand)
        precondition(net.playerStroke(won: false)?.number == 7 && net.playerStroke(won: false)?.hand == .forehand)
        precondition(net.playerStroke(won: true)?.number == 6 && net.playerStroke(won: true)?.hand == .backhand)
        let layout = TableCorners(points: [CGPoint(x: 0.2, y: 0.5), CGPoint(x: 0.2, y: 0.7),
                                          CGPoint(x: 0.8, y: 0.5), CGPoint(x: 0.8, y: 0.3)],
                                  frameAspect: 1.8, ends: .firstAndThird).layout!
        precondition(layout.strokeBounds?.nearOnLeft == true)
        let clip = Rally(start: 1, end: 5, score: 0, impulseCount: 0)
        func launch(_ start: Double, left: Bool) -> [BallSample] {
            (0...4).map { i in
                let x = 0.21 + Double(i) * 0.04
                return BallSample(time: start + Double(i) * 0.03,
                                  point: CGPoint(x: left ? x : 1 - x, y: left ? 0.57 : 0.43))
            }
        }
        let paths = [launch(3.12, left: false), launch(3.62, left: true)]
        let contacts = PointDetector.strokeContacts(paths: paths, table: layout, rally: clip, ending: net)
        precondition(contacts.map { $0.0 } == [.left, .right])
        let competing = paths + [launch(3.35, left: true)]
        precondition(PointDetector.strokeContacts(paths: competing, table: layout, rally: clip, ending: net).isEmpty)
        let miss = RallyEndingEvidence(kind: .unreturned, time: 3, hitter: .right, strokes: 3, server: .right,
                                       finalHand: .forehand, priorHand: .backhand)
        precondition(miss.playerStroke(won: true)?.number == 3 && miss.playerStroke(won: true)?.hand == .forehand)
        precondition(miss.playerStroke(won: false)?.hand == nil)
        let old = try JSONDecoder().decode(StrokeReview.self, from: Data(#"{"stroke":"⑤ 第五板及以后"}"#.utf8))
        precondition(old.exactStroke == nil && old.stageLabel == "第5板起")
        var seventh = old
        seventh.exactStroke = 7
        let saved = try JSONDecoder().decode(StrokeReview.self, from: JSONEncoder().encode(seventh))
        precondition(saved.stageLabel == "第7板")
    }

    static func checkUncertainReturn() {
        let lone = (0..<50).map { i in
            PlayerMotion(time: Double(i) / 10, near: i <= 14 ? 0.15 : 0, far: (24...38).contains(i) ? 0.2 : 0)
        }
        let response = PlayerMotion.individualMotion(lone)
        precondition(PlayerMotion.coordinated(lone).isEmpty && response.count == 2)
        precondition(GameAudit.followThrough(after: 1.6, before: 5, motion: response) == response.last?.end)
        precondition(GameAudit.followThrough(after: 1.6, before: 3, motion: response) == nil)
        precondition(GameAudit.followThrough(after: 1.6, before: 5, motion: [response[1]]) == nil)
        precondition(GameAudit.followThrough(after: 1.6, before: 5, motion: [response[0], .init(start: 3.5, end: 4.4)]) == nil)

        var proof = RallyExplanation(existence: "", start: "", end: "", outcome: "", transitions: [],
                                     first: 1, last: 2.2, requiresReview: true)
        let lights: [EndingFlight] = [.init(start: 1, end: 1.25, from: .right), .init(start: 2, end: 2.2, from: .left)]
        let pass = TimelineEvent(time: 1.1, kind: .crossing, side: .right)
        func reject(_ events: [TimelineEvent], tracks: [EndingFlight] = lights, activity: Double = 1) -> Bool {
            GameAudit.lacksReturnEvidence(proof, events: events, flights: tracks,
                motion: [.init(start: activity, end: activity + 1.5)])
        }
        precondition(reject([pass, .init(time: 1.2, kind: .bounce)]))
        precondition(!reject([pass, .init(time: 2, kind: .strike, side: .left)]))
        precondition(!reject([pass, .init(time: 2.05, kind: .impact)]))
        precondition(!reject([pass, .init(time: 2.1, kind: .crossing, side: .left)]))

        proof.hasExchange = true
        let reversal = [pass, TimelineEvent(time: 1.7, kind: .crossing, side: .left)]
        precondition(reject(reversal, tracks: [], activity: 2.6))
        precondition(!reject(reversal, tracks: [], activity: 1.6))
        precondition(!reject(reversal, activity: 2.6))
        precondition(!reject(reversal + [.init(time: 2.1, kind: .bounce)], tracks: [], activity: 2.6))
        precondition(!reject(reversal + [.init(time: 1.1, kind: .strike, side: .left),
                                        .init(time: 1.7, kind: .strike, side: .right)], tracks: [], activity: 2.6))
    }

    static func checkExchangeCutReview() {
        let range = AnalysisRange(start: 0, end: 60)
        let passes = (0..<24).map { TimelineEvent(time: Double($0) * 0.3, kind: .crossing, side: .left) }
        let flights = passes.map { EndingFlight(start: $0.time, end: $0.time + 0.15, from: .left) }
        func clip(_ s: Double, _ e: Double) -> Rally {
            let p = RallyExplanation(existence: "", start: "", end: "", outcome: "", transitions: [],
                                     first: s + 1, last: e - 1.2, requiresReview: true)
            return Rally(start: s, end: e, score: 0, impulseCount: 0, motionEnd: e - 1.2, reconstruction: p)
        }
        func run(_ clips: [Rally], _ marks: [TimelineEvent], _ tracks: [EndingFlight], _ movement: [AnalysisRange],
                 blocked: [AnalysisRange] = [], reaction: Double = 1.2, individual: [AnalysisRange] = []) -> [Rally] {
            ExchangeCutReview.refine(clips, scopes: [range], events: passes + marks, tracks: flights + tracks,
                                     paired: movement, individual: individual, blocked: blocked, reaction: reaction)
        }
        let one = clip(10, 15)
        let serve = [EndingFlight(start: 11, end: 11.4, from: .left)]
        let early = [AnalysisRange(start: 10.3, end: 13.7)]
        let revised = run([one], [], serve, early)[0]
        precondition(revised.start < one.start && revised.pointTime == one.pointTime)
        precondition(run([one], [], serve, early, blocked: [.init(start: 9, end: 9.9)])[0].start >= 9.9)
        var saved = one
        saved.timingEdited = true
        precondition(run([saved], [], serve, early) == [saved])
        let head = clip(20, 23), tail = clip(23, 28)
        let pair = [EndingFlight(start: 22, end: 22.4, from: .left),
                    EndingFlight(start: 22.7, end: 23.1, from: .right)]
        let moving = [AnalysisRange(start: 21, end: 24)]
        let hit = [TimelineEvent(time: 22.6, kind: .strike)]
        let joined = run([head, tail], hit, pair, moving)
        precondition(joined.count == 1 && joined[0].pointTime == tail.pointTime && joined[0].end == tail.end)
        for kind in [TimelineEvent.Kind.serve, .pause, .serviceLet, .tableExit, .net] {
            precondition(run([head, tail], hit + [.init(time: 23, kind: kind)], pair, moving).count == 2)
        }
        let spaced = [one, clip(32, 37)]
        let toss = [TimelineEvent(time: 21.9, kind: .toss)]
        let recovered = run(spaced, toss, pair, moving)
        precondition(recovered.count == 3 && !recovered[1].included && recovered[1].reconstruction?.requiresReview == true)
        precondition(run(spaced, [], pair, moving).count == 2)
        precondition(run(spaced, toss, pair, moving, blocked: [.init(start: 22, end: 22.1)]).count == 2)
        let short = clip(40, 44)
        let single = [EndingFlight(start: 42, end: 42.4, from: .left)]
        precondition(run([short], [], single, [])[0].end > short.end)
        precondition(run([short], [], single, [], reaction: 0)[0].end == short.end)

        // A new movement after a break is not a continuation of the old rally.
        let paths = [11.0, 12, 13].map { EndingFlight(start: $0, end: $0 + 0.2, from: .left) }
        let late = paths.map { TimelineEvent(time: $0.start, kind: .crossing) } + [
            TimelineEvent(time: 15.4, kind: .strike), TimelineEvent(time: 15.5, kind: .softImpact),
            TimelineEvent(time: 16.2, kind: .strike), TimelineEvent(time: 16.3, kind: .softImpact)
        ]
        let longer = run([one], late, paths, [])[0]
        precondition(longer.end > one.end && longer.pointTime == one.pointTime)
        precondition(run([one], late, paths, [], individual: [.init(start: 15.9, end: 19)])[0].end == one.end)
        precondition(run([one], late, paths, [], blocked: [.init(start: 15.1, end: 16)])[0].end <= 15.1)
        precondition(!ExchangeCutReview.hasFlightSupport(passes, tracks: []))
        precondition(ExchangeCutReview.hasFlightSupport(passes, tracks: flights))
        precondition(run([head, saved, tail], hit, pair, moving, blocked: [.init(start: 22, end: 24)]).count == 3)
    }

    static func checkMotionBoundaries() {
        checkExchangeCutReview()
        let zone = AnalysisRange(start: 2, end: 5)
        let proof = RallyExplanation(existence: "", start: "", end: "", outcome: "", transitions: [],
                                     first: 2, last: 5, requiresReview: true)
        let raw = Rally(start: 1, end: 5.65, score: 0, impulseCount: 0, motionEnd: 5, reconstruction: proof)
        func refine(_ clip: Rally, _ evidence: [TimelineEvent] = [], until: Double = 9) -> Rally {
            MotionBoundaries(events: evidence, tracks: [], outer: [zone], inner: [zone], individual: [zone])
                .refine(clip, within: .init(start: 0, end: until))
        }
        let stopped = refine(raw)
        precondition(stopped.end == 5 && stopped.reconstruction?.reactionEndLimit == 5)
        precondition(stopped.pointTime == raw.pointTime)
        precondition(refine(raw, [.init(time: 4.9, kind: .crossing)]).end == raw.end)
        var joined = raw
        joined.reconstruction?.joinedAt = 3
        let pass = [TimelineEvent(time: 5, kind: .crossing)]
        precondition(refine(joined, pass).end == joined.end)
        joined.reactionStart = 5.1
        precondition(refine(joined, pass).end == joined.endWithoutReaction)
        var locked = raw
        locked.boundariesConfirmed = true
        precondition(refine(locked) == locked)
        locked.boundariesConfirmed = nil
        locked.timingEdited = true
        precondition(refine(locked) == locked)
        var short = raw
        short.end = 3.5
        short.motionEnd = 3
        short.reconstruction?.last = 3
        short.reconstruction?.hasExchange = true
        let play: [TimelineEvent] = [.init(time: 3.3, kind: .impact), .init(time: 3.9, kind: .crossing),
                                     .init(time: 4.2, kind: .strike)]
        let longer = refine(short, play)
        precondition(longer.reconstruction?.followThroughEnd == 5 && longer.pointTime == 3)
        precondition(refine(short, play, until: 4.4).reconstruction?.followThroughEnd == nil)
        precondition(refine(short, play + [.init(time: 4.5, kind: .serve)]).reconstruction?.followThroughEnd == nil)
        precondition(refine(short, [.init(time: 3.3, kind: .impact)]).reconstruction?.followThroughEnd == nil)
        var late = short
        late.reconstruction?.hasExchange = false
        let setup: [TimelineEvent] = [.init(time: 0.5, kind: .strike), .init(time: 1.4, kind: .impact)]
        precondition(refine(late, setup).start < 0.5)
        precondition(refine(late, setup + [.init(time: 0.8, kind: .tableExit)]).start == 1)
    }

    static func checkBrokenTracks() {
        checkMotionBoundaries()
        let scope = AnalysisRange(start: 0, end: 90)
        let noise = (0..<22).map { TimelineEvent(time: Double($0), kind: .crossing, side: .left) }
        let evidence: [TimelineEvent] = [
            .init(time: 39.9, kind: .crossing, side: .left),
            .init(time: 40.6, kind: .bounce, side: .right),
            .init(time: 43.2, kind: .impact),
            .init(time: 43.3, kind: .strike, side: .right),
            .init(time: 43.7, kind: .crossing, side: .right)
        ]
        let track = EndingFlight(start: 40, end: 40.3, from: .left)
        let movement = [AnalysisRange(start: 40, end: 41.6), AnalysisRange(start: 43, end: 44.3)]
        func run(_ observations: [TimelineEvent], blocked: [AnalysisRange] = [], clips: [Rally] = [],
                 extra: [EndingFlight] = []) -> [Rally] {
            GameAudit.consolidate(clips, scopes: [scope], events: noise + observations, flights: [track] + extra,
                                  blocked: blocked, coordinated: movement, reaches: movement)
        }
        let joined = run(evidence)
        precondition(joined.count == 1 && joined[0].start < 40 && joined[0].end > 44)
        precondition(!joined[0].included && joined[0].reconstruction?.requiresReview == true)
        precondition(joined[0].reconstruction?.decisions?.first?.sources == evidence.map(\.id))
        precondition(run(evidence, blocked: [.init(start: 42, end: 42.1)]).isEmpty)
        for kind in [TimelineEvent.Kind.serve, .toss, .serviceLet, .net, .tableExit] {
            precondition(run(evidence + [.init(time: 42, kind: kind)]).isEmpty)
        }
        var excluded = evidence
        excluded[0].status = .excluded
        precondition(run(excluded).isEmpty)
        precondition(run(evidence.filter { $0.kind != .strike }).isEmpty)
        let clear = noise.map { EndingFlight(start: $0.time, end: $0.time + 0.3, from: .left) }
        precondition(run(evidence, extra: clear).isEmpty)
        var fixed = joined[0]
        fixed.timingEdited = true
        precondition(run(evidence, clips: [fixed]) == [fixed])

        // A loud burst well before the players move must not become
        // another point when the original exchange has already been kept.
        let movementOnly = [AnalysisRange(start: 49, end: 50.3)]
        func recovery(_ first: Double) -> [Rally] {
            let hits: [TimelineEvent] = [
                .init(time: first, kind: .impact), .init(time: first + 0.24, kind: .impact),
                .init(time: 49.5, kind: .strike, side: .left), .init(time: 50.6, kind: .crossing, side: .left)
            ]
            return GameAudit.consolidate([], scopes: [scope], events: noise + hits, flights: [track],
                                         blocked: [], coordinated: movementOnly, reaches: movementOnly)
        }
        precondition(recovery(47.6).isEmpty && recovery(48.9).count == 1)

        let sound = Rally(start: 54, end: 57, score: 0, impulseCount: 2, lastImpact: 56.2,
            detectedImpacts: [55, 56.2], reconstruction: .init(existence: "", start: "", end: "", outcome: "",
                transitions: [], first: 54, last: 56.2))
        let conflicting = [EndingFlight(start: 55.1, end: 55.4, from: .left)]
        let onePass = [TimelineEvent(time: 55, kind: .crossing, side: .right)]
        let saved = AnalysisRange(start: 57.3, end: 62)
        precondition(run(onePass, blocked: [saved], clips: [sound], extra: conflicting).isEmpty)
        precondition(run(onePass, clips: [sound], extra: conflicting).count == 1)
        precondition(run(onePass + [.init(time: 55.5, kind: .bounce)], blocked: [saved],
                         clips: [sound], extra: conflicting).count == 1)

        // Two clips on opposite sides of an occlusion. Neither the earlier
        // motion nor a sound on its own is sufficient to remove the seam.
        func fragment(_ start: Double, _ end: Double) -> Rally {
            let proof = RallyExplanation(existence: "过网", start: "", end: "", outcome: "待判分",
                transitions: [], first: start + 0.1, last: end - 0.1, requiresReview: true, hasExchange: true)
            return Rally(start: start, end: end, score: 0, impulseCount: 0,
                         included: false, motionEnd: end - 0.1, reconstruction: proof)
        }
        let left = fragment(51, 54), right = fragment(54.5, 57)
        let bridge = [AnalysisRange(start: 53.9, end: 55.6)]
        let returnEvents: [TimelineEvent] = [
            .init(time: 51.5, kind: .crossing, side: .right),
            .init(time: 52.8, kind: .crossing, side: .left),
            .init(time: 55, kind: .softImpact),
            .init(time: 55.1, kind: .strike, side: .right),
            .init(time: 55.3, kind: .crossing, side: .right),
            .init(time: 56, kind: .crossing, side: .left)
        ]
        func join(_ markers: [TimelineEvent], _ protected: [AnalysisRange] = []) -> [Rally] {
            GameAudit.consolidate([left, right], scopes: [scope], events: noise + markers, flights: [track],
                                  blocked: protected, coordinated: bridge, reaches: bridge)
        }
        let restored = join(returnEvents)
        precondition(restored.count == 1 && restored[0].reconstruction?.joinedAt == right.start)
        precondition(restored[0].end == right.end && restored[0].reconstruction?.requiresReview == true)
        precondition(join(returnEvents, [.init(start: 54.2, end: 54.3)]).count == 2)
        precondition(join(returnEvents.filter { $0.kind != .softImpact }).count == 2)
        precondition(join(returnEvents + [.init(time: 54.2, kind: .serve)]).count == 2)
    }

    static func checkInlineTrim() {
        let original = AnalysisRange(start: 20, end: 26)
        let limits = RallyTrimLimits(original: original, available: AnalysisRange(start: 18, end: 27), scoreTime: 24)
        func drag(_ start: Bool, _ distance: Double) -> AnalysisRange {
            limits.dragging(start: start, translation: distance, width: 300)
        }
        precondition(limits.edgeRange(start: true) == 18...24)
        precondition(limits.edgeRange(start: false) == 24.09...27)
        precondition(drag(true, -50) == AnalysisRange(start: 19, end: 26))
        precondition(drag(false, 25) == AnalysisRange(start: 20, end: 26.5))
        precondition(drag(true, -500).start == 18 && drag(false, 500).end == 27)
        precondition(drag(true, 500).start == 24 && drag(false, -500).end > 24)
        precondition(drag(true, 0) == original && drag(false, 0) == original)
        precondition(limits.dragging(start: true, translation: 3, width: 0) == original)
    }

    static func checkEditingWindow() {
        let game = AnalysisRange(start: 80, end: 880)
        precondition(game.editingWindow(around: 80) == AnalysisRange(start: 80, end: 140))
        precondition(game.editingWindow(around: 174) == AnalysisRange(start: 144, end: 204))
        precondition(game.editingWindow(around: 900) == AnalysisRange(start: 820, end: 880))
        let short = AnalysisRange(start: 100, end: 128)
        precondition(short.editingWindow(around: 102) == short)
        precondition(short.editingWindow(around: 104, span: 10) == AnalysisRange(start: 100, end: 110))
        let clock = VideoRangeClock([AnalysisRange(start: 900, end: 930), AnalysisRange(start: 3000, end: 3090)])!
        let view = AnalysisRange(start: 0, end: clock.duration).editingWindow(around: clock.offset(at: 3015))
        precondition(clock.sourceTime(at: view.start) == 915 && clock.sourceTime(at: view.end) == 3045)
        let model = StudioModel(recoveryURL: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".rallyproject"))
        model.restoreEditingWindow(short)
        precondition(model.timelineWindow == short)
        model.restoreEditingWindow(game)
        precondition(model.timelineWindow == nil)
        print("Editing timeline: game edges, short games, saved zoom, overview and separated selections passed")
    }

    static func checkRowChoices() {
        let loss = StrokeReview(stroke: .receive, scenario: "接发下网")
        let win = StrokeReview(stroke: .third, scenario: "拉球得分")
        let violation = StrokeReview(stroke: .serve, scenario: "发球违例")
        var pins = ReasonPins(data: Data())
        let legacy = StrokeReview(stroke: .later, scenario: "对方变线反手位")
        let ranked = [violation, loss, loss, legacy.clearingPosition()]
        let choices = pins.rowChoices(won: false, side: .right, ranked: ranked, current: legacy)
        precondition(choices.count > 6 && Set(choices).count == choices.count)
        precondition(choices.first == loss.atPosition(.backhand))
        precondition(choices.allSatisfy { $0.recordedPosition == .backhand && $0.complete(won: false)
            && ($0.stroke != legacy.stroke || $0.mainScenario != legacy.mainScenario) })
        precondition(choices.contains { $0.stroke == .third && $0.mainScenario == legacy.mainScenario })
        let blank = pins.rowChoices(won: false, side: .right, ranked: ranked, current: nil)
        precondition(blank.first == violation && blank.allSatisfy { $0.position == nil })
        let pinned = StrokeReview(stroke: .later, scenario: "防守得分")
        pins.replace(0, with: pinned, won: true, side: .left)
        let current = StrokeReview(stroke: .serve, scenario: "对方接发出界", position: .forehand)
        let wins = pins.rowChoices(won: true, side: .left, ranked: [win], current: current)
        precondition(wins.count > 6 && wins.first == pinned.atPosition(.forehand))
        precondition(wins[1] == win.atPosition(.forehand) && !wins.contains(current))
        precondition(wins.allSatisfy { $0.complete(won: true) && $0.position == .forehand })
        precondition(pins.rowChoices(won: true, side: .right, ranked: [win], current: nil).first == win)
        for won in [false, true] {
            let all = pins.rowChoices(won: won, side: .right, ranked: [], current: nil)
            let defaults = pins.entries(won: won, side: .right)
            precondition(all.starts(with: defaults) && Set(all).count == all.count)
            let usable = ReasonPins.catalog(won: won).filter {
                $0.stroke != .unclear && $0.mainScenario != "只记拍次"
            }
            precondition(Set(all) == Set(usable))
            let more = won ? wins : choices
            precondition(more.dropFirst(3).contains { $0.stroke == .fourth })
        }
        print("Scrollable row reasons: first choices, full catalog, ranking, unique alternatives and hands passed")
    }

    static func checkReasonRemoval() throws {
        let clip = Rally(start: 1, end: 6, score: 0, impulseCount: 4)
        let other = Rally(start: 8, end: 14, score: 0, impulseCount: 3)
        var board = Scoreboard()
        board.setWinner(.left, for: clip, automatic: false)
        board.setWinner(.right, for: other, automatic: false)
        let original = board
        let win = StrokeReview(stroke: .third, scenario: "拉球得分", position: .forehand)
        let loss = StrokeReview(stroke: .fourth, scenario: "防守失误", position: .backhand)
        board.setWinningPlay(.thirdBall, for: clip.id)
        board.setStrokeReview(win, for: clip.id, player: .left, inferred: true)
        let withWinner = board
        board.setStrokeReview(loss, for: clip.id, player: .right)
        var keepLoss = board
        keepLoss.clearPointReason(for: clip.id, player: .left)
        var onlyLoss = original
        onlyLoss.setStrokeReview(loss, for: clip.id, player: .right)
        precondition(keepLoss == onlyLoss)
        board.clearPointReason(for: clip.id, player: .right)
        precondition(board == withWinner)
        board.clearPointReason(for: clip.id, player: .left)
        precondition(board == original)
        let restored = try JSONDecoder().decode(Scoreboard.self, from: JSONEncoder().encode(board))
        precondition(restored == original)
        board.setWinningPlay(.rally, for: clip.id)
        board.clearPointReason(for: clip.id, player: .left)
        precondition(board == original)
        print("Reason removal, independent annotations, legacy winner and round trip passed")
    }

    static func checkFrequency() throws {
        let clips = (0..<7).map { i in
            Rally(start: Double(i * 5), end: Double(i * 5 + 3), score: 0, impulseCount: 3)
        }
        let win = StrokeReview(stroke: .later, scenario: "防守得分")
        let other = StrokeReview(stroke: .serve, scenario: "对方接发下网")
        let loss = StrokeReview(stroke: .third, scenario: "被对方直接打穿")
        var board = Scoreboard()
        for (i, clip) in clips.enumerated() {
            board.setWinner(i == 3 ? .right : .left, for: clip, automatic: false)
            let entries = [win.atPosition(.forehand), win.atPosition(.backhand), other, loss,
                           StrokeReview(stroke: .third, scenario: "只记拍次"), other, other]
            board.setStrokeReview(entries[i], for: clip.id, player: .left, inferred: i > 4)
        }
        let sample = ReasonFrequency.Sample(board: board, clips: clips)
        let ranked = ReasonFrequency(samples: [sample, sample])
        precondition(ranked.ranked(won: true) == [win, other])
        precondition(ranked.ranked(won: false) == [loss])
        let override = ReasonFrequency.Sample(board: Scoreboard(), clips: [clips[0], clips[1]])
        precondition(ReasonFrequency(samples: [override, sample]).ranked(won: true) == [other])
        board.setStrokeReview(other, for: clips[5].id, player: .left)
        let edited = ReasonFrequency.Sample(board: board, clips: clips)
        precondition(ReasonFrequency(samples: [edited, sample]).ranked(won: true) == [other, win])
        var pins = ReasonPins(data: Data())
        let rankedWins = ranked.ranked(won: true)
        let layout = pins.entries(won: true, side: .left, ranked: rankedWins)
        precondition(layout.first == win && Set(layout).count == 4)
        pins.replace(0, with: other, won: true, side: .left, ranked: rankedWins)
        precondition(pins.entries(won: true, side: .left, ranked: rankedWins).prefix(2) == [other, win])
        pins.unpin(0, won: true, side: .left)
        precondition(pins.entries(won: true, side: .left, ranked: rankedWins) == layout)
        var old = pins.entries(won: true, side: .left)
        old[2] = win
        let legacy = try JSONEncoder().encode([MatchSide.left.rawValue + ".won": old])
        let migrated = ReasonPins(data: legacy)
        let items = migrated.entries(won: true, side: .left, ranked: rankedWins)
        precondition(items[0] == other && items[2] == win && Set(items).count == 4)
        print("reason frequency and pin checks passed")
    }

    static func checkCharts() {
        var board = Scoreboard()
        board.games = [GameMark(start: 0, openingServer: .left), GameMark(start: 50, openingServer: .right)]
        let clips = [1.0, 5, 9, 13, 17, 21, 55].map { start in
            Rally(start: start, end: start + 2, score: 0, impulseCount: 2)
        }
        for index in [0, 1, 2, 6] {
            let clip = clips[index]
            let won = index == 2
            board.setWinner(won ? .left : .right, for: clip, automatic: false)
            let reason = StrokeReview(stroke: .third, scenario: won ? "拉球得分" : "拉球失误", position: .backhand)
            board.setStrokeReview(reason, for: clip.id, player: .left)
        }
        board.setInitiative(.init(firstAttack: .right, thirdBall: .passed), for: clips[0].id)
        board.setInitiative(.init(firstAttack: .left, thirdBall: .attacked), for: clips[1].id)
        board.setInitiative(.init(firstAttack: .noAttack, thirdBall: .noOpportunity), for: clips[2].id)
        board.markServiceLet(clips[3])
        board.setWinner(.right, for: clips[4], automatic: true)
        let report = MatchAnalysis(board: board, rallies: clips, games: board.games, game: 0)
        let ids = clips.map(\.id)
        let pair = Array(ids.prefix(2))
        precondition(report.gameFootage(0, title: "").rallies == Array(ids.prefix(3)))
        precondition(report.clips(for: .position(.backhand, false), side: .left) == pair)
        precondition(report.clips(for: .position(.backhand, true), side: .left) == [ids[2]])
        precondition(report.clips(for: .position(.forehand, true), side: .right).isEmpty)
        precondition(report.clips(for: .stage(.third, false), side: .left) == pair)
        precondition(report.clips(for: .run, side: .right) == pair)
        precondition(report.clips(for: .points, side: .right) == pair)
        precondition(report.clips(for: .serve, side: .left) == pair)
        precondition(report.clips(for: .receive, side: .right) == pair)
        precondition(report.clips(for: .opportunities, side: .left) == pair)
        precondition(report.clips(for: .passed, side: .left) == [ids[0]])
        precondition(report.clips(for: .lacked, side: .right) == [ids[2]])
        precondition(report.clips(for: .first, side: .right) == [ids[0]])
        let all = MatchAnalysis(board: board, rallies: clips, games: board.games)
        precondition(all.serviceClips(game: 0, side: .right, serving: true) == [ids[2]])
        precondition(all.serviceClips(game: 50, side: .left, serving: false) == [ids[6]])
        precondition(all.clips(for: .position(.backhand, false), side: .left) == pair + [ids[6]])
    }

    private static func checkSingleScore(_ model: StudioModel, clip: Rally, other: Rally) async throws {
        let cuts = model.rallies
        let board = model.scoreboard
        model.select(clip)
        let track = model.singleScoreTrack(for: clip)!
        let point = track.point
        precondition(model.rallies == cuts && model.scoreboard == board)
        precondition(!model.adjustSingleScore(track, for: clip, to: .nan))
        precondition(!model.adjustSingleScore(track, for: clip, to: point.time))
        model.select(other)
        precondition(model.singleScoreTrack(for: clip) == nil)
        precondition(!model.adjustSingleScore(track, for: clip, to: clip.start))
        precondition(model.rallies == cuts && model.scoreboard == board)
        model.select(clip)
        let target = point.time > clip.start + 0.2 ? point.time - model.frameStep : point.time + model.frameStep
        precondition(model.adjustSingleScore(track, for: clip, to: target))
        precondition(!model.adjustSingleScore(track, for: clip, to: clip.start))
        var expected = point
        expected.time = target
        expected.timingEdited = true
        precondition(model.scoreboard.award(for: clip) == expected)
        precondition(model.scoreboard.awards.filter { $0.id != clip.id } == board.awards.filter { $0.id != clip.id })
        precondition(model.rallies == cuts && model.selectedID == clip.id)
        for _ in 0..<150 {
            if model.player.rate != 0 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let end = model.player.currentItem!.forwardPlaybackEndTime.seconds
        precondition(model.player.rate != 0 && abs(end - min(clip.end, target + 1.5)) < 0.001)
        model.undoEdit()
        precondition(model.rallies == cuts && model.scoreboard == board)
        print("Single score, stale gestures, bounded preview and undo passed")
    }

    private static func checkGapPlayback(_ model: StudioModel) async throws {
        let rows = model.visibleRallies
        let gaps = zip(rows, rows.dropFirst()).map { AnalysisRange(start: $0.end, end: $1.start) }
        guard let gap = gaps.first(where: { $0.duration >= 1 && model.canPreviewGap(in: $0) }) else { return }
        let cuts = model.rallies
        let board = model.scoreboard
        let selected = model.selectedID
        let folded = model.foldsRallyTimeline
        let short = AnalysisRange(start: gap.start, end: gap.start + 0.1)
        precondition(model.canPreviewGap(in: short) && !model.canInsertRally(in: short))
        precondition(!model.canPreviewGap(in: AnalysisRange(start: gap.start, end: gap.start)))
        precondition(!model.canPreviewGap(in: AnalysisRange(start: gap.start - 0.1, end: gap.end)))
        precondition(!model.canPreviewGap(in: AnalysisRange(start: gap.start, end: gap.end + 0.1)))
        model.toggleGapPreview(gap)
        precondition(model.previewingGap == gap)
        model.toggleGapPreview(gap)
        precondition(model.pausedGap == gap && model.position == gap.start)
        model.toggleGapPreview(gap)
        for _ in 0..<200 {
            if model.player.rate != 0 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let end = model.player.currentItem!.forwardPlaybackEndTime.seconds
        precondition(model.player.rate != 0 && end < gap.end && gap.end - end < 0.001)
        precondition(model.player.currentTime().seconds >= gap.start - 0.001)
        try await Task.sleep(for: .milliseconds(180))
        model.togglePlayback()
        let paused = model.position
        precondition(model.pausedGap == gap && model.player.rate == 0 && paused > gap.start)
        guard let bounds = model.prepareGapInsertion(in: gap) else { preconditionFailure("Missing gap draft") }
        precondition(bounds.start == paused && bounds.end == min(paused + 6, gap.end))
        precondition(model.position == paused && model.player.rate == 0 && model.currentGap == nil)
        let draft = StudioModel.InsertionDraft()
        precondition(model.insertionPlayback(in: bounds, draft: draft)?.added.start == paused)
        precondition(model.prepareGapInsertion(in: gap) == nil)
        model.seekInGap(gap, to: paused)
        precondition(model.pausedGap == gap && model.position == paused)
        model.movePlayhead(by: gap.duration)
        guard let tail = model.prepareGapInsertion(in: gap) else { preconditionFailure("No room near gap end") }
        precondition(tail.start >= gap.start && tail.duration >= Rally.minimumLength && tail.end == gap.end)
        model.seekInGap(short, to: short.start)
        precondition(model.prepareGapInsertion(in: short) == nil)
        model.seekInGap(gap, to: gap.end - 0.5)
        model.togglePlayback()
        precondition(model.previewingGap == gap && model.position > gap.start)
        for _ in 0..<300 {
            if model.previewingGap == nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(model.previewingGap == nil && model.pausedGap == gap && model.gapAtEnd)
        precondition(model.player.rate == 0 && abs(model.position - end) < 0.001)
        precondition(model.selectedID == selected && model.foldsRallyTimeline == folded)
        precondition(model.rallies == cuts && model.scoreboard == board)
        model.toggleGapPreview(gap)
        guard let live = model.prepareGapInsertion(in: gap) else { preconditionFailure("Cannot add during playback") }
        precondition(live.start == gap.start && model.player.rate == 0 && model.currentGap == nil)
        precondition(model.confirmInsertion(in: bounds, draft: draft))
        precondition(model.selection?.start == paused && model.selection?.end == bounds.end)
        precondition(model.currentGap == nil && model.player.rate == 0)
        precondition(model.rallies.filter { $0.id != draft.id } == cuts && model.scoreboard == board)
        model.undoEdit()
        precondition(model.rallies == cuts && model.scoreboard == board)
        print("Gap pause, resume, draft at playhead, bounded insertion and undo passed")
    }

    private static func checkGapContinuation(_ model: StudioModel) async throws {
        let rows = model.visibleRallies
        let gaps = zip(rows, rows.dropFirst()).map { AnalysisRange(start: $0.end, end: $1.start) }
        guard let gap = gaps.first(where: { $0.duration > 4 && model.canInsertRally(in: $0) &&
            !model.scoreboard.hasManualPoint(from: $0.start, to: $0.end) }) else { return }
        let original = model.rallies
        let board = model.scoreboard
        var remaining = gap
        var added = Set<UUID>()
        for index in 0..<2 {
            model.seekInGap(remaining, to: remaining.start + 0.25)
            let initial = model.prepareGapInsertion(in: remaining)!
            let trimmed = AnalysisRange(start: initial.start, end: initial.start + 1)
            var draft = StudioModel.InsertionDraft()
            if index == 0 {
                draft.score = model.gapScore(in: trimmed, draft: draft, winner: .left, reason: nil)
                precondition(draft.score != nil)
            } else {
                // An old draft must not restart playback through a newly inserted rally.
                precondition(!model.confirmInsertion(in: trimmed, draft: draft, continuingGap: gap))
            }
            precondition(model.confirmInsertion(in: trimmed, draft: draft, continuingGap: remaining))
            added.insert(draft.id)
            remaining = AnalysisRange(start: trimmed.end, end: gap.end)
            precondition(model.selection?.id == draft.id && model.position == trimmed.end)
            precondition(model.previewingGap == remaining && model.canInsertRally(in: remaining))
            precondition(model.rallies.filter { !added.contains($0.id) } == original)
            precondition(model.scoreboard.awards.filter { !added.contains($0.id) } == board.awards)
            for _ in 0..<200 {
                if model.player.rate > 0 { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            let stop = model.player.currentItem!.forwardPlaybackEndTime.seconds
            precondition(model.player.rate > 0 && model.player.currentTime().seconds >= trimmed.end - 0.001)
            precondition(stop < gap.end && gap.end - stop < 0.001)
        }
        model.undoEdit()
        precondition(model.currentGap == nil && model.rallies.count == original.count + 1)
        model.undoEdit()
        precondition(model.rallies == original && model.scoreboard == board)
        precondition(model.confirmInsertion(in: gap, draft: .init(), continuingGap: gap))
        precondition(model.currentGap == nil && model.player.rate == 0 && abs(model.position - gap.end) < 0.001)
        model.undoEdit()
        precondition(model.rallies == original && model.scoreboard == board)
        print("Two consecutive gap insertions, trimmed out points, stale gap, exhausted gap and undo passed")
    }

    private static func checkNextGap(_ model: StudioModel) async throws {
        let board = model.scoreboard
        let cuts = model.rallies
        let selected = model.selectedID
        let game = model.reviewGame
        let rows = model.visibleRallies
        let gaps = zip(rows, rows.dropFirst()).map { AnalysisRange(start: $0.end, end: $1.start) }
            .filter { model.canPreviewGap(in: $0) && !model.isGapReviewed($0) }
        guard gaps.count >= 3, let last = gaps.last else { return }
        let first = gaps[0], second = gaps[1], third = gaps[2]
        model.seekInGap(first, to: first.end - 0.1)
        model.togglePlayback()
        for _ in 0..<200 {
            if model.gapAtEnd { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(model.gapAtEnd && model.pausedGap == first && model.scoreboard == board)
        model.confirmGapAndAdvance(first)
        precondition(model.isGapReviewed(first) && model.previewingGap == second && model.position == second.start)
        model.confirmGapAndAdvance(first)
        precondition(model.previewingGap == second && !model.isGapReviewed(second))
        for _ in 0..<200 {
            if model.player.rate > 0 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let stop = model.player.currentItem!.forwardPlaybackEndTime.seconds
        precondition(model.player.rate > 0 && stop < second.end && second.end - stop < 0.001)
        model.confirmGapAndAdvance(second)
        precondition(model.isGapReviewed(second) && model.previewingGap == third)
        model.toggleGapPreview(first)
        model.confirmGapAndAdvance(first)
        precondition(model.previewingGap == third)
        model.seekInGap(last, to: last.start)
        model.confirmGapAndAdvance(last)
        precondition(model.currentGap == nil && model.player.rate == 0 && model.reviewGame.id == game.id)
        precondition(model.isGapReviewed(last) && model.rallies == cuts && model.scoreboard.awards == board.awards)
        precondition(model.selectedID == selected)
        for _ in 0..<3 { model.undoEdit() }
        precondition(model.rallies == cuts && model.scoreboard == board)
        print("Natural gap end, explicit confirmation, next unreviewed gap, game end and undo passed")
    }

    private static func checkTrimPlayback(_ model: StudioModel, clip: Rally) async throws {
        // AVPlayer delivers transport status asynchronously, including after undo.
        func waitForPlayback(_ playing: Bool) async throws {
            for _ in 0..<100 {
                if model.isPlaying == playing && (model.player.rate != 0) == playing { return }
                try await Task.sleep(for: .milliseconds(30))
            }
            preconditionFailure("Playback did not reach expected state: \(playing)")
        }

        let before = model.scoreboard
        let cuts = model.rallies
        model.select(clip)
        precondition(model.editRallyBoundary(start: true, to: clip.start, previewAfterDrag: true) == nil)
        precondition(!model.isPlaying)
        for start in [true, false] {
            let edge = start ? clip.start + 0.1 : clip.end - 0.1
            guard let edited = model.editRallyBoundary(start: start, to: edge, previewAfterDrag: true) else {
                preconditionFailure("Expected a movable boundary")
            }
            let from = start ? edited.start : max(edited.start, edited.end - 3)
            precondition(abs(model.position - from) < 0.0001)
            try await waitForPlayback(true)
            precondition(!model.isPreviewingRallies && model.selectedID == clip.id)
            precondition(model.scoreboard == before)
            model.undoEdit()
            try await waitForPlayback(false)
            precondition(model.rallies == cuts && model.scoreboard == before)
        }
    }

    private static func checkGameStartChanges() {
        let clips = [2.0, 12, 23, 32, 46].map { Rally(start: $0, end: $0 + 4, score: 0, impulseCount: 0) }
        var board = Scoreboard(format: .bestOfThree, onlyConfirmedPoints: true)
        board.games = [GameMark(start: 0), GameMark(start: 20, openingServeTime: 23,
            openingServer: .right, stripSwitches: [20, 38]), GameMark(start: 42)]
        board.setWinner(.left, for: clips[1], automatic: false)
        board.moveAward(for: clips[1], to: 15.123)
        board.setStrokeReview(StrokeReview(stroke: .third, scenario: "拉球得分").atPosition(.forehand),
                              for: clips[1].id, player: .left)
        board.setWinner(.right, for: clips[2], automatic: false)
        let original = board
        func proposal(_ time: Double) -> Scoreboard.GameStartChange? {
            board.gameStartChange(from: 20, to: time, number: 2, rallies: clips)
        }
        for time in [0.0, 13, 20, 24, 38, 42, 47, .nan] { precondition(proposal(time) == nil) }
        precondition(board.gameStartChange(from: 0, to: 12, number: 1, rallies: clips) == nil)
        precondition(proposal(19)?.moved == [])
        let earlier = proposal(12)!, later = proposal(32)!
        precondition(earlier.moved == [clips[1].id] && later.moved == [clips[2].id])
        precondition(earlier.replacement.stripSwitches == [12, 38] && later.replacement.stripSwitches == [32, 38])
        precondition(earlier.replacement.openingServeTime == 12 && later.replacement.openingServeTime == 32)
        precondition(original == board)
        for change in [earlier, later] {
            board.games[1] = change.replacement
            precondition(board.games[1].openingServer == .right && board.awards == original.awards)
            precondition(board.score(at: 33).left == (change == earlier ? 1 : 0))
            precondition(board.score(at: 33).right == (change == earlier ? 1 : 0))
        }
        print("Moving game starts preserves manual times, reasons, service and strip switches")
    }

    private static func checkListNumbering() {
        let clips = (0..<23).map { index in
            Rally(start: Double(index * 10), end: Double(index * 10 + 6), score: 0, impulseCount: 0)
        }
        let original = RallyListRow.numbered(clips)
        let filtered = original.filter { [2, 8, 13, 14, 20].contains($0.number) }
        precondition(filtered.map(\.number) == [2, 8, 13, 14, 20])
        precondition(filtered[2].id == original[12].id && filtered[2].rally.id == clips[12].id)
        let all = Set(original.dropLast().map { $0.rally.id })
        func anchor(_ selected: Int?, hover: Int? = nil, active: Int? = nil,
                    rows: [RallyListRow] = original, available: Set<UUID> = all) -> UUID? {
            RallyListRow.toolAnchor(in: rows, available: available,
                                    selected: selected.map { clips[$0 - 1].id }, activeAfter: active,
                                    hovered: hover.map { original[$0 - 1].id })
        }
        precondition(anchor(13) == clips[12].id && anchor(23) == clips[21].id)
        precondition(anchor(13, hover: 10) == clips[9].id && anchor(nil, hover: 10) == clips[9].id)
        precondition(anchor(nil, active: 12) == clips[11].id)
        precondition(anchor(nil, hover: 14, active: 12) == clips[13].id)
        precondition(anchor(13, hover: 10, available: []) == nil)
        let neighbours: Set<UUID> = [clips[12].id]
        precondition(anchor(8, rows: filtered, available: neighbours) == nil)
        precondition(anchor(14, hover: 8, rows: filtered, available: neighbours) == clips[12].id)
        precondition(anchor(nil, active: 0) == nil && anchor(nil, active: 23) == nil)
        print("Rally list selection, hover priority, draft and filtered neighbours passed")
        // A split can retain the scored ID on either half. Shifting a surviving
        // rally must invalidate its old row, not its score or selection ID.
        for index in [12, 13] {
            var changed = clips
            let gap = clips[index].start - 3
            changed.insert(Rally(start: gap, end: gap + 2, score: 0, impulseCount: 0), at: index)
            let rows = RallyListRow.numbered(changed)
            precondition(rows.map(\.number) == Array(1...24) && Set(rows.map(\.id)).count == 24)
            precondition(RallyListRow.toolAnchor(in: rows, available: all, selected: clips[1].id,
                                                  activeAfter: nil, hovered: original[15].id) == clips[1].id)
            for i in clips.indices {
                let current = rows[i < index ? i : i + 1]
                precondition(current.rally.id == original[i].rally.id)
                precondition((current.id == original[i].id) == (i < index))
            }
            changed.remove(at: index)
            precondition(RallyListRow.numbered(changed).map(\.id) == original.map(\.id))
        }
    }

    private static func checkSplitPreview() {
        let clip = Rally(start: 10, end: 18, score: 0, impulseCount: 0)
        let point = PointAward(id: clip.id, time: 12, winner: .left, automatic: false, timingEdited: true)
        for cut in [10, 10.1, 17.9, 18, Double.nan] {
            precondition(StudioModel.TwoRallyPreview(clip: clip, cut: cut, award: point) == nil)
        }
        let draft = StudioModel.TwoRallyPreview(clip: clip, cut: 13, award: point)!
        precondition(draft.first == AnalysisRange(start: 10, end: 13))
        precondition(draft.second == AnalysisRange(start: 13, end: 18))
        // Both split handles start at the chosen cut, not either outer edge.
        let cut = draft.placingCut(at: 14)
        precondition(cut.originalEdge(first: true) == 13 && cut.originalEdge(first: false) == 13)
        let left = JunctionMotion(origin: cut.firstEnd, limits: cut.edgeRange(first: true), scale: 100)
        let right = JunctionMotion(origin: cut.secondStart, limits: cut.edgeRange(first: false), scale: 100)
        precondition(left.stepped(1, by: 0.04) == 14 && right.stepped(-1, by: 0.04) == 14)
        let edited = cut.moving(first: true, to: left.stepped(-1, by: 0.04))
            .moving(first: false, to: right.stepped(1, by: 0.04))
        precondition(edited.firstEnd == 13.96 && edited.secondStart == 14.04 && edited.award == point)
        let restored = edited.moving(first: true, to: edited.originalEdge(first: true))
            .moving(first: false, to: edited.originalEdge(first: false))
        precondition(restored == draft)
        precondition(draft.originalIsFirst && clip.pointTime > draft.cut)
        precondition(!StudioModel.TwoRallyPreview(clip: clip, cut: 12, award: point)!.originalIsFirst)
        let trimmed = draft.moving(first: true, to: 12).moving(first: false, to: 15)
        precondition(trimmed.removesPoint && trimmed.skipped == 3)
        precondition(trimmed.first.end == 12 && trimmed.second.start == 15)
        precondition(trimmed.moving(first: true, to: 16).firstEnd == 15)
        let touching = trimmed.moving(first: false, to: 10)
        precondition(touching.skipped == 0 && !touching.removesPoint && !touching.originalIsFirst)
        precondition(trimmed.moving(first: true, to: 9).firstEnd == clip.start + Rally.minimumLength)
        precondition(trimmed.moving(first: false, to: 20).secondStart == clip.end - Rally.minimumLength)
        precondition(trimmed.moving(first: true, to: .nan) == trimmed)
        precondition(trimmed.splitScoreTrack == nil)
        let front = trimmed.keepingSplitPoint(first: true).movingSplitPoint(to: 11.2)
        let back = front.keepingSplitPoint(first: false).movingSplitPoint(to: 16.25)
        precondition(front.originalIsFirst && !back.originalIsFirst && !front.removesPoint && !back.removesPoint)
        precondition(back.keepingSplitPoint(first: true).splitScoreTrack?.point.time == 11.2)
        precondition(front.moving(first: true, to: 10).firstEnd > 11.2)
        precondition(back.moving(first: false, to: 18).secondStart <= 16.25)
        precondition(front.placingCut(at: 10).firstEnd > 11.2 && back.placingCut(at: 18).secondStart <= 16.25)
        precondition(front.movingSplitPoint(to: 17).splitScoreTrack!.point.time < front.firstEnd)
        precondition(back.movingSplitPoint(to: 10).splitScoreTrack!.point.time == back.secondStart)
        precondition(back.movingSplitPoint(to: .nan) == back)
        precondition(draft.keepingSplitPoint(first: false).keepingSplitPoint(first: true).splitScoreTrack?.point == point)
        let unscored = StudioModel.TwoRallyPreview(clip: clip, cut: 13, award: nil)!
        precondition(unscored.keepingSplitPoint(first: false) == unscored && unscored.splitScoreTrack == nil)
        let win = StrokeReview(stroke: .third, scenario: "拉球得分").atPosition(.forehand)
        let both = unscored.recordingSplitPoint(first: true, winner: .left, player: .left, reason: win)
            .recordingSplitPoint(first: false, winner: .right, player: .left, reason: nil)
        precondition(both.newScoreTrack(first: true)!.point.id != both.newScoreTrack(first: false)!.point.id)
        precondition(both.movingNewScore(first: true, to: .nan) == both)
        precondition(both.movingNewScore(first: true, to: 17).newScoreTrack(first: true)!.point.time < both.firstEnd)
        precondition(both.movingNewScore(first: false, to: 9).newScoreTrack(first: false)!.point.time == both.secondStart)
        precondition(both.clearingNewScore(first: true).clearingNewScore(first: false) == unscored)
        precondition(trimmed.recordingSplitPoint(first: false, winner: .left, player: .left, reason: win) == trimmed)
        precondition(front.recordingSplitPoint(first: true, winner: .left, player: .left, reason: win) == front)
        precondition(front.recordingSplitPoint(first: false, winner: .right, player: .left, reason: win) == front)

    }

    private static func checkSplit(_ model: StudioModel, clip: Rally, other: Rally) async throws {
        let saved = model.rallies
        let board = model.scoreboard
        let cut = clip.start + clip.duration / 2
        model.select(clip, at: cut)
        let draft = model.splitPreview(at: cut)!
        model.select(other)
        precondition(!model.confirmSplit(draft))
        model.select(clip)
        let playback = draft.moving(first: true, to: clip.start + 0.8).moving(first: false, to: clip.end - 0.8)
        model.previewPair(playback, part: .both)
        var sawFirst = false, sawSecond = false
        for _ in 0..<300 {
            try await Task.sleep(for: .milliseconds(20))
            let time = model.player.currentTime().seconds
            if model.player.rate > 0 {
                precondition(time < playback.firstEnd || time >= playback.secondStart - 0.001,
                             "Unexpected playback at \(time) in gap \(playback.firstEnd)...\(playback.secondStart)")
                if time < playback.firstEnd { sawFirst = true }
                else { sawSecond = true }
            } else if sawSecond { break }
        }
        precondition(sawFirst && sawSecond && abs(model.player.currentTime().seconds - clip.end) < 0.01)
        precondition(model.rallies == saved && model.scoreboard == board && model.selection == clip)
        for first in [true, false] {
            model.moveRallyScore(clip, to: cut + (first ? -0.4 : 0.4))
            let adjusted = model.scoreboard
            let initial = model.splitPreview(at: cut)!
            let conflict = initial.moving(first: true, to: cut - 0.6).moving(first: false, to: cut + 0.6)
            precondition(conflict.removesPoint && !model.confirmSplit(conflict))
            precondition(model.rallies == saved && model.scoreboard == adjusted)
            let relocated = conflict.keepingSplitPoint(first: !first).movingSplitPoint(to: cut + (first ? 0.7 : -0.8))
            let track = relocated.splitScoreTrack!
            let projected = model.splitPlayback(relocated)!
            precondition(track.point.time >= track.range.start && track.point.time < track.range.end)
            precondition(model.rallies == saved && model.scoreboard == adjusted)
            precondition(model.confirmSplit(relocated))
            precondition(model.scoreboard == projected.board && model.rallies == projected.rallies)
            let retained = model.rallies.first { $0.id == clip.id }!
            precondition((retained.start == clip.start) == !first)
            precondition(model.scoreboard.award(for: retained) == track.point && track.point.timingEdited)
            precondition(track.point.winner == initial.award!.winner && track.point.strokeReviews == initial.award!.strokeReviews)
            precondition(model.scoreboard.award(for: model.selection!) == nil)
            precondition(model.scoreboard.awards.filter { $0.id != clip.id } == board.awards.filter { $0.id != clip.id })
            precondition(model.rallies.filter { $0.id != clip.id && $0.id != projected.added.id } == saved.filter { $0.id != clip.id })
            precondition(!model.confirmSplit(relocated))
            model.undoEdit()
            precondition(model.rallies == saved && model.scoreboard == adjusted)
            let player = adjusted.markedPlayer ?? .left
            let winner = first && adjusted.markedPlayer != nil ? player : player.opposite
            let entry = StrokeReview(stroke: .third, scenario: winner == player ? "拉球得分" : "拉球失误")
                .atPosition(first ? .forehand : .backhand)
            let time = cut + (first ? -1.1 : 1.1)
            let solo = relocated.recordingSplitPoint(first: first, winner: winner, player: player, reason: nil)
                .movingNewScore(first: first, to: time)
            let both = solo.recordingSplitPoint(first: first, winner: winner, player: player, reason: entry)
            let extra = both.newScoreTrack(first: first)!
            precondition(extra.point.time == time && extra.point.id == both.addedID && !extra.point.automatic)
            precondition(extra.point.strokeReviews?[player.rawValue] == entry && both.splitScoreTrack == track)
            precondition(both.clearingNewScore(first: first) == relocated)
            let moved = both.moving(first: first, to: first ? clip.start : clip.end)
            precondition(moved.firstEnd > (first ? time : track.point.time) && moved.secondStart <= (first ? track.point.time : time))
            let dual = model.splitPlayback(both)!
            precondition(model.scoreboard == adjusted && model.rallies == saved)
            precondition(dual.board.award(for: dual.added) == extra.point)
            precondition(model.confirmSplit(both) && !model.confirmSplit(both))
            precondition(model.scoreboard == dual.board && model.rallies == dual.rallies)
            let rows = RallyListRow.numbered(model.visibleRallies)
            let left = rows.first { $0.rally.id == (first ? extra.point.id : clip.id) }!
            let right = rows.first { $0.rally.id == (first ? clip.id : extra.point.id) }!
            precondition(right.number == left.number + 1 && left.id != right.id)
            precondition(left.rally.start == clip.start && right.rally.end == clip.end)
            precondition(model.scoreboard.award(for: retained) == track.point)
            precondition(model.scoreboard.awards.filter { $0.id != extra.point.id } == projected.board.awards)
            precondition(model.rallies == projected.rallies)
            model.undoEdit()
            precondition(model.rallies == saved && model.scoreboard == adjusted)
            let preview = initial.moving(first: true, to: cut - 0.2).moving(first: false, to: cut + 0.2)
            precondition(preview.originalIsFirst == first)
            if adjusted != board { precondition(!model.confirmSplit(draft)) }
            model.seek(to: clip.end - 0.1)
            precondition(model.rallies == saved && model.confirmSplit(preview))
            let kept = model.rallies.first { $0.id == clip.id }!
            let added = model.selection!
            precondition(kept.isBoundaryConfirmed && added.isBoundaryConfirmed && added.id != clip.id)
            let pair = [kept, added].sorted { $0.start < $1.start }
            precondition(pair[0].start == clip.start && pair[0].end == cut - 0.2)
            precondition(pair[1].start == cut + 0.2 && pair[1].end == clip.end)
            precondition((kept == pair[0]) == first && model.scoreboard == adjusted)
            precondition(model.rallies.filter { $0.id != added.id && $0.id != clip.id } == saved.filter { $0.id != clip.id })
            model.undoEdit()
            precondition(model.rallies == saved && model.scoreboard == adjusted)
            if adjusted != board { model.undoEdit() }
            precondition(model.rallies == saved && model.scoreboard == board)
        }
        print("Split gap playback, score conflict, stale draft, manual points on both sides, undo passed")
    }

    static func checkPictureStars(_ model: StudioModel) throws {
        guard let clip = model.visibleRallies.first(where: { !$0.excludedAsDuplicate && $0.highlightReview == nil })
        else { return }
        let saved = model.rallies, board = model.scoreboard
        model.setRallyRating(5, for: clip.id)
        let rated = model.rallies
        for (double, expected) in [(false, 1), (true, 2), (true, 0)] {
            model.togglePictureHighlight(clip.id, double: double)
            let result = model.rallies.first { $0.id == clip.id }!
            let decoded = try JSONDecoder().decode(Rally.self, from: JSONEncoder().encode(result))
            precondition(decoded.highlightStars == expected && decoded.starRating == 5)
            precondition(result.included == clip.included && result.start == clip.start && result.end == clip.end)
            precondition(model.scoreboard == board)
        }
        precondition(model.rallies == rated)
        for _ in 0..<4 { model.undoEdit() }
        precondition(model.rallies == saved && model.scoreboard == board)
    }

    private static func checkPictureService(_ model: StudioModel) {
        let saved = model.rallies, board = model.scoreboard
        let turns = board.serviceTurns(in: model.visibleRallies)
        let playable = model.visibleRallies.filter {
            !$0.excludedAsDuplicate && !board.isNonPoint($0) && !board.isNoServeSegment($0)
        }
        // Confirming a projected second serve must not give this side a third.
        let second = playable.first { turns[$0.id]?.numberInRun == 2 && turns[$0.id]?.isConfirmed(for: $0) == false }
        guard let clip = second ?? playable.first else { return }
        model.select(clip, at: (clip.start + clip.end) / 2)
        let turn = turns[clip.id]
        if let turn {
            let confirmed = model.setPictureServer(turn.player, for: clip)
            precondition(confirmed == !turn.isConfirmed(for: clip))
            let current = model.selection!
            let after = board.serviceTurns(in: model.visibleRallies)[current.id]
            precondition(after?.isConfirmed(for: current) == true && after?.numberInRun == turn.numberInRun)
            precondition(!model.setPictureServer(turn.player, for: current))
            if confirmed { model.undoEdit() }
            precondition(saved == model.rallies)
        }
        let side = turn?.player.opposite ?? .left
        precondition(model.setPictureServer(side, for: clip))
        precondition(!model.setPictureServer(side.opposite, for: clip)) // stale copy
        let changed = model.selection!
        precondition(changed.id == clip.id && changed.start == clip.start && changed.end == clip.end)
        precondition(model.scoreboard == board && model.scoreboard.serviceTurns(in: model.visibleRallies)[clip.id]?.player == side)
        precondition(model.rallies.filter { $0.id != clip.id } == saved.filter { $0.id != clip.id })
        if let other = model.visibleRallies.first(where: { $0.id != clip.id }) {
            precondition(!model.setPictureServer(side, for: other))
        }
        model.undoEdit()
        precondition(model.rallies == saved && model.scoreboard == board)
        print("Picture server, stale input, score protection and undo passed")
    }

    private static func checkGapService(_ model: StudioModel, gap: AnalysisRange) {
        let saved = model.rallies, board = model.scoreboard, game = model.reviewGame
        let rows = model.visibleRallies
        for rule in [RaceService.everyTwo, .eachPoint, .everyFive, .manual] {
            model.setServiceRule(rule, for: game)
            let expected = model.scoreboard.serviceTurns(in: model.visibleRallies)[rows[1].id]
            model.setServer(.right, for: rows[1])
            let before = model.rallies, beforeBoard = model.scoreboard
            let prior = beforeBoard.serviceTurns(in: model.visibleRallies)
            var draft = StudioModel.InsertionDraft()
            let automatic = model.insertionPlayback(in: gap, draft: draft)!
            precondition(automatic.added.id == draft.id && automatic.added.serverOverride == nil)
            if rule != .manual, beforeBoard.opener(for: game) != nil, rows[1].serverOverride == nil {
                precondition(automatic.service.current?.player == expected?.player)
            }
            draft.server = .left
            if rule.rawValue > 1 {
                draft.lastServe = true
                let last = model.insertionPlayback(in: gap, draft: draft)!
                precondition(last.service.current?.numberInRun == rule.rawValue && last.service.next?.player == .right)
                draft.lastServe = false
            }
            let preview = model.insertionPlayback(in: gap, draft: draft)!
            precondition(preview.service.current?.player == .left)
            precondition(preview.service.next?.player == (rule.rawValue > 1 ? .left : .right))
            precondition(model.rallies == before && model.scoreboard == beforeBoard)
            draft.server = nil
            precondition(model.insertionPlayback(in: gap, draft: draft)?.added == automatic.added)
            draft.server = .left
            precondition(model.confirmInsertion(in: gap, draft: draft))
            precondition(model.rallies == preview.rallies && model.scoreboard == beforeBoard)
            let turns = model.scoreboard.serviceTurns(in: model.visibleRallies)
            precondition(turns[rows[0].id]?.player == prior[rows[0].id]?.player)
            precondition(turns[rows[1].id]?.player == preview.service.next?.player)
            if rule != .manual {
                precondition(turns[rows[1].id]?.supersedesEarlierEdit == true)
                precondition(turns[rows[2].id]?.player == (rule == .everyTwo ? .right : .left))
            }
            precondition(model.rallies.filter { $0.id != draft.id } == before)
            precondition(!model.confirmInsertion(in: gap, draft: draft))
            model.undoEdit()
            precondition(model.rallies == before && model.scoreboard == beforeBoard)
            model.undoEdit()
            if game.serviceRule != rule { model.undoEdit() }
            precondition(model.rallies == saved && model.scoreboard == board)
        }
        print("Gap service: preview, one/two/five/manual, last serve, downstream correction and undo passed")
    }

    private static func checkGapScoring(_ model: StudioModel, review: StudioModel.JunctionReview, gap: AnalysisRange) {
        let saved = model.rallies, board = model.scoreboard
        var pending = review
        pending.draft = review.draft.moving(first: true, to: gap.start + 0.05)
        let range = AnalysisRange(start: gap.start + 0.1, end: gap.end - 0.05)
        let time = range.start + range.duration * 0.6
        let player = board.markedPlayer ?? .left
        var draft = StudioModel.InsertionDraft()
        let initial = model.gapScore(in: range, draft: draft, winner: player.opposite, reason: nil)!
        let moved = initial.moving(to: time, in: range)
        precondition(moved.moving(to: .nan, in: range) == moved)
        precondition(moved.moving(to: gap.end, in: range).point.time < range.end)
        let reason = StrokeReview(stroke: .third, scenario: "拉球失误").atPosition(.backhand)
        draft.score = moved
        let score = model.gapScore(in: range, draft: draft, winner: player.opposite, reason: reason)!
        precondition(score.point.time == time && score.origin == initial.origin && score.point.id == initial.point.id)
        precondition(score.point.strokeReviews?[player.rawValue] == reason && !score.point.automatic)
        let limits = RallyTrimLimits(original: range, available: gap, scoreTime: time)
        precondition(limits.moving(start: true, to: range.end).start <= time)
        precondition(limits.moving(start: false, to: range.start).end > time)
        draft.score = score
        draft.server = player
        let preview = model.insertionPlayback(in: range, draft: draft, from: pending)!
        precondition(preview.board.award(for: preview.added) == score.point)
        precondition(preview.added.id == draft.id && preview.added.serverOverride == player)
        precondition(preview.service.current?.player == player)
        precondition(model.rallies == saved && model.scoreboard == board)
        precondition(!model.confirmInsertion(in: AnalysisRange(start: gap.start - 0.1, end: range.end), draft: draft))
        model.seek(to: time)
        model.adjustScore(left: player == .left, by: 1)
        precondition(!model.confirmInsertion(in: range, draft: draft))
        model.undoEdit()
        precondition(model.scoreboard == board)
        for source in [nil, pending] {
            precondition(model.confirmInsertion(in: range, draft: draft, from: source))
            precondition(model.rallies == preview.rallies && model.scoreboard == preview.board)
            precondition(model.rallies.filter { $0.id != score.point.id } == saved)
            precondition(model.scoreboard.awards.filter { $0.id != score.point.id } == board.awards)
            precondition(!model.confirmInsertion(in: range, draft: draft))
            if let source {
                let resumed = source.resuming(after: preview.added, in: model)!
                precondition(resumed.draft.firstEnd == pending.draft.firstEnd)
            }
            model.undoEdit()
            precondition(model.rallies == saved && model.scoreboard == board)
        }
        print("Gap score preview, hand, time, junction drafts, conflict, commit and undo passed")
    }

    private static func checkJunctionRepair(_ model: StudioModel, groups: [StudioModel.JunctionReview.Group]) {
        let saved = model.rallies, board = model.scoreboard
        var review = StudioModel.JunctionReview(groups: groups, index: 1)
        let first = groups[0].draft, next = groups[1].draft
        review.draft = next.moving(first: true, to: next.firstEnd + 0.1)
        precondition(review.move(to: 0, in: model))
        let gap = AnalysisRange(start: first.firstEnd, end: first.secondStart)
        precondition(first.originalEdge(first: true) == gap.start && first.originalEdge(first: false) == gap.end)
        let startRail = RallyTrimLimits(original: gap, available: gap)
        var start = JunctionMotion(origin: gap.start, limits: startRail.edgeRange(start: true), scale: 100)
        start.drag(x: 9, down: 0, snap: true, events: [TimelineEvent(time: gap.start + 0.1, kind: .strike)])
        let shifted = startRail.moving(start: true, to: start.time)
        let endRail = RallyTrimLimits(original: shifted, available: gap)
        let end = JunctionMotion(origin: gap.end, limits: endRail.edgeRange(start: false), scale: 100)
        let inset = endRail.moving(start: false, to: end.stepped(-1, by: 0.04))
        precondition(inset.start == gap.start + 0.1 && inset.end == gap.end - 0.04)
        let reset = RallyTrimLimits(original: inset, available: gap).moving(start: true, to: gap.start)
        precondition(RallyTrimLimits(original: reset, available: gap).moving(start: false, to: gap.end) == gap)
        precondition(model.rallies == saved && model.scoreboard == board)
        precondition(model.insertionGap(for: review) == gap)
        checkGapService(model, gap: gap)
        checkGapScoring(model, review: review, gap: gap)
        precondition(!model.confirmInsertion(in: AnalysisRange(start: gap.start - 0.1, end: gap.end), draft: .init(), from: review))
        precondition(model.rallies == saved && model.scoreboard == board)
        review.draft = first.moving(first: true, to: gap.end)
        precondition(model.insertionGap(for: review) == nil && !model.confirmInsertion(in: gap, draft: .init(), from: review))
        review.draft = first.moving(first: true, to: gap.start + 0.1)
        let bounds = AnalysisRange(start: gap.start + 0.15, end: gap.end - 0.1)
        precondition(model.confirmInsertion(in: bounds, draft: .init(), from: review))
        let added = model.selection!
        precondition(added.start == bounds.start && added.end == bounds.end && model.scoreboard == board)
        precondition(model.rallies.count == saved.count + 1 && !model.confirmInsertion(in: bounds, draft: .init(), from: review))
        precondition(model.rallies.filter { $0.id != added.id } == saved)
        let repaired = review.resuming(after: added, in: model)!
        precondition(repaired.draft.clip.id == first.clip.id && repaired.draft.following == added)
        precondition(repaired.draft.firstEnd == gap.start + 0.1)
        precondition(repaired.groups[2].draft == review.groups[1].draft)
        let ids: Set<UUID> = [added.id, next.clip.id]
        let joined = model.mergeRallies(ids)!
        precondition(joined.start == added.start && joined.end == next.clip.end && model.scoreboard == board)
        var second = repaired
        precondition(second.move(to: 1, in: model) == false) // Old pair no longer exists.
        model.undoEdit()
        precondition(second.move(to: 1, in: model))
        let preview = model.mergePreview(ids)!
        let boundsToMerge = AnalysisRange(start: added.start + 0.04, end: next.clip.end - 0.04)
        let track = model.mergeTrack(for: preview)!
        let invalid = AnalysisRange(start: track.start - 0.1, end: next.clip.end)
        precondition(model.confirmMerge(preview, bounds: invalid) == nil)
        let point = board.award(for: next.clip)
        if let point {
            precondition(model.confirmMerge(preview, bounds: AnalysisRange(start: added.start, end: point.time)) == nil)
        }
        precondition(model.rallies.contains(added) && model.scoreboard == board)
        let merged = model.confirmMerge(preview, bounds: boundsToMerge)!
        precondition(merged.start == boundsToMerge.start && merged.end == boundsToMerge.end)
        precondition(model.scoreboard.award(for: merged) == point)
        precondition(model.confirmMerge(preview, bounds: boundsToMerge) == nil)
        let continued = second.resuming(after: merged, in: model)!
        precondition(continued.draft.clip == merged && continued.draft.firstEnd == merged.end)
        precondition(!continued.draft.hasChanges && model.scoreboard == board)
        model.undoEdit()
        model.undoEdit()
        precondition(model.rallies == saved && model.scoreboard == board)
        print("Junction insert, merge, preserved neighbouring draft, score protection and undo passed")
    }

    private static func checkJunctionService(_ model: StudioModel, groups: [StudioModel.JunctionReview.Group]) {
        let saved = model.rallies, board = model.scoreboard
        let rows = model.visibleRallies
        let target = rows[1]
        let initial = board.serviceTurns(in: rows)
        let newServer = initial[target.id]?.player.opposite ?? .right
        for side in [0, 1] {
            var review = StudioModel.JunctionReview(groups: groups, index: 0)
            review.draft = review.draft.moving(first: false, to: target.start - 0.1)
            precondition(review.move(to: 1, in: model))
            review.draft = review.draft.moving(first: true, to: target.end + 0.1)
            precondition(review.move(to: side, in: model))
            var stale = review
            precondition(!review.changeServer(newServer, for: rows[side == 0 ? 2 : 0].id, in: model))
            precondition(review.changeServer(newServer, for: target.id, in: model))
            precondition(!stale.changeServer(.left, for: target.id, in: model))
            let updated = model.visibleRallies
            let turns = model.scoreboard.serviceTurns(in: updated)
            precondition(updated[1].serverOverride == newServer && turns[target.id]?.player == newServer)
            precondition(initial[rows[0].id]?.player == turns[rows[0].id]?.player)
            precondition(model.rallies.filter { $0.id != target.id } == saved.filter { $0.id != target.id })
            precondition(updated[1].start == target.start && updated[1].end == target.end && model.scoreboard == board)
            precondition(review.index == side && review.groups[0].draft.secondStart == target.start - 0.1)
            precondition(review.groups[1].draft.firstEnd == target.end + 0.1 && model.selectedID == nil)
            precondition(review.move(to: 1 - side, in: model) && review.undoLastAction(in: model))
            precondition(review.index == side && review.draft == stale.draft && model.rallies == saved)
        }

        // Arrange a downstream correction first. An earlier, newer edit must
        // re-anchor the run without rewriting the later rally or its score.
        let game = model.reviewGame
        for rule in [RaceService.everyTwo, .eachPoint, .manual] {
            let changed = game.serviceRule != rule
            model.setServiceRule(rule, for: game)
            var review = StudioModel.JunctionReview(groups: groups, index: 0)
            precondition(review.changeServer(.right, for: target.id, in: model))
            let later = model.visibleRallies[1]
            precondition(review.changeServer(.left, for: rows[0].id, in: model))
            let turns = model.scoreboard.serviceTurns(in: model.visibleRallies)
            precondition(turns[rows[0].id]?.player == .left && model.visibleRallies[1] == later)
            precondition(turns[target.id]?.player == (rule == .everyTwo ? .left : .right))
            if rule != .manual {
                precondition(turns[rows[2].id]?.player == (rule == .everyTwo ? .right : .left))
                precondition(turns[target.id]?.supersedesEarlierEdit == true)
            }
            precondition(review.undoLastAction(in: model))
            model.undoEdit()
            if changed { model.undoEdit() }
            precondition(model.rallies == saved && model.scoreboard == board)
        }
        print("Junction server on either side, two/one/manual rotation, later overrides, drafts and undo passed")
    }

    private static func checkJunctionMotion() {
        var m = JunctionMotion(origin: 2, limits: 1...3, scale: 100)
        let events = [
            TimelineEvent(time: 2.21, kind: .strike, status: .excluded),
            TimelineEvent(time: 2.21, kind: .tableExit, status: .uncertain),
            TimelineEvent(time: 2.21, kind: .impact),
            TimelineEvent(time: 2.23, kind: .bounce),
            TimelineEvent(time: 2.24, kind: .strike)
        ]
        m.drag(x: 2, down: 0, snap: true, events: events)
        precondition(m.time == 2 && m.event == nil)
        m.drag(x: 21, down: 0, snap: true, events: events)
        precondition(m.time == 2.23 && m.event == .bounce)
        m.drag(x: 21, down: 88, snap: true, events: events)
        precondition(m.time == 2.23)
        m.drag(x: 26, down: 88, snap: true, events: events)
        precondition(abs(m.time - 2.24) < 1e-9 && m.event == nil)
        m.drag(x: 25, down: 0, snap: false, events: events)
        precondition(abs(m.time - 2.23) < 1e-9 && m.event == nil)
        m.drag(x: 130, down: 0, snap: true, events: [TimelineEvent(time: 3.01, kind: .long)])
        precondition(m.time == 3 && m.event == nil)
        precondition(m.stepped(1, by: 0.04) == 2.04 && m.stepped(-40, by: 0.04) == 1)
        precondition(JunctionMotion.wheelDelta(horizontal: 3, vertical: 6, inverted: true) == nil)
        precondition(JunctionMotion.wheelDelta(horizontal: 10, vertical: 2, inverted: false) == -10)
        precondition(JunctionMotion.wheelDelta(horizontal: 10, vertical: 2, inverted: true) == 10)
    }

    private static func checkRallyEndScores() {
        let a = Rally(start: 10, end: 14, score: 0, impulseCount: 2)
        let b = Rally(start: 14, end: 18, score: 0, impulseCount: 2)
        var board = Scoreboard(format: .raceTo60, onlyConfirmedPoints: true)
        board.games.append(GameMark(start: 9, resumePoints: GamePoints(left: 20, right: 18)))
        board.games.append(GameMark(start: 18, resumePoints: GamePoints(left: 30, right: 25)))
        func result(_ clip: Rally) -> Scoreboard.RallyEndScore {
            board.rallyEndScore(for: clip, changes: board.allChanges)
        }
        board.setWinner(.right, for: b, automatic: false)
        let before = result(b)
        precondition(result(a).status == .missing && before.digits == "0:1")
        board.setWinner(.left, for: a, automatic: false)
        precondition(result(a).digits == "1:0" && result(b).digits == "1:1")
        board.setWinner(.left, for: b, automatic: false)
        precondition(result(a).digits == "1:0" && result(b).digits == "2:0")
        board.toggleStripOrder(in: 9, at: 14)
        precondition(result(a).first == .left && result(b).first == .right && result(b).digits == "0:2")
        board.removeAward(a.id)
        board.setWinner(.right, for: a, automatic: true)
        precondition(result(a).status == .pending && result(a).digits == "0:0")
        board.onlyConfirmedPoints = false
        precondition(result(a).digits == "0:1" && result(a).status == .pending)
        board.markServiceLet(a)
        precondition(result(a).status == .letServe && result(a).digits == "0:0")
        board = Scoreboard()
        board.openingScore = MatchScore(left: 3, right: 2)
        board.adjustPoint(for: .right, by: 1, at: 14)
        precondition(result(a).digits == "3:2" && result(a).status == .missing)
        precondition(result(b).digits == "3:3" && result(b).status == .recorded)
        let manual = RallyListScores(board: board, rallies: [a,b], game: board.games[0])
        precondition(manual.after(a) == nil && manual.after(b) == GamePoints(left: 3, right: 3))
        board = Scoreboard(format: .raceTo60, onlyConfirmedPoints: false)
        board.games.append(GameMark(start: 9, resumePoints: GamePoints(left: 20, right: 18)))
        board.setWinner(.left, for: a, automatic: true)
        board.setWinner(.right, for: b, automatic: false)
        board.toggleStripOrder(in: 9, at: 14)
        func listScores() -> RallyListScores {
            RallyListScores(board: board, rallies: [a,b], game: board.games[1])
        }
        precondition(listScores().after(a) == nil && listScores().after(b) == GamePoints(left: 0, right: 1))
        board.setWinner(.left, for: a, automatic: false)
        let original = board
        let rows = listScores()
        precondition(rows.after(a) == GamePoints(left: 1, right: 0))
        precondition(rows.after(b) == GamePoints(left: 1, right: 1) && board == original)
        board.setWinner(.right, for: a, automatic: false)
        precondition(listScores().after(b) == GamePoints(left: 0, right: 2))
        board.markServiceLet(a)
        precondition(listScores().after(a) == nil && listScores().after(b) == GamePoints(left: 0, right: 1))
        print("Rally list: manual points, strip order, confirmed-only segment scores and backfill passed")
        print("Junction scores, backfill, swaps, new segments, manual points, pending and lets passed")
    }

    private static func checkJunctionScoring(_ model: StudioModel, groups: [StudioModel.JunctionReview.Group]) {
        let saved = model.rallies, board = model.scoreboard
        let base = StudioModel.JunctionReview(groups: groups, index: 0)
        let gap = AnalysisRange(start: base.draft.firstEnd, end: base.draft.secondStart)
        precondition(model.confirmInsertion(in: gap, draft: .init(), from: base))
        let clip = model.selection!, inserted = model.rallies
        model.selectedID = nil
        let player = board.markedPlayer ?? .left
        let lost = StrokeReview(stroke: .third, scenario: "拉球失误", position: .backhand)
        let won = StrokeReview(stroke: .third, scenario: "拉球得分", position: .forehand)
        for side in [0, 1] {
            var review = base.resuming(after: clip, in: model)!
            review.draft = review.draft.moving(first: true, to: gap.start - 0.1)
            precondition(review.move(to: 1, in: model))
            review.draft = review.draft.moving(first: false, to: gap.end + 0.1)
            precondition(review.move(to: side, in: model))
            let original = review
            let unscored = board.rallyEndScore(for: clip, changes: board.allChanges)
            precondition(unscored.status == .missing)
            let winner = side == 0 || board.markedPlayer == nil ? player.opposite : player
            let reason = winner == player ? won : lost
            let choice = PicturePointDraft(clipID: clip.id, winner: winner, player: player)
            let wrong = PicturePointDraft(clipID: clip.id, winner: winner.opposite, player: board.markedPlayer ?? winner)
            precondition(!review.recordPoint(choice, reason: winner == player ? lost : won, in: model))
            precondition(review.recordPoint(choice, reason: side == 0 ? nil : reason, in: model))
            guard let point = model.scoreboard.award(for: clip) else { preconditionFailure() }
            precondition(model.selectedID == nil && model.rallies == inserted && review.index == side)
            let updated = model.scoreboard.rallyEndScore(for: clip, changes: model.scoreboard.allChanges)
            precondition(updated.status == .recorded && updated.digits != unscored.digits)
            precondition(point.winner == winner && !point.automatic && model.scoreboard.awards.count == board.awards.count + 1)
            precondition(point.strokeReviews?[player.rawValue] == (side == 0 ? nil : reason))
            precondition(review.groups[0].draft.followingAward == point && review.groups[1].draft.award == point)
            precondition(review.groups[0].draft.firstEnd == gap.start - 0.1 && review.groups[1].draft.secondStart == gap.end + 0.1)
            // Correct the same point from either side of a seam, without committing any trims.
            var correction = review
            let scored = model.scoreboard
            let later = review.groups[1].draft.following!
            let prior = review.groups[0].draft.clip
            func result(_ clip: Rally, on board: Scoreboard) -> Scoreboard.RallyEndScore {
                board.rallyEndScore(for: clip, changes: board.allChanges)
            }
            precondition(correction.reverseWinner(point, in: model))
            let corrected = model.scoreboard
            let reversed = corrected.award(for: clip)!
            precondition(reversed.winner == winner.opposite && reversed.time == point.time && !reversed.automatic)
            precondition(reversed.timingEdited == point.timingEdited && reversed.strokeReviews == nil)
            precondition(corrected.awards.filter { $0.id != clip.id } == board.awards)
            precondition(result(prior, on: corrected) == result(prior, on: scored))
            precondition(result(later, on: corrected) != result(later, on: scored))
            precondition(correction.index == side && model.selectedID == nil && model.rallies == inserted)
            precondition(correction.groups[0].draft.followingAward == reversed && correction.groups[1].draft.award == reversed)
            precondition(correction.groups[0].draft.firstEnd == gap.start - 0.1 && correction.groups[1].draft.secondStart == gap.end + 0.1)
            var staleCorrection = review
            precondition(!staleCorrection.reverseWinner(point, in: model) && !correction.reverseWinner(point, in: model))
            precondition(correction.move(to: 1 - side, in: model) && correction.undoLastAction(in: model))
            precondition(model.scoreboard == scored && correction.index == side && correction.draft == review.draft)
            // Moving the shared rally from either control must update both groups
            // without moving another point or applying either group's trims.
            var timing = review
            let track = timing.scoreTrack(for: clip.id)!
            precondition(track.point == point && track.range.start == clip.start && track.range.end == clip.end)
            precondition(track.target(-1) == clip.start && track.target(clip.end + 2) < clip.end)
            precondition(!timing.moveScore(track, to: .nan, in: model))
            precondition(!timing.moveScore(track, to: point.time, in: model))
            let requested = side == 0 ? clip.start + 0.1 : clip.end - 0.1
            precondition(timing.moveScore(track, to: requested, in: model))
            precondition(timing.scoreTrack(for: clip.id)?.origin == point.time)
            let moved = model.scoreboard.award(for: clip)!
            var expected = point
            expected.time = requested
            expected.timingEdited = true
            precondition(moved == expected && model.rallies == inserted && model.selectedID == nil)
            precondition(model.scoreboard.awards.filter { $0.id != clip.id } == board.awards)
            precondition(timing.groups[0].draft.followingAward == moved && timing.groups[1].draft.award == moved)
            precondition(timing.groups[0].draft.firstEnd == gap.start - 0.1 && timing.groups[1].draft.secondStart == gap.end + 0.1)
            precondition(!timing.moveScore(track, to: clip.start, in: model))
            precondition(timing.undoLastAction(in: model) && timing.draft == review.draft && model.scoreboard == scored)
            timing = review
            precondition(timing.move(to: 0, in: model))
            timing.draft = timing.draft.moving(first: false, to: clip.start + 0.15)
            precondition(timing.move(to: 1, in: model))
            timing.draft = timing.draft.moving(first: true, to: clip.end - 0.15)
            let trimmed = timing.scoreTrack(for: clip.id)!
            precondition(trimmed.target(clip.start) == clip.start + 0.15 && trimmed.target(clip.end) < clip.end - 0.15)
            precondition(!timing.moveScore(track, to: clip.start, in: model))
            var stale = original
            precondition(!stale.recordPoint(choice, reason: reason, in: model))
            precondition(!review.recordPoint(wrong, reason: nil, in: model))
            precondition(!review.recordPoint(choice, reason: nil, in: model))
            let edited = reason.atPosition(.forehand)
            if side == 0 {
                precondition(review.recordPoint(choice, reason: edited, in: model))
                let changed = model.scoreboard.award(for: clip)!
                precondition(changed.time == point.time && changed.winner == point.winner)
                precondition(changed.strokeReviews?[player.rawValue] == edited && model.rallies == inserted)
                precondition(review.undoLastAction(in: model) && model.scoreboard.award(for: clip) == point)
                model.undoEdit()
            } else {
                precondition(review.move(to: 0, in: model) && review.undoLastAction(in: model))
                precondition(review.index == side && review.draft == original.draft)
            }
            precondition(model.rallies == inserted && model.scoreboard == board && model.selectedID == nil)
            precondition(model.scoreboard.rallyEndScore(for: clip, changes: model.scoreboard.allChanges) == unscored)
        }
        model.undoEdit()
        model.selectedID = nil
        precondition(model.rallies == saved && model.scoreboard == board)
        print("Junction timing, scoring and winner reversal on both sides, reasons, hands, score time, stale protection, drafts and undo passed")
    }

    private static func checkJunctionDeletion(_ model: StudioModel, groups: [StudioModel.JunctionReview.Group]) {
        let saved = model.rallies, board = model.scoreboard
        let first = groups[0].draft, second = groups[1].draft
        let gap = AnalysisRange(start: first.firstEnd, end: first.secondStart)
        let base = StudioModel.JunctionReview(groups: groups, index: 0)
        precondition(base.deleting(second.following!.id, in: model) == nil)
        if first.award != nil { precondition(base.deleting(first.clip.id, in: model) == nil) }
        precondition(model.rallies == saved && model.scoreboard == board)
        precondition(model.confirmInsertion(in: gap, draft: .init(), from: base))
        let added = model.selection!
        model.selectedID = nil
        let inserted = model.rallies
        for side in [0, 1] {
            var review = base.resuming(after: added, in: model)!
            review.draft = review.draft.moving(first: true, to: first.firstEnd - 0.1)
            precondition(review.move(to: 1, in: model))
            review.draft = review.draft.moving(first: false, to: first.secondStart + 0.1)
            precondition(review.move(to: 2, in: model))
            review.draft = review.draft.moving(first: false, to: second.secondStart - 0.1)
            precondition(review.move(to: side, in: model))
            var resumed = review.deleting(added.id, in: model, confirmed: true)!.review!
            precondition(review.deleting(added.id, in: model, confirmed: true) == nil)
            precondition(model.rallies == saved && model.scoreboard == board && model.selectedID == nil)
            precondition(resumed.index == 0 && resumed.draft.clip == first.clip && resumed.draft.following == first.following)
            precondition(resumed.draft.firstEnd == first.firstEnd - 0.1 && resumed.draft.secondStart == first.secondStart + 0.1)
            precondition(resumed.groups[1].draft == review.groups[2].draft)
            precondition(resumed.move(to: 1, in: model) && resumed.undoLastAction(in: model))
            precondition(resumed.index == side && resumed.draft == review.draft && !resumed.undoLastAction(in: model))
            precondition(model.rallies == inserted && model.scoreboard == board)
        }
        model.undoEdit()
        model.selectedID = nil
        // Explicit confirmation on the disposable copy only. No other score may move.
        var edge = base.deleting(first.clip.id, in: model, confirmed: true)!.review!
        precondition(edge.draft == second && edge.groups[edge.index].number == 1)
        precondition(model.scoreboard.awards == board.awards.filter { $0.id != first.clip.id })
        precondition(edge.undoLastAction(in: model))
        precondition(model.rallies == saved && model.scoreboard == board)
        print("Both deletion buttons, new seam, drafts, first edge, score guard, stale deletion and undo passed")
    }

    private static func checkSplitInsideReview(_ model: StudioModel, groups: [StudioModel.JunctionReview.Group]) {
        let saved = model.rallies, board = model.scoreboard
        // Split the same scored rally from either adjacent group, with both
        // outer trims pending. Only the internal seam should be committed.
        for first in [false, true] {
            var review = StudioModel.JunctionReview(groups: groups, index: 0)
            review.draft = review.draft.moving(first: false, to: review.draft.secondStart - 0.12)
            precondition(review.move(to: 1, in: model))
            review.draft = review.draft.moving(first: true, to: review.draft.firstEnd + 0.14)
            if !first { precondition(review.move(to: 0, in: model)) }
            let clip = groups[1].draft.clip
            guard clip.duration > 1 else { return }
            let cut = clip.start + clip.duration / 2
            let split = model.splitPreview(in: review, first: first, at: cut)!
            precondition(split.clip == clip && split.cut == cut && model.isCurrentPair(split))
            precondition(!model.confirmSplit(split))
            let moved = split.placingCut(at: clip.start + 0.45)
            precondition(moved.firstEnd == moved.secondStart && moved.firstEnd == clip.start + 0.45)
            if let time = split.award?.time, time > clip.start + 0.25, time < clip.end - 0.25 {
                let conflict = split.placingCut(at: time).moving(first: false, to: time + 0.05)
                precondition(model.confirmSplit(conflict, in: review) == nil)
            }
            precondition(model.rallies == saved && model.scoreboard == board && model.selectedID == nil)
            if split.award != nil {
                let changed = split.keepingSplitPoint(first: first).movingSplitPoint(to: cut + (first ? -0.3 : 0.3))
                let both = changed.recordingSplitPoint(first: !first, winner: .right,
                    player: board.markedPlayer ?? .left, reason: nil)
                let combined = model.confirmSplit(both, in: review)!
                precondition(combined.draft.award != nil && combined.draft.followingAward != nil)
                precondition(model.scoreboard.awards.count == board.awards.count + 1)
                precondition(combined.groups[0].draft.secondStart == clip.start - 0.12)
                precondition(combined.groups[2].draft.firstEnd == clip.end + 0.14)
                model.undoEdit()
                precondition(model.rallies == saved && model.scoreboard == board)
                let projected = model.splitPlayback(changed)!
                let result = model.confirmSplit(changed, in: review)!
                precondition(model.scoreboard == projected.board && model.rallies == projected.rallies)
                precondition((first ? result.draft.award : result.draft.followingAward) == changed.splitScoreTrack?.point)
                precondition((first ? result.draft.followingAward : result.draft.award) == nil)
                model.undoEdit()
                precondition(model.rallies == saved && model.scoreboard == board)
            }
            let resumed = model.confirmSplit(split, in: review)!
            precondition(model.confirmSplit(split, in: review) == nil)
            precondition(resumed.index == 1 && model.isCurrentPair(resumed.draft))
            precondition(resumed.draft.clip.start == clip.start && resumed.draft.end == clip.end)
            precondition(resumed.draft.firstEnd == cut && resumed.draft.secondStart == cut)
            precondition(resumed.groups[0].draft.secondStart == clip.start - 0.12)
            precondition(resumed.groups[2].draft.firstEnd == clip.end + 0.14)
            precondition(model.rallies.count == saved.count + 1 && model.scoreboard == board)
            precondition(model.rallies.filter { ![resumed.draft.clip.id, resumed.draft.following!.id].contains($0.id) }
                == saved.filter { $0.id != clip.id })
            if let point = split.award {
                precondition((point.time < cut ? resumed.draft.award : resumed.draft.followingAward) == point)
            }
            model.undoEdit()
            precondition(model.rallies == saved && model.scoreboard == board)
        }
        print("Front and back splits, adjacent drafts, score ownership, stale protection and undo passed")
    }

    private static func checkJunctionReview(_ model: StudioModel, rows: [Rally]) {
        let saved = model.rallies, board = model.scoreboard
        let groups = zip(rows, rows.dropFirst()).enumerated().compactMap { index, pair -> StudioModel.JunctionReview.Group? in
            guard let pair = model.junctionPreview([pair.0.id, pair.1.id]) else { return nil }
            return .init(number: index + 1, draft: pair)
        }
        guard groups.count == 2, groups.allSatisfy({ $0.draft.skipped > 0.5 }) else { return }
        let oldID = model.selectedID
        model.selectedID = nil
        defer { model.selectedID = oldID }
        var review = StudioModel.JunctionReview(groups: groups, index: 0)
        let a = groups[0].draft, b = groups[1].draft
        checkJunctionService(model, groups: groups)
        checkJunctionScoring(model, groups: groups)
        checkJunctionDeletion(model, groups: groups)
        checkSplitInsideReview(model, groups: groups)
        checkJunctionRepair(model, groups: groups)
        let undoBefore = model.canUndo
        precondition(!review.move(to: -1, in: model))
        precondition(review.confirm(in: model) && review.index == 1 && review.groups[0].checked)
        precondition(model.canUndo == undoBefore && model.rallies == saved && model.scoreboard == board)
        precondition(!review.move(to: 2, in: model))
        review.draft = b.moving(first: true, to: b.firstEnd + 0.1)
        precondition(review.move(to: 0, in: model))
        precondition(review.groups[1].draft.hasChanges && model.rallies == saved)
        if let time = a.award?.time, time > a.clip.start + Rally.minimumLength {
            review.draft = a.moving(first: true, to: time)
            precondition(!review.confirm(in: model) && review.index == 0 && model.rallies == saved)
        }
        review.draft = a.moving(first: true, to: a.firstEnd + 0.2).moving(first: false, to: a.secondStart - 0.2)
        precondition(review.confirm(in: model) && review.index == 1 && model.selectedID == nil)
        precondition(review.draft.clip.start == a.secondStart - 0.2 && review.draft.firstEnd == b.firstEnd + 0.1)
        precondition(model.isCurrentPair(review.draft) && model.scoreboard == board)
        precondition(model.rallies.first { $0.id == b.clip.id }?.end == b.firstEnd)
        precondition(review.move(to: 0, in: model) && !review.draft.hasChanges)
        precondition(review.undo(in: model) && review.index == 0 && review.groups[1].draft.clip == b.clip)
        precondition(model.rallies == saved && model.scoreboard == board)
        precondition(review.move(to: 1, in: model) && review.confirm(in: model))
        precondition(review.index == 1 && review.groups[1].checked && !review.draft.hasChanges)
        precondition(review.groups[0].draft.end == b.firstEnd + 0.1)
        precondition(model.scoreboard == board && review.undo(in: model))
        precondition(model.rallies == saved && model.scoreboard == board)
        // Both handles may move past the old gap. Committing the previous
        // group must not silently clamp the later group's pending end.
        var shifted = StudioModel.JunctionReview(groups: groups, index: 1)
        let moved = b.moving(first: false, to: b.secondStart + 0.4)
            .moving(first: true, to: b.secondStart + 0.2)
        shifted.draft = moved
        precondition(shifted.move(to: 0, in: model))
        shifted.draft = a.moving(first: false, to: a.secondStart - 0.2)
        precondition(shifted.confirm(in: model) && shifted.draft.firstEnd == moved.firstEnd)
        precondition(shifted.draft.secondStart == moved.secondStart && model.scoreboard == board)
        shifted.draft = model.junctionPreview([rows[1].id, rows[2].id])!
        precondition(shifted.undo(in: model) && model.rallies == saved && model.scoreboard == board)
        var short = StudioModel.JunctionReview(groups: groups, index: 1)
        short.draft = b.moving(first: true, to: b.clip.start + Rally.minimumLength)
        precondition(short.move(to: 0, in: model))
        short.draft = a.moving(first: false, to: b.clip.start + 0.1)
        precondition(!short.fitsNeighbours(short.draft, at: 0) && !short.confirm(in: model))
        precondition(model.rallies == saved && model.scoreboard == board)
        print("Continuous junction review passed:", saved.count, "rallies,", board.awards.count, "awards")
    }

    private static func checkJunction(_ model: StudioModel, rows: [Rally]) {
        let first = rows[0], second = rows[1]
        let ids: Set<UUID> = [first.id, second.id]
        precondition(model.junctionPreview([first.id, rows[2].id]) == nil)
        guard let draft = model.junctionPreview(ids), draft.skipped > 0.5 else { return }
        let saved = model.rallies, board = model.scoreboard
        precondition(!draft.hasChanges && !model.confirmJunction(draft))
        if let point = draft.award, point.time > first.start + Rally.minimumLength {
            let conflict = draft.moving(first: true, to: point.time)
            precondition(model.conflictsWithScore(conflict) && !model.confirmJunction(conflict))
        }
        if let point = draft.followingAward, point.time + 0.2 < second.end {
            let conflict = draft.moving(first: false, to: point.time + 0.1)
            precondition(model.conflictsWithScore(conflict) && !model.confirmJunction(conflict))
        }
        let trimmed = draft.moving(first: true, to: first.end + 0.2).moving(first: false, to: second.start - 0.2)
        precondition(!model.confirmSplit(trimmed))
        precondition(model.rallies == saved && model.scoreboard == board)
        guard !model.conflictsWithScore(trimmed) else { return }
        precondition(model.confirmJunction(trimmed))
        precondition(!model.confirmJunction(trimmed))
        precondition(model.rallies.map(\.id) == saved.map(\.id) && model.scoreboard == board)
        precondition(model.rallies.filter { !ids.contains($0.id) } == saved.filter { !ids.contains($0.id) })
        let pair = model.rallies.filter { ids.contains($0.id) }
        precondition(pair[0].start == first.start && pair[0].end == first.end + 0.2)
        precondition(pair[1].start == second.start - 0.2 && pair[1].end == second.end)
        precondition(pair.allSatisfy { $0.isBoundaryConfirmed && $0.timingEdited })
        model.undoEdit()
        precondition(model.rallies == saved && model.scoreboard == board)
        let touching = draft.moving(first: true, to: second.end)
        precondition(touching.firstEnd == second.start && touching.skipped == 0)
        if !model.conflictsWithScore(touching) {
            precondition(model.confirmJunction(touching) && model.selection == second)
            model.undoEdit()
            precondition(model.rallies == saved && model.scoreboard == board)
        }
        print("Junction trim, independent scores, stale draft, shared seam and undo passed")
    }

    private static func checkMergedScoring(_ model: StudioModel, first: Rally, second: Rally) {
        let saved = model.rallies, board = model.scoreboard
        let ids: Set<UUID> = [first.id, second.id]
        guard let pair = model.mergePreview(ids), let a = pair.firstPoint, let b = pair.secondPoint else { return }
        let span = pair.span
        var score = StudioModel.MergeScoring()
        precondition(pair.requiresChoice && pair.scoreTrack(score, in: span) == nil)
        precondition(model.mergePlayback(pair, bounds: span, score: score) == nil)
        precondition(model.confirmMerge(pair, bounds: span, score: score) == nil)
        for point in [a, b] {
            score.keep(point.id)
            let track = pair.scoreTrack(score, in: span)!
            precondition(track.point == point && track.origin == point.time)
            let target = track.target(span.start + span.duration * (point.id == a.id ? 0.4 : 0.6))
            score.move(track, to: target)
            let moved = pair.scoreTrack(score, in: span)!
            precondition(moved.point.time == target && moved.origin == point.time && moved.point.timingEdited)
            let playback = model.mergePlayback(pair, bounds: span, score: score)!
            precondition(model.rallies == saved && model.scoreboard == board)
            let joined = model.confirmMerge(pair, bounds: span, score: score)!
            precondition(model.rallies == playback.rallies && model.scoreboard == playback.board)
            let kept = model.scoreboard.award(for: joined)!
            precondition(kept.time == target && kept.winner == point.winner && kept.strokeReviews == point.strokeReviews)
            precondition(kept.timingEdited && model.scoreboard.awards.count == board.awards.count - 1)
            precondition(model.scoreboard.awards.filter { !ids.contains($0.id) } == board.awards.filter { !ids.contains($0.id) })
            precondition(model.rallies.filter { !ids.contains($0.id) } == saved.filter { !ids.contains($0.id) })
            precondition(model.confirmMerge(pair, bounds: span, score: score) == nil)
            model.undoEdit()
            precondition(model.rallies == saved && model.scoreboard == board)
        }
        score.keep(a.id)
        let back = pair.scoreTrack(score, in: span)!
        precondition(back.point.time == span.start + span.duration * 0.4)
        score.move(back, to: back.origin)
        precondition(pair.scoreTrack(score, in: span)?.point == a)
        score.keep(UUID())
        precondition(model.confirmMerge(pair, bounds: span, score: score) == nil)
        precondition(model.rallies == saved && model.scoreboard == board)
        print("Merge score choice, draft and playback, score ownership, restoration and undo passed")
    }

    private static func checkMergePreview() {
        let first = Rally(start: 10, end: 14, score: 0, impulseCount: 0)
        for start in [13.5, 14, 17] {
            let second = Rally(start: start, end: 20, score: 0, impulseCount: 0)
            let preview = StudioModel.MergePreview(first: first, second: second)
            precondition(preview.ids == [first.id, second.id])
            precondition(preview.span == AnalysisRange(start: 10, end: 20))
            precondition(preview.junction.start == min(start, 14) - 1.5)
            precondition(preview.junction.end == max(start, 14) + 1.5)
            let tight = AnalysisRange(start: min(14, start) - 0.2, end: max(14, start) + 0.2)
            precondition(preview.junction(in: tight) == tight)
            let track = AnalysisRange(start: 8, end: 22)
            precondition(preview.allows(track, in: track) && preview.allows(tight, in: track))
            precondition(!preview.allows(AnalysisRange(start: 14, end: 20), in: track))
            precondition(!preview.allows(AnalysisRange(start: 10, end: start), in: track))
        }
        let tail = Rally(start: 13.7, end: 13.95, score: 0, impulseCount: 0)
        let overlap = StudioModel.MergePreview(first: first, second: tail)
        precondition(overlap.junction.end == 14 && overlap.span.end == 14)
        precondition(overlap.scoreTrack(.init(), in: overlap.span) == nil && !overlap.requiresChoice)

        let second = Rally(start: 16, end: 20, score: 0, impulseCount: 0)
        for clip in [first, second] {
            var board = Scoreboard()
            board.setWinner(.left, for: clip, automatic: false)
            let pair = StudioModel.MergePreview(first: first, second: second, board: board)
            var score = StudioModel.MergeScoring()
            let track = pair.scoreTrack(score, in: pair.span)!
            precondition(!pair.requiresChoice && track.point == board.award(for: clip))
            score.move(track, to: 15)
            precondition(pair.scoreTrack(score, in: pair.span)?.point.time == 15)
            precondition(board.award(for: clip) == track.point)
            score.move(track, to: 100)
            precondition(pair.scoreTrack(score, in: pair.span)?.point.time == track.latest)
            score.move(track, to: -1)
            precondition(pair.scoreTrack(score, in: pair.span)?.point.time == first.start)
            precondition(!pair.allows(AnalysisRange(start: 11, end: 20), in: pair.span, score: score))
        }
        print("No point, single point on either side, merged gap and timing limits passed")
    }

    private static func checkMerge(_ model: StudioModel, first: Rally, second: Rally, other: Rally) {
        let saved = model.rallies
        let board = model.scoreboard
        let ids: Set<UUID> = [second.id, first.id]
        let span = AnalysisRange(start: first.start, end: second.end)
        precondition(model.rallyIDs(inside: span) == ids)
        precondition(model.mergePreview([first.id, other.id]) == nil)
        precondition(model.mergePreview(ids)?.span == span)
        precondition(model.rallies == saved && model.scoreboard == board)
        precondition(model.mergeRallies([first.id, other.id]) == nil)
        precondition(model.mergeRallies(ids.union([other.id])) == nil)
        model.select(other)
        guard let joined = model.mergeRallies(ids) else { preconditionFailure("merge selected pair") }
        precondition(model.selection == joined && joined.start == first.start && joined.end == second.end)
        precondition(joined.isBoundaryConfirmed && joined.timingEdited)
        precondition(model.rallies.filter { $0.id != joined.id } == saved.filter { !ids.contains($0.id) })
        precondition(model.scoreboard == board)
        model.undoEdit()
        precondition(model.rallies == saved && model.scoreboard == board)
        for clip in [first, second] {
            model.select(clip)
            let winner = board.markedPlayer ?? .left
            let reason = StrokeReview(stroke: .third, scenario: "拉球得分", position: .backhand)
            precondition(model.quickScore(clip, winner: winner, reason: reason))
            model.moveRallyScore(clip, to: clip.start + 0.4)
            let scored = model.scoreboard
            let old = scored.award(for: clip)!
            precondition(old.timingEdited && old.strokeReviews != nil)
            let merged = model.mergeRallies(ids)!
            let kept = model.scoreboard.award(for: merged)!
            precondition(kept.time == old.time && kept.winner == old.winner && kept.timingEdited)
            precondition(kept.strokeReviews == old.strokeReviews && model.scoreboard.awards.count == scored.awards.count)
            model.undoEdit()
            precondition(model.scoreboard == scored)
            model.undoEdit()
            model.undoEdit()
            precondition(model.scoreboard == board && model.rallies == saved)
        }
    }

    // Optional fixture folders each contain a disposable qa.rallyproject and local video reference.
    static func checkProject(_ folder: URL) async throws {
        let model = StudioModel(recoveryURL: folder.appendingPathComponent("test.recovery.rallyproject"))
        model.openProject(folder.appendingPathComponent("qa.rallyproject"))
        for _ in 0..<600 {
            if model.operation == nil && model.playbackReady { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        precondition(model.playbackReady, model.errorMessage ?? "Media missing")
        if !model.showingEditor { model.continueEditing() }
        let before = model.scoreboard.awards
        let rallies = model.rallies
        if let source = model.source, let clip = model.visibleRallies.first {
            let frames = try await SourceScoreReader.adjacentFrames(source, turns: model.scoreboard.turns,
                leveling: model.scoreboard.leveling, center: (clip.start + clip.end) / 2,
                step: model.frameStep, duration: model.duration)
            precondition(frames.count == 3 && frames.allSatisfy { $0.width > 0 && $0.height > 0 })
            print("Junction loupe loaded three frames")
        }
        try checkPictureStars(model)
        checkPictureService(model)
        try await checkGapPlayback(model)
        try await checkGapContinuation(model)
        try await checkNextGap(model)
        let firstThree = Array(model.visibleRallies.prefix(3))
        if firstThree.count == 3 {
            checkMergedScoring(model, first: firstThree[0], second: firstThree[1])
            checkJunctionReview(model, rows: firstThree)
            checkJunction(model, rows: firstThree)
            if let clip = firstThree.first(where: {
                $0.duration > 2 && $0.isBoundaryConfirmed && model.scoreboard.award(for: $0)?.automatic == false
            }), let other = firstThree.first(where: { $0.id != clip.id }) {
                try await checkSingleScore(model, clip: clip, other: other)
                try await checkSplit(model, clip: clip, other: other)
            }
            if firstThree.allSatisfy({ model.isPadCandidate($0) }) {
                checkMerge(model, first: firstThree[0], second: firstThree[1], other: firstThree[2])
            } else if firstThree.prefix(2).allSatisfy({ model.scoreboard.isConfirmed($0) }) {
                precondition(model.mergeRallies(Set(firstThree.prefix(2).map(\.id))) == nil)
                precondition(model.scoreboard.awards == before && model.rallies == rallies)
            }
        }
        var pending = 0, reasons = 0, previews = 0
        for game in model.selectedGames {
            model.showReviewGame(game.id)
            let eligible = model.visibleRallies.filter { model.canExportRally($0) }
            if eligible.count >= 3 {
                let first = eligible[0], third = eligible[2]
                let ids: Set<UUID> = [third.id, first.id]
                let chosen = model.exportClips(ids: ids)
                precondition(chosen.map(\.id) == [first.id, third.id])
                precondition(chosen.allSatisfy(\.included))
                precondition(model.exportClips(ids: []).isEmpty)
                precondition(model.rallies == rallies && model.scoreboard.awards == before)
            }
            let queue = model.guidedSteps(in: game)
            precondition(Set(queue.map(\.id)).count == queue.count)
            for step in queue {
                if let id = step.rallyID {
                    precondition(!before.contains { $0.id == id && !$0.automatic })
                }
            }
            if let finding = queue.compactMap({ step -> CoverageFinding? in
                if case .coverage(let item) = step { return item }
                return nil
            }).first {
                model.previewCoverage(finding, in: game, focused: true)
                let keep = CoverageRepair(finding: finding, game: game.id, position: model.position, choice: .keep)
                precondition(model.applyCoverageRepairs([keep]) == 1)
                precondition(!model.guidedSteps(in: game).contains(.coverage(finding)))
                precondition(model.scoreboard.awards == before)
                model.undoEdit()
            }
            let report = MatchAnalysis(board: model.scoreboard, rallies: rallies, games: model.selectedGames, game: game.id)
            let ids = report.gameFootage(game.id, title: "").rallies
            if let first = ids.first, let clip = rallies.first(where: { $0.id == first }) {
                model.editorPane = .analysis
                model.previewReportRallies(ids)
                precondition(model.selectedID == first && model.editorPane == .analysis)
                model.pausePlayback()
                model.editorPane = .rallies
                precondition(!model.quickScore(clip, winner: .left))
                precondition(model.padSuggestion(for: clip) == nil)
                precondition(!model.canScrollTrim(clip))
                precondition(!model.scrollTrim(clip, start: true, frames: 2))
                previews += 1
            }
            if let clip = model.quickPoints(in: game).first {
                model.select(clip, at: (clip.start + clip.end) / 2)
                precondition(model.pictureRally == clip)
                if let other = model.quickPoints(in: game).first(where: { $0.start > clip.end }) {
                    model.seek(to: (other.start + other.end) / 2)
                    precondition(model.selectedID == clip.id && model.pictureRally == other)
                    precondition(!model.quickScore(other, winner: .left))
                    precondition(model.scoreboard.awards == before && model.rallies == rallies)
                }
                if clip.duration > 3.5 {
                    try await checkTrimPlayback(model, clip: clip)
                }
                model.seekInRally(clip, elapsed: -1)
                precondition(model.position == clip.start)
                try await Task.sleep(for: .milliseconds(250))
                precondition(model.pictureRally == clip)
                model.seekInRally(clip, elapsed: clip.duration + 1)
                precondition(model.position < clip.end && clip.end - model.position < 0.001)
                precondition(model.pictureRally == clip && model.atRallyEnd(clip))
                model.seekInRally(clip, elapsed: clip.duration / 2)
                precondition(!model.atRallyEnd(clip))
                precondition(abs(model.position - (clip.start + clip.end) / 2) < 0.001)
                model.select(clip)
                if let other = model.visibleRallies.first(where: { $0.id != clip.id }) {
                    model.seekInRally(other, elapsed: 1)
                    model.toggleRallyPlayback(other)
                    precondition(model.position == clip.start && model.selection == clip)
                }
                precondition(model.rallies == rallies && model.scoreboard.awards == before)
                model.previewFinish(clip)
                if model.canScrollTrim(clip), clip.duration > 1 {
                    precondition(model.scrollTrim(clip, start: true, frames: 2))
                    precondition(abs((model.selection?.start ?? 0) - clip.start - 2 * model.frameStep) < 0.0001)
                    precondition(!model.scrollTrim(clip, start: true, frames: 1))
                    precondition(!model.canScrollTrim(model.selection!))
                    model.undoEdit()
                    precondition(model.selection == clip)
                    print("edge nudge and undo passed")
                }
                let proposal = model.padSuggestion(for: clip)
                if folder.lastPathComponent == "suggest" { precondition(proposal?.winner == .left) }
                if ["restart", "conflict"].contains(folder.lastPathComponent) { precondition(proposal == nil) }
                if let proposal {
                    precondition(model.quickScore(clip, winner: proposal.winner, reason: proposal.reason))
                    precondition(model.scoreboard.award(for: clip)?.winner == proposal.winner)
                    model.undoEdit()
                    print("suggestion passed")
                }
                for winner in [MatchSide.left, .right] {
                    let player = model.scoreboard.markedPlayer ?? winner.opposite
                    let favorite = ReasonPins(data: Data()).entries(won: player == winner, side: winner)[2]
                    for position: ReviewStroke.CourtPosition? in [nil, .forehand, .backhand] {
                        let entry = favorite.atPosition(position)
                        let previous = model.reasonFrequency.ranked(won: player == winner)
                        precondition(model.quickScore(clip, winner: winner, reason: entry, inferReason: false))
                        precondition(!model.quickScore(clip, winner: winner.opposite, inferReason: false))
                        precondition(model.scoreboard.awards.filter { $0.id != clip.id } == before.filter { $0.id != clip.id })
                        precondition(model.reasonFrequency.ranked(won: player == winner).contains(favorite))
                        let point = model.scoreboard.award(for: clip)
                        precondition(point?.winner == winner && point?.strokeReviews?[player.rawValue] == entry)
                        precondition(point?.strokeReviews?[player.rawValue]?.recordedPosition == position)
                        precondition(model.rallies.map(\.start) == rallies.map(\.start) &&
                                     model.rallies.map(\.end) == rallies.map(\.end))
                        model.undoEdit()
                        precondition(model.reasonFrequency.ranked(won: player == winner) == previous)
                        precondition(model.rallies == rallies && model.scoreboard.awards == before)
                    }
                }
                precondition(model.quickScore(clip, winner: .right, inferReason: false))
                precondition(model.scoreboard.award(for: clip)?.strokeReviews == before.first { $0.id == clip.id }?.strokeReviews)
                precondition(!model.guidedSteps(in: game).contains { $0.rallyID == clip.id })
                precondition(!model.quickScore(clip, winner: .left))
                precondition(!model.isPadCandidate(model.selection!))
                for saved in before where !saved.automatic {
                    precondition(model.scoreboard.awards.contains(saved))
                }
                for cut in rallies {
                    let current = model.rallies.first { $0.id == cut.id }
                    precondition(current?.start == cut.start && current?.end == cut.end)
                }
                if let next = model.quickPoints(in: game).first(where: { $0.id != clip.id }) {
                    let point = model.scoreboard.award(for: clip)!
                    let player = model.pointReasonPlayer(for: point)
                    let won = player == point.winner
                    let reason = StrokeReview(stroke: .third, scenario: won ? "拉球得分" : "拉球失误")
                    model.preview(next)
                    let time = model.position, selection = model.selectedID, cuts = model.rallies
                    let original = model.scoreboard
                    var expected = original
                    expected.setStrokeReview(reason, for: clip.id, player: player)
                    precondition(!model.editPointReason(reason, for: point, player: player.opposite))
                    precondition(model.editPointReason(reason, for: point, player: player))
                    precondition(model.scoreboard == expected)
                    for hand in [ReviewStroke.CourtPosition.forehand, .backhand, .forehand] {
                        let updated = model.scoreboard.award(for: clip)!
                        let current = updated.strokeReviews![player.rawValue]!
                        let correction = current.atPosition(hand)
                        precondition(!model.editPointReason(correction, for: point, player: player))
                        precondition(model.editPointReason(correction, for: updated, player: player))
                        expected.setStrokeReview(reason.atPosition(hand), for: clip.id, player: player)
                        precondition(model.scoreboard == expected && model.rallies == cuts)
                        precondition(selection == next.id && model.selectedID == selection && model.position == time)
                        let withHand = model.scoreboard.award(for: clip)!
                        let cleared = correction.clearingPosition()
                        precondition(!model.editPointReason(cleared, for: updated, player: player))
                        precondition(model.editPointReason(cleared, for: withHand, player: player))
                        var withoutHand = expected
                        withoutHand.setStrokeReview(reason, for: clip.id, player: player)
                        precondition(model.scoreboard == withoutHand && model.rallies == cuts)
                        precondition(model.selectedID == selection && model.position == time)
                        model.undoEdit()
                        precondition(model.scoreboard == expected)
                    }
                    let finalPoint = model.scoreboard.award(for: clip)!
                    let shortcut = ReasonPins(data: Data()).rowChoices(won: won, side: point.winner,
                        ranked: model.reasonFrequency.ranked(won: won), current: finalPoint.strokeReviews?[player.rawValue]).first!
                    precondition(shortcut.recordedPosition == .forehand && shortcut != reason.atPosition(.forehand))
                    precondition(model.editPointReason(shortcut, for: finalPoint, player: player))
                    var afterShortcut = expected
                    afterShortcut.setStrokeReview(shortcut, for: clip.id, player: player)
                    precondition(model.scoreboard == afterShortcut && model.rallies == cuts)
                    precondition(model.selectedID == selection && model.position == time)
                    precondition(!model.editPointReason(shortcut, for: finalPoint, player: player))
                    model.undoEdit()
                    precondition(model.scoreboard == expected && model.rallies == cuts)
                    precondition(!model.clearPointReason(for: point, player: player, legacyStage: clip.lossStage))
                    precondition(!model.clearPointReason(for: finalPoint, player: player.opposite, legacyStage: clip.lossStage))
                    precondition(model.clearPointReason(for: finalPoint, player: player, legacyStage: clip.lossStage))
                    var clearedPoint = finalPoint
                    clearedPoint.strokeReviews?.removeValue(forKey: player.rawValue)
                    if clearedPoint.strokeReviews?.isEmpty == true { clearedPoint.strokeReviews = nil }
                    if won { clearedPoint.winningPlay = nil }
                    var expectedClips = cuts
                    if !won, let index = cuts.firstIndex(where: { $0.id == clip.id }) { expectedClips[index].lossStage = nil }
                    precondition(model.rallies == expectedClips && model.scoreboard.award(for: clip) == clearedPoint)
                    precondition(model.selectedID == selection && model.position == time)
                    precondition(!model.clearPointReason(for: clearedPoint, player: player, legacyStage: nil))
                    model.undoEdit()
                    precondition(model.scoreboard == expected && model.rallies == cuts)
                    for _ in 0..<4 { model.undoEdit() }
                    precondition(model.scoreboard == original)
                    print("prior point reason, hand switch, clear and undo passed")
                }
                model.undoEdit()
                pending += 1
            }
            let missing = model.guidedSteps(in: game, reasonsOnly: true)
            if let id = missing.first?.rallyID, let clip = rallies.first(where: { $0.id == id }),
               let award = model.scoreboard.award(for: clip) {
                model.previewFinish(clip)
                let won = model.pointReasonPlayer(for: award) == award.winner
                let reason = StrokeReview(stroke: .third, scenario: won ? "拉球得分" : "拉球失误", position: .backhand)
                precondition(!model.supplyMissingReason(for: clip, winner: award.winner.opposite, reason: reason))
                precondition(model.supplyMissingReason(for: clip, winner: award.winner, reason: reason))
                precondition(!model.supplyMissingReason(for: clip, winner: award.winner, reason: reason))
                precondition(model.scoreboard.award(for: clip)?.time == award.time)
                precondition(model.scoreboard.award(for: clip)?.winner == award.winner)
                model.undoEdit()
                reasons += 1
            }
            model.pausePlayback()
            precondition(model.scoreboard.awards == before && model.rallies == rallies)
        }
        try model.saveProject(to: folder.appendingPathComponent("verified.rallyproject"))
        print(folder.lastPathComponent, "previews", previews, "scores", pending, "reasons", reasons)
    }
}
