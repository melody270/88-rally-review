import AVFoundation
import CoreText
import Foundation
import QuartzCore

enum MatchFormat: String, CaseIterable, Codable, Sendable {
    case singleGame = "单局"
    case friendly = "友谊赛"
    case bestOfThree = "三局两胜"

    case bestOfFive = "五局三胜"
    case bestOfSeven = "七局四胜"
    case raceTo60 = "60 分大战"
    case raceTo100 = "100 分大战"

    var pointTarget: Int? {
        switch self {
        case .raceTo60: 60
        case .raceTo100: 100
        default: nil
        }
    }

    var unit: String { pointTarget == nil ? "局" : "段" }

    var winsRequired: Int {
        switch self {
        case .singleGame, .friendly, .raceTo60, .raceTo100: 1
        case .bestOfThree: 2
        case .bestOfFive: 3
        case .bestOfSeven: 4
        }
    }

    var showsGames: Bool { self != .singleGame && self != .friendly && pointTarget == nil }
}

struct MatchScore: Equatable, Codable, Sendable {
    var left = 0
    var right = 0
    var leftGames = 0
    var rightGames = 0

    func matchWinner(in format: MatchFormat) -> MatchSide? {
        if let target = format.pointTarget {
            if left >= target, left > right { return .left }
            if right >= target, right > left { return .right }
            return nil
        }
        guard format.showsGames else { return nil }
        if leftGames >= format.winsRequired { return .left }
        if rightGames >= format.winsRequired { return .right }
        return nil
    }

    fileprivate var gameWinner: MatchSide? {
        if left >= 11 && left - right >= 2 { return .left }
        if right >= 11 && right - left >= 2 { return .right }
        return nil
    }

    mutating func adjustPoint(for side: MatchSide, by delta: Int, format: MatchFormat, markedGames: Bool = false) {
        let previousWinner = format.showsGames ? gameWinner : nil
        if delta > 0 && format.showsGames && !markedGames {
            guard matchWinner(in: format) == nil else { return }
            if previousWinner != nil { resetPoints(format: format) }
        }
        switch side {
        case .left: left = min(999, max(0, left + delta))
        case .right: right = min(999, max(0, right + delta))
        }
        guard format.showsGames else { return }
        if markedGames {
            let winner = gameWinner
            if previousWinner != winner {
                if let previousWinner { changeGames(for: previousWinner, by: -1) }
                if let winner { changeGames(for: winner, by: 1) }
            }
            return
        }
        if delta > 0, let winner = gameWinner {
            changeGames(for: winner, by: 1)
        } else if delta < 0, let winner = previousWinner, gameWinner != winner {
            changeGames(for: winner, by: -1)
        }
    }

    mutating func resetPoints(format: MatchFormat) {
        guard format.pointTarget == nil, !format.showsGames || matchWinner(in: format) == nil else { return }
        left = 0
        right = 0
    }

    private mutating func changeGames(for side: MatchSide, by delta: Int) {
        switch side {
        case .left: leftGames = max(0, leftGames + delta)
        case .right: rightGames = max(0, rightGames + delta)
        }
    }
}

struct ScoreCue: Identifiable, Equatable, Sendable {
    let time: Double
    let score: MatchScore
    var server: MatchSide?
    var swapped = false
    var lineup: GameLineup?
    var pointReason: String?
    var segmentStart: Double?
    var id: Double { time }
}

enum WinningPlay: String, CaseIterable, Codable, Sendable {
    case serve = "发球得分", receive = "接发抢攻", thirdBall = "第三板抢攻", rally = "相持制胜", error = "对手失误"
}

enum ReviewStroke: String, Codable, CaseIterable {
    case serve = "① 发球", receive = "② 接发球", third = "③ 第三板", fourth = "④ 第四板", later = "⑤ 第五板及以后"
    case opponentServe = "对方发球失误", opponentError = "对方自行失误", unclear = "无法判断"

    static let receivePopup = "接发冒高，被第三板抢攻"
    static let receiveLong = "接发偏长，被第三板抢攻"
    static let receiveAttacked = "接发过长或冒高，被抢攻"
    static let lineChange = "被对方变线"
    static let returnNet = "回球下网"
    static let returnLong = "回球出界"
    static let opponentReturnNet = "对方回球下网"
    static let opponentReturnLong = "对方回球出界"
    static let receiveWinner = "接发直接得分"
    static let unansweredWinner = "对方未接到球"
    static let unansweredLoss = "未接到球"
    static let netCordWin = "擦网得分"
    static let netCordLoss = "对方擦网得分"
    static let edgeBallWin = "擦边得分"
    static let edgeBallLoss = "对方擦边得分"

    enum CourtPosition: String, CaseIterable, Codable, Sendable {
        case forehand = "正手位", backhand = "反手位"

        static func legacyLineChange(_ scene: String) -> Self? {
            allCases.first { scene == "对方变线" + $0.rawValue }
        }
    }

    static func stages(won: Bool) -> [Self] {
        [.serve, .receive, .third, .fourth, .later] + (won ? [.opponentServe, .opponentError] : []) + [.unclear]
    }

    static func sceneLabel(_ scene: String) -> String {
        scene == "只记拍次" ? "场景不确定" : canonicalScenario(scene)
    }

    static func canonicalScenario(_ scene: String) -> String {
        switch scene {
        case "接发冒高被扣杀": receivePopup
        case "接发偏长被抢攻": receiveLong
        default: scene
        }
    }

    static func groupedScenario(_ scene: String) -> String {
        if CourtPosition.legacyLineChange(scene) != nil { return lineChange }
        return canonicalScenario(scene)
    }

    static func supportsPosition(_ scene: String) -> Bool {
        scene != "只记拍次" && scene != "发球违例"
    }

    func selectableScenarios(won: Bool) -> [String] {
        scenarios(won: won).filter { $0 != Self.receivePopup && $0 != Self.receiveLong }
    }

    func scenarios(won: Bool) -> [String] {
        let choices: [String]
        switch self {
        case .serve:
            choices = won ? ["对方接发下网", "对方接发出界", "对方漏接发球"] : ["发球下网", "发球出台", "发球违例", "发球被抢攻得分"]
        case .receive:
            choices = won ? ["摆短得分", "劈长得分", "挑打得分", "拧拉得分", "接发抢拉得分", "对方第三板抢攻失误",
                             Self.receiveWinner, Self.opponentReturnNet, Self.opponentReturnLong] :
                ["接发下网", "接发出界", "漏接发球", Self.receivePopup, Self.receiveLong, Self.receiveAttacked]
        case .third, .fourth, .later:
            choices = won ? ["拉球得分", "攻球得分", "搓球得分", "防守得分"] + (self == .third ? ["对方第四板拉球失误"] : []) +
                [Self.opponentReturnNet, Self.opponentReturnLong, Self.unansweredWinner] :
                ["拉球失误", "攻球失误", "搓球失误", "防守失误", Self.lineChange, "被对方直接打穿",
                 Self.returnNet, Self.returnLong, Self.unansweredLoss]
        case .opponentServe, .opponentError, .unclear: return []
        }
        // A service let remains a separate non-scoring action.
        let net = self == .serve ? [] : [won ? Self.netCordWin : Self.netCordLoss]
        return choices + net + [won ? Self.edgeBallWin : Self.edgeBallLoss, "只记拍次"]
    }

    static func from(_ stage: LossStage) -> Self {
        switch stage {
        case .serve: .serve
        case .receive: .receive
        case .third: .third
        case .fourth: .fourth
        case .fifthOrLater: .later
        case .unclear: .unclear
        }
    }

    static func at(_ number: Int) -> Self? {
        switch number {
        case 1: .serve
        case 2: .receive
        case 3: .third
        case 4: .fourth
        case 5...: .later
        default: nil
        }
    }
}

struct StrokeReview: Codable, Hashable {
    var stroke: ReviewStroke
    var scenario: String?
    var position: ReviewStroke.CourtPosition? = nil
    // The historic "第五板及以后" bucket does not imply exactly five.
    var exactStroke: Int? = nil

    var stageLabel: String {
        switch stroke {
        case .serve: return "第1板"
        case .receive: return "第2板"
        case .third: return "第3板"
        case .fourth: return "第4板"
        case .later:
            if let exactStroke, exactStroke >= 5 { return "第\(exactStroke)板" }
            return "第5板起"
        default: return stroke.rawValue
        }
    }

    var mainScenario: String? { scenario.map(ReviewStroke.groupedScenario) }
    var recordedPosition: ReviewStroke.CourtPosition? { position ?? scenario.flatMap(ReviewStroke.CourtPosition.legacyLineChange) }
    var reasonLabel: String? {
        guard let mainScenario else { return nil }
        return [ReviewStroke.sceneLabel(mainScenario), recordedPosition?.rawValue].compactMap { $0 }.joined(separator: " · ")
    }

    func atPosition(_ selected: ReviewStroke.CourtPosition?) -> Self {
        var entry = self
        if let selected, mainScenario.map(ReviewStroke.supportsPosition) == true { entry.position = selected }
        return entry
    }

    func clearingPosition() -> Self {
        var entry = self
        entry.position = nil
        // Older projects embedded the position in the line-change reason.
        if let scenario, ReviewStroke.CourtPosition.legacyLineChange(scenario) != nil {
            entry.scenario = ReviewStroke.lineChange
        }
        return entry
    }

    func complete(won: Bool) -> Bool {
        let choices = stroke.scenarios(won: won)
        return choices.isEmpty || mainScenario.map(choices.contains) == true
    }
}

struct ServeReceiveNote: Codable, Equatable, Sendable {
    enum Spin: String, CaseIterable, Codable, Sendable {
        case back = "下旋", sideBack = "侧下旋", top = "上旋", sideTop = "侧上旋"
        case side = "侧旋", flat = "不转", unclear = "看不清"
    }
    enum Length: String, CaseIterable, Codable, Sendable {
        case short = "短球", halfLong = "半出台", long = "长球", unclear = "看不清"
    }
    enum Placement: String, CaseIterable, Codable, Sendable {
        case forehand = "正手位", backhand = "反手位", middle = "追身", unclear = "看不清"
    }
    enum Return: String, CaseIterable, Codable, Sendable {
        case shortPush = "摆短", longPush = "搓长／劈长", flick = "挑打", banana = "拧拉"
        case loop = "拉球", drive = "推拨", unclear = "看不清"
    }
    enum Check: String, CaseIterable, Codable, Sendable {
        case spin = "旋转判断", length = "长短判断", angle = "拍面控制", timing = "击球时机"
        case position = "上步与站位", unclear = "待回看"

        var drill: String {
            switch self {
            case .spin: "请陪练用相近动作发侧下旋和不转球。先说出判断再接，回看触球方向和落台后的变化。"
            case .length: "把短球和半出台混着发。接之前先判断是否会出台，分别记录摆短成功和冒高次数。"
            case .angle: "固定一种来球和接法，比较两种拍面角度的过网高度。拍面随来球旋转调整。"
            case .timing: "固定短球来球，比较上升期和高点期接球的结果，回看接触点和过网高度。"
            case .position: "让陪练轮流发正手短和反手短。回看击球前是否已经上步到位，再做同落点对照。"
            case .unclear: "对照同类来球的成功样本，依次看发球触球、来球落点和接发拍面。"
            }
        }
    }

    var server: MatchSide?
    var spin: Spin?
    var length: Length?
    var placement: Placement?
    var response: Return?
    var check: Check?

    var hasDetails: Bool {
        spin != nil || length != nil || placement != nil || response != nil || check != nil
    }

    var serveDescription: String {
        [spin?.rawValue, length?.rawValue, placement?.rawValue].compactMap { $0 }.joined(separator: " · ")
    }
}

struct RallyTechniqueFilter: Equatable {
    let won: Bool
    var stroke: ReviewStroke? = nil
    var scenario: String? = nil

    var title: String {
        let result = won ? "得分" : "失分"
        if let scenario { return result + " · " + ReviewStroke.sceneLabel(scenario) }
        if let stroke { return result + " · " + stroke.rawValue }
        return "全部" + result + "点"
    }

    func includes(_ rally: Rally, board: Scoreboard) -> Bool {
        guard let entry = board.recordedTechnique(for: rally, won: won),
              stroke == nil || stroke == entry.stroke else { return false }
        // The picker combines the two older receive errors. Match both without
        // rewriting the saved cause or losing the distinction in analysis.
        if scenario == ReviewStroke.receiveAttacked, let saved = entry.scenario {
            return [ReviewStroke.receiveAttacked, ReviewStroke.receiveLong, ReviewStroke.receivePopup]
                .contains(ReviewStroke.canonicalScenario(saved))
        }
        if scenario == ReviewStroke.lineChange {
            return entry.scenario.map(ReviewStroke.groupedScenario) == scenario
        }
        return scenario == nil || entry.scenario.map(ReviewStroke.canonicalScenario) == scenario
    }
}

struct InitiativeReview: Equatable, Codable, Sendable {
    enum FirstAttack: String, CaseIterable, Codable, Sendable {
        case left, right, noAttack

        var player: MatchSide? {
            switch self {
            case .left: .left
            case .right: .right
            case .noAttack: nil
            }
        }
    }

    enum ThirdBall: String, CaseIterable, Codable, Sendable {
        case attacked = "主动进攻", passed = "可攻未攻", noOpportunity = "没形成进攻机会"
    }

    enum Landing: String, CaseIterable, Codable, Sendable {
        case landed = "上台", missed = "未上台", didNotAttack = "未进攻", unclear = "看不清"
    }

    struct ThirdBallLanding: Equatable, Codable, Sendable {
        let server: MatchSide
        let outcome: Landing
    }

    var firstAttack: FirstAttack?
    var thirdBall: ThirdBall?
    var landing: ThirdBallLanding?
    var isEmpty: Bool { firstAttack == nil && thirdBall == nil && landing == nil }

    func attackDecision(for server: MatchSide) -> ThirdBall? {
        guard let landing, landing.server == server else { return thirdBall }
        switch landing.outcome {
        case .landed, .missed: return .attacked
        case .didNotAttack: return thirdBall == .attacked ? nil : thirdBall
        case .unclear: return thirdBall
        }
    }

    func landing(for server: MatchSide) -> Landing? {
        if let landing, landing.server == server { return landing.outcome }
        if thirdBall == .passed || thirdBall == .noOpportunity { return .didNotAttack }
        return nil
    }
}

struct PointAward: Equatable, Identifiable, Codable, Sendable {
    fileprivate(set) var id: UUID
    var time: Double
    let winner: MatchSide
    let automatic: Bool
    var strokeReviews: [String: StrokeReview]?
    // Only the automatic first annotation can be inferred. Later manual edits supersede it.
    var inferredReasonPlayer: MatchSide?
    var winningPlay: WinningPlay?
    var fromSourceScore: Bool?
    var initiative: InitiativeReview?
    var timingEdited = false
}

struct GamePoints: Equatable, Codable, Sendable {
    var left = 0
    var right = 0
}

enum TournamentStage: String, CaseIterable, Codable, Sendable {
    case group = "小组赛", knockout = "淘汰赛", qualifying = "资格赛", placement = "排位赛", other = "其他"
}

struct MatchDetails: Equatable, Codable, Sendable {
    var platform = ""
    var eventURL = ""
    var division = ""
    var stage: TournamentStage?
    var leftEntryRating = ""
    var rightEntryRating = ""
}

struct PlayerProfile: Equatable, Codable, Sendable {
    var style = ""
    var forehand = ""
    var backhand = ""
    var rating = ""
}

struct CoverageFinding: Identifiable, Equatable, Codable, Sendable {
    enum Kind: String, Codable, Sendable {
        case opening = "开局疑似漏球"
        case gap = "空档可能漏球"
        case recovered = "画面发现疑似漏球"
        case preparation = "疑似只有发球准备"
        case uncertainRally = "回合待确认"
        case restart = "疑似连着两个球"
        case overlap = "疑似重复"
        case boundary = "片段跨局"
    }
    let kind: Kind
    let range: AnalysisRange
    var rally: UUID? = nil
    var split: Double? = nil
    var shortRally = false
    var id: String { "\(kind.rawValue)-\(rally?.uuidString ?? String(range.start))" }

    var label: String {
        if kind == .preparation { return "发球片段待核对" }
        return shortRally ? "疑似短回合" : kind.rawValue
    }
}

enum MatchKind: String, CaseIterable, Codable, Sendable {
    case singles = "单打", doubles = "双打", team = "三人团体"

    var rosterSize: Int { self == .team ? 3 : 2 }
}

enum RaceService: Int, CaseIterable, Codable, Sendable {
    case manual = 0, eachPoint = 1, everyTwo = 2, everyFive = 5

    var label: String { self == .manual ? "按画面或手动" : "每人发 \(rawValue) 球" }
}

struct MatchRoster: Equatable, Codable, Sendable {
    var left: [String]
    var right: [String]
    var leftTeam: String?
    var rightTeam: String?

    func name(at index: Int, side: MatchSide) -> String {
        let names = side == .left ? left : right
        guard names.indices.contains(index), !names[index].isEmpty else {
            return (0..<3).contains(index) ? ["A", "B", "C"][index] : "—"
        }
        return names[index]
    }

    func label(_ side: MatchSide, slots: [Int]) -> String {
        slots.map { name(at: $0, side: side) }.joined(separator: " / ")
    }
}

struct GameLineup: Equatable, Codable, Sendable {
    let left: [Int]
    let right: [Int]

    var isDoubles: Bool { left.count == 2 }

    init?(left: [Int], right: [Int]) {
        guard left.count == right.count, (1...2).contains(left.count),
              left.allSatisfy((0..<3).contains), right.allSatisfy((0..<3).contains),
              Set(left).count == left.count, Set(right).count == right.count else { return nil }
        self.left = left.sorted()
        self.right = right.sorted()
    }
}

// A result decision is scoped to the score and clips the reviewer actually saw.
// It is independent of the venue score, service order and the point timeline.
struct GameResultApproval: Codable, Equatable, Sendable {
    let score: GamePoints
    let candidates: Set<UUID>
    let scored: Set<UUID>
}

struct GameMark: Identifiable, Equatable, Codable, Sendable {
    var start: Double
    var expected: GamePoints?
    var approvedResult: GameResultApproval?
    var openingServeTime: Double?
    var openingServer: MatchSide?
    var serviceRule: RaceService?
    var reviewedCoverage: [CoverageFinding]?
    var lineup: GameLineup?
    var resumePoints: GamePoints?
    var leftEndOverride: MatchSide?
    // Absolute source times. A switch at the game start flips the whole strip.
    // These never define the players' physical ends or change any score entry.
    var stripSwitches: [Double]?
    var framing: CGRect?
    var id: Double { start }
}

enum ScoreboardPosition: String, CaseIterable, Hashable, Codable, Sendable {
    case topCenter = "顶部居中"
    case bottomLeft = "左下", bottomRight = "右下", topLeft = "左上", topRight = "右上"

    static let defaultPosition: Self = .topRight

    func rect(in video: CGSize, format: MatchFormat = .singleGame, sizeFactor: CGFloat = Scoreboard.defaultSize) -> CGRect {
        guard video.width > 0, video.height > 0 else { return .zero }
        let style = self == .topCenter ? ScoreboardRendering.stripSize : ScoreboardRendering.artboard(for: format)
        let referenceWidth: CGFloat = video.width >= video.height ? 1_140 : 870
        let scale = min(video.width / referenceWidth, video.height / 640) * sizeFactor
        let width = style.width * scale, height = style.height * scale
        let xInset = video.width * 0.035, yInset = video.height * 0.052
        let x = self == .topCenter ? (video.width - width) / 2 : self == .topRight || self == .bottomRight ? video.width - width - xInset : xInset
        let y = self == .topCenter || self == .topLeft || self == .topRight ? yInset : video.height - height - yInset
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

struct Scoreboard: Equatable, Codable, Sendable {
    private enum ManualChange: Equatable, Codable, Sendable {
        case point(MatchSide, Int), resetPoints

        func apply(to score: inout MatchScore, format: MatchFormat, markedGames: Bool) {
            switch self {
            case let .point(side, delta): score.adjustPoint(for: side, by: delta, format: format, markedGames: markedGames)
            case .resetPoints: score.resetPoints(format: format)
            }
        }
    }

    private struct ManualEntry: Equatable, Codable, Sendable {
        var time: Double
        var changes: [ManualChange]
    }

    private struct InactiveReview: Equatable, Codable, Sendable {
        var manualEntries: [ManualEntry]
        var awards: [PointAward]
        var nonPoints: [UUID: Double]
        var noServe: Set<UUID>
        var lets: Set<UUID>
        var unclear: Set<UUID>

        var isEmpty: Bool {
            manualEntries.isEmpty && awards.isEmpty && nonPoints.isEmpty &&
                noServe.isEmpty && lets.isEmpty && unclear.isEmpty
        }
    }

    var fadesScoreChanges: Bool?
    var showsPointReasons: Bool?
    var sourceUnclear: Set<UUID>?
    var sourceRegion: SourceScoreRegion?
    var rotationQuarterTurns: Int?
    var turns: Int { ((rotationQuarterTurns ?? 0) % 4 + 4) % 4 }
    var levelingDegrees: Double?
    var leveling: VideoLeveling {
        VideoLeveling(degrees: VideoLeveling.bounded(levelingDegrees ?? 0), sourceScore: sourceRegion)
    }
    var enabled = false
    var leftName = "选手 A"
    var rightName = "选手 B"
    var featuredPlayer: MatchSide?
    var markedPlayer: MatchSide? {
        if let featuredPlayer { return featuredPlayer }
        if ["小八", "小8"].contains(leftName) { return .left }
        if ["小八", "小8"].contains(rightName) { return .right }
        return nil
    }
    var firstGameLeftPlayer: MatchSide?
    var matchDetails: MatchDetails?
    var leftProfile: PlayerProfile?
    var rightProfile: PlayerProfile?
    var format: MatchFormat = .singleGame
    var matchKind: MatchKind?
    var roster: MatchRoster?
    var raceService: RaceService?
    var kind: MatchKind { matchKind ?? .singles }
    var unit: String { format.unit }
    var canMarkMultiple: Bool { format != .singleGame || kind == .team || games.count > 1 }

    func name(_ side: MatchSide) -> String { side == .left ? leftName : rightName }

    func lineupName(_ side: MatchSide, in game: GameMark) -> String {
        lineupName(side, lineup: game.lineup)
    }

    func lineup(at time: Double) -> GameLineup? {
        guard kind == .team else { return nil }
        return games.last { $0.start <= time }?.lineup
    }

    func lineupName(_ side: MatchSide, lineup: GameLineup?) -> String {
        guard kind == .team, let lineup else { return name(side) }
        let roster = roster ?? MatchRoster(left: [], right: [])
        return roster.label(side, slots: side == .left ? lineup.left : lineup.right)
    }

    func matchup(in game: GameMark) -> String? {
        guard kind == .team, let lineup = game.lineup else { return nil }
        return (lineup.isDoubles ? "双打" : "单打") + " · " +
            lineupName(.left, in: game) + " 对 " + lineupName(.right, in: game)
    }

    func startsNewMatchup(_ game: GameMark, after previous: GameMark) -> Bool {
        kind == .team && (format == .singleGame || format == .friendly || game.lineup == nil || previous.lineup != game.lineup)
    }
    var openingScore = MatchScore()
    var position: ScoreboardPosition = .defaultPosition
    static let defaultSize: CGFloat = 0.80
    static let sizes: ClosedRange<CGFloat> = 0.45...1.20
    var sizeFactor = defaultSize
    var games = [GameMark(start: 0)]
    var onlyConfirmedPoints = false
    private var manualEntries: [ManualEntry] = []
    private(set) var awards: [PointAward] = []
    private var nonPoints: [UUID: Double] = [:]
    private var noServeSegments: Set<UUID>?
    private var serviceLets: Set<UUID>?
    private var inactiveReview: InactiveReview?

    init(format: MatchFormat = .singleGame, onlyConfirmedPoints: Bool = false) {
        if onlyConfirmedPoints { position = .topCenter }
        self.format = format
        self.onlyConfirmedPoints = onlyConfirmedPoints
    }

    func inferredGameStarts(in rallies: [Rally]) -> [Double] {
        guard kind != .team, games.count == 1, format.showsGames, openingScore == MatchScore(),
              manualEntries.isEmpty, !awards.isEmpty, awards.allSatisfy({ !$0.automatic }) else { return [] }
        let points = awards.sorted { $0.time < $1.time }
        let scored = rallies.filter { !isNonPoint($0) && !$0.excludedAsDuplicate }.sorted { $0.start < $1.start }
        guard scored.map(\.id) == points.map(\.id) else { return [] }
        var starts: [Double] = []
        var score = MatchScore()
        for (rally, award) in zip(scored, points) {
            if score.matchWinner(in: format) != nil { return [] }
            if score.gameWinner != nil { starts.append(rally.start) }
            score.adjustPoint(for: award.winner, by: 1, format: format)
        }
        return starts
    }

    var hasGameFraming: Bool { games.contains { $0.framing != nil } }

    // A GIF or a manually cropped clip has one fixed frame. Never carry it across a game boundary.
    func gameFraming(from start: Double, to end: Double) -> CGRect? {
        guard let game = games.last(where: { $0.start < end }), game.start <= start else { return nil }
        return game.framing
    }

    func gameFraming(for rally: Rally) -> CGRect? {
        gameFraming(from: rally.start, to: rally.end)
    }

    // Moving a divider only changes game membership. In particular, never run
    // awardTime/updateReviewTime here: even a manually nudged point must stay put.
    struct GameStartChange: Equatable {
        let original: GameMark
        let replacement: GameMark
        let number: Int
        let moved: [UUID]
    }

    func canDivide(at start: Double, rallies: [Rally]) -> Bool {
        guard start.isFinite, !rallies.isEmpty else { return start.isFinite }
        guard rallies.allSatisfy({ $0.start >= start || ($0.end <= start && $0.pointTime < start) }) else { return false }
        let times = Dictionary(awards.map { ($0.id, $0.time) }, uniquingKeysWith: { first, _ in first })
        return rallies.allSatisfy { rally in
            guard let time = times[rally.id] else { return true }
            return (time < start) == (rally.pointTime < start)
        }
    }

    func gameStartChange(from old: Double, to start: Double, number: Int, rallies: [Rally]) -> GameStartChange? {
        guard start.isFinite, start != old, let i = games.firstIndex(where: { $0.id == old }), i > 0,
              start > games[i - 1].start, i + 1 == games.count || start < games[i + 1].start else { return nil }
        let previous = games[i - 1], game = games[i]
        guard previous.openingServeTime.map({ $0 < start }) ?? true,
              !(previous.stripSwitches ?? []).contains(where: { $0 >= start }),
              !(game.stripSwitches ?? []).contains(where: { $0 != old && $0 <= start }) else { return nil }

        guard canDivide(at: start, rallies: rallies) else { return nil }
        let crossed = min(old, start)..<max(old, start)
        let moved = rallies.filter { crossed.contains($0.pointTime) }.map(\.id)
        var replacement = game
        replacement.start = start
        replacement.stripSwitches = game.stripSwitches?.map { $0 == old ? start : $0 }
        // An explicit opening marker must not exclude a newly assigned first ball.
        if let opening = game.openingServeTime, opening < start || (start < old && !moved.isEmpty) {
            replacement.openingServeTime = start
        }
        return GameStartChange(original: game, replacement: replacement, number: number, moved: moved)
    }

    var gameStarts: [Double] { games.dropFirst().map(\.start) }
    func gameID(at time: Double) -> Double { games.last { $0.start <= time }?.id ?? 0 }

    func score(at time: Double) -> MatchScore {
        allChanges.last { $0.time <= time }?.score ?? initialScore
    }

    // Subtract the source segment's opening only for display. Service order,
    // match results and scoring edits always use the original race totals.
    func segmentPoints(_ total: MatchScore, in game: GameMark, changes: [ScoreCue]) -> GamePoints {
        let opening = openingScore(for: game, confirmed: changes)
        return GamePoints(left: total.left - opening.left, right: total.right - opening.right)
    }

    func displayScore(at time: Double, changes cached: [ScoreCue]? = nil) -> MatchScore {
        let changes = cached ?? allChanges
        let total = changes.last { $0.time <= time }?.score ?? initialScore
        guard format.pointTarget != nil, let game = games.last(where: { $0.start <= time }) else { return total }
        let local = segmentPoints(total, in: game, changes: changes)
        return MatchScore(left: max(0, local.left), right: max(0, local.right))
    }

    struct RallyEndScore: Equatable {
        enum Status { case recorded, missing, pending, letServe, nonPoint }
        let first: MatchSide
        let digits: String
        let status: Status
    }

    func rallyEndScore(for clip: Rally, changes: [ScoreCue]) -> RallyEndScore {
        // The end is exclusive. An adjacent point, strip switch or new game
        // at that exact time belongs to the next clip.
        let time = clip.end.nextDown
        let score = displayScore(at: time, changes: changes)
        let swapped = stripIsSwapped(at: time, score: score)
        let status: RallyEndScore.Status
        if isServiceLet(clip) { status = .letServe }
        else if isNonPoint(clip) { status = .nonPoint }
        else if hasManualPoint(in: clip) { status = .recorded }
        else if let point = award(for: clip) { status = point.automatic ? .pending : .recorded }
        else { status = .missing }
        return RallyEndScore(first: swapped ? .right : .left,
                             digits: swapped ? "\(score.right):\(score.left)" : "\(score.left):\(score.right)",
                             status: status)
    }

    var displayCues: [ScoreCue] {
        let timeline = buildTimeline()
        guard format.pointTarget != nil else { return timeline.manual }
        return timeline.manual.map { ScoreCue(time: $0.time, score: displayScore(at: $0.time, changes: timeline.all)) }
    }

    func stripIsSwapped(at time: Double, score: MatchScore) -> Bool {
        let changes = games.last { $0.start <= time }?.stripSwitches ?? []
        let reversed = !changes.count(where: { $0 <= time }).isMultiple(of: 2)
        return swapsEnds(at: time, score: score) != reversed
    }

    mutating func toggleStripOrder(in gameID: Double, at time: Double) {
        guard time.isFinite, time >= gameID, self.gameID(at: time) == gameID,
              let i = games.firstIndex(where: { $0.id == gameID }) else { return }
        var switches = games[i].stripSwitches ?? []
        if let index = switches.firstIndex(of: time) {
            switches.remove(at: index)
        } else {
            switches.append(time)
        }
        games[i].stripSwitches = switches.isEmpty ? nil : switches.sorted()
    }

    func swapsEnds(at time: Double, score: MatchScore) -> Bool {
        if let end = games.last(where: { $0.start <= time })?.leftEndOverride,
           kind == .team || format.pointTarget != nil { return end == .right }
        if kind == .team || format.pointTarget != nil { return firstGameLeftPlayer == .right }

        let gameIndex: Int
        if games.count > 1 {
            let priorGames = format == .friendly ? 0 : openingScore.leftGames + openingScore.rightGames
            gameIndex = priorGames + games.prefix { $0.start <= time }.count - 1
        } else {
            let finished = format.showsGames && score.gameWinner != nil
            gameIndex = max(0, score.leftGames + score.rightGames - (finished ? 1 : 0))
        }
        let changeAtFive = format != .friendly && gameIndex == 2 * (format.winsRequired - 1) && max(score.left, score.right) >= 5
        return ((firstGameLeftPlayer == .right) != !gameIndex.isMultiple(of: 2)) != changeAtFive
    }

    struct ServiceTurn {
        let player: MatchSide
        let source: String
        var conflictsWithOpeningOrder = false
        var supersedesEarlierEdit = false
        // Display only. This is never stored on a rally or in a score entry.
        var numberInRun: Int?
        var anchorRevision = 0

        func isConfirmed(for clip: Rally) -> Bool {
            !supersedesEarlierEdit && (clip.serverOverride ?? clip.serveReceiveNote?.server) == player
        }
    }

    func serviceRule(for game: GameMark) -> RaceService {
        game.serviceRule ?? (format.pointTarget == nil ? .everyTwo : raceService ?? .everyTwo)
    }

    // Carry a known first server across games of the same match only.
    // Never persist an inferred opener over a user's selection.
    func opener(for game: GameMark) -> MatchSide? {
        if let side = game.openingServer { return side }
        guard format.showsGames || format == .friendly, serviceRule(for: game) != .manual,
              var index = games.firstIndex(where: { $0.id == game.id }) else { return nil }
        var flip = false
        while index > 0 {
            let previous = games[index - 1]
            guard !startsNewMatchup(games[index], after: previous) else { return nil }
            flip.toggle()
            if let side = previous.openingServer { return flip ? side.opposite : side }
            index -= 1
        }
        return nil
    }

    // A correction starts a run on this side. Count only scoring points
    // from there. The original opener still governs earlier rallies and games.
    private struct ServiceAnchor {
        let player: MatchSide
        let total: Int
        let offset: Int
        let revision: Int

        func server(at points: Int, rule: RaceService, deuce: Bool) -> MatchSide {
            let elapsed = max(0, points - total)
            let changes: Int
            if deuce {
                // At 10-all even an incomplete pair ends. Thereafter alternate.
                let beforeDeuce = max(0, 20 - total)
                changes = (beforeDeuce == 0 ? 0 : (beforeDeuce + offset + 1) / 2) + max(0, elapsed - beforeDeuce)
            } else {
                changes = (elapsed + offset) / max(1, rule.rawValue)
            }
            return changes.isMultiple(of: 2) ? player : player.opposite
        }
    }

    // Work on a single game's rallies. Pending points advance only the projected
    // service order, never the score, awards or their timestamps.
    func serviceTurns(in rallies: [Rally]) -> [UUID: ServiceTurn] {
        var turns: [UUID: ServiceTurn] = [:]
        guard let first = rallies.first(where: { !$0.excludedAsDuplicate && !isNoServeSegment($0) }),
              let mark = games.last(where: { $0.start <= first.pointTime }) else { return turns }
        let markedOpener = opener(for: mark)
        let rule = serviceRule(for: mark)
        let canInfer = rule != .manual
        let changes = allChanges
        let opening = openingScore(for: mark, confirmed: changes)
        let openingTotal = format.pointTarget == nil ? 0 : opening.left + opening.right
        var score = changes.last { $0.time >= mark.start && $0.time < first.start }?.score ?? opening
        var manual = manualEntries.drop { $0.time < max(mark.start, first.start) }
        var pending = 0
        var parity: [UUID: (reversed: Bool, number: Int?)] = [:]
        var anchors = Set<MatchSide>()
        var correction: ServiceAnchor?
        for rally in rallies {
            if rally.excludedAsDuplicate || isNoServeSegment(rally) { continue }
            while let entry = manual.first, entry.time <= rally.start {
                for change in entry.changes {
                    if case .resetPoints = change { pending = 0; correction = nil }
                    change.apply(to: &score, format: format, markedGames: games.count > 1)
                }
                manual.removeFirst()
            }
            let total = score.left + score.right + pending
            // Pending clips advance the projected turn but cannot prove a tie.
            // A single unscored clip would otherwise force single serves at 7-12.
            let deuce = format.pointTarget == nil && rule == .everyTwo &&
                score.left >= 10 && score.right >= 10
            let turn = deuce ? total - 20 : max(0, total - openingTotal) / max(1, rule.rawValue)
            let reversed = !turn.isMultiple(of: 2)
            let swapped = swapsEnds(at: rally.start, score: score)
            let observed = rally.observedServeSide ?? rally.reviewSuggestion?.observedServer
            // A new correction takes precedence over older downstream edits.
            // Keep the originals so undoing the correction restores the previous order.
            let revision = rally.serviceRunRevision ?? 0
            let manualServer = rally.serverOverride ?? rally.serveReceiveNote?.server
            let explicit = revision >= (correction?.revision ?? 0) ? manualServer : nil
            let direct = explicit ?? observed.map { swapped ? $0.opposite : $0 }
            if canInfer, let explicit {
                let offset = min(max(0, rally.serviceRunOffset ?? 0), rule.rawValue - 1)
                correction = ServiceAnchor(player: explicit, total: total, offset: offset, revision: revision)
            }
            if let correction {
                let expected = correction.server(at: total, rule: rule, deuce: deuce)
                turns[rally.id] = ServiceTurn(player: expected,
                                              source: explicit != nil ? "手动确认" : "按上次更正自动换发",
                                              conflictsWithOpeningOrder: direct.map { $0 != expected } ?? false,
                                              supersedesEarlierEdit: manualServer != nil && explicit == nil,
                                              anchorRevision: correction.revision)
            } else if let opener = markedOpener, canInfer || rally.id == first.id {
                let expected = reversed ? opener.opposite : opener
                let source = !canInfer ? "本段首发" : pending > 0 ? "按本局轮次预排" : "按首发和比分推算"
                turns[rally.id] = ServiceTurn(player: explicit ?? expected,
                                              source: explicit != nil ? "手动确认" : source,
                                              conflictsWithOpeningOrder: direct.map { $0 != expected } ?? false)
            } else if let direct {
                turns[rally.id] = ServiceTurn(player: direct, source: explicit != nil ? "手动确认" : (rally.serveFramesReviewed == true ? "画面核对" : "画面识别"))
                if pending == 0 && canInfer { anchors.insert(reversed ? direct.opposite : direct) }
            }
            // Use the same projected point count as the server, even in a filtered list.
            let elapsed = correction.map { max(0, total - $0.total) + $0.offset } ?? max(0, total - openingTotal)
            let number = canInfer ? (deuce ? 1 : elapsed % max(1, rule.rawValue) + 1) : nil
            turns[rally.id]?.numberInRun = number
            if correction == nil && pending == 0 && canInfer { parity[rally.id] = (reversed, number) }
            if isNonPoint(rally) { continue }
            if let award = award(for: rally), !award.automatic {
                if award.winner == .left { score.left += 1 } else { score.right += 1 }
            } else { pending += 1 }
        }
        if markedOpener == nil, anchors.count == 1, let opener = anchors.first {
            for (id, projection) in parity where turns[id] == nil {
                turns[id] = ServiceTurn(player: projection.reversed ? opener.opposite : opener,
                                        source: "按比分推算", numberInRun: projection.number)
            }
        }
        return turns
    }

    mutating func adjustPoint(for side: MatchSide, by delta: Int, at time: Double) {
        addManualChange(.point(side, delta), at: time)
    }

    mutating func resetPoints(at time: Double) {
        addManualChange(.resetPoints, at: time)
    }

    private mutating func addManualChange(_ change: ManualChange, at time: Double) {
        let second = max(0, (time * 60).rounded(.down) / 60)
        let before = score(at: second)
        var after = before
        change.apply(to: &after, format: format, markedGames: games.count > 1)
        guard before != after else { return }
        if let index = manualEntries.firstIndex(where: { $0.time == second }) {
            manualEntries[index].changes.append(change)
        } else {
            manualEntries.append(ManualEntry(time: second, changes: [change]))
            manualEntries.sort { $0.time < $1.time }
        }
    }

    mutating func remove(_ cue: ScoreCue) {
        manualEntries.removeAll { $0.time == cue.time }
    }

    @discardableResult
    mutating func moveManualCue(from time: Double, to newTime: Double) -> Bool {
        guard time != newTime, let index = manualEntries.firstIndex(where: { $0.time == time }) else { return false }
        var entry = manualEntries.remove(at: index)
        if let destination = manualEntries.firstIndex(where: { $0.time == newTime }) {
            manualEntries[destination].changes.append(contentsOf: entry.changes)
        } else {
            entry.time = newTime
            manualEntries.append(entry)
            manualEntries.sort { $0.time < $1.time }
        }
        return true
    }

    func award(for rally: Rally) -> PointAward? {
        awards.first { $0.id == rally.id }
    }

    func awardTime(for rally: Rally, near time: Double) -> Double {
        let gameStart = gameID(at: rally.pointTime)
        let nextGame = gameStarts.first { $0 > gameStart } ?? .infinity
        return min(nextGame - 1.0 / 60_000, max(gameStart, rally.scoreTime(withinClip: time)))
    }

    func isNonPoint(_ rally: Rally) -> Bool {
        nonPoints[rally.id] != nil
    }

    func isNoServeSegment(_ rally: Rally) -> Bool {
        noServeSegments?.contains(rally.id) == true
    }

    func isServiceLet(_ rally: Rally) -> Bool { serviceLets?.contains(rally.id) == true }

    mutating func markServiceLet(_ rally: Rally) {
        setNonPoint(rally, ignored: true)
        if serviceLets == nil { serviceLets = [] }
        serviceLets?.insert(rally.id)
    }

    func recordedTechnique(for rally: Rally, won: Bool) -> StrokeReview? {
        guard rally.isBoundaryConfirmed, !rally.excludedAsDuplicate, !isNonPoint(rally),
              let award = award(for: rally), !award.automatic else { return nil }
        let player = markedPlayer ?? (won ? award.winner : award.winner.opposite)
        guard (player == award.winner) == won else { return nil }
        if let review = award.strokeReviews?[player.rawValue] {
            return review.complete(won: won) ? review : nil
        }
        if !won, let stage = rally.lossStage { return StrokeReview(stroke: .from(stage), scenario: nil) }
        return nil
    }

    func isReviewed(_ rally: Rally) -> Bool { isNonPoint(rally) || award(for: rally) != nil }
    func isConfirmed(_ rally: Rally) -> Bool { isNonPoint(rally) || award(for: rally)?.automatic == false }

    mutating func scopeReview(to active: Set<UUID>, containsTime: (Double) -> Bool) {
        let previous = inactiveReview
        let entries = (manualEntries + (previous?.manualEntries ?? [])).sorted { $0.time < $1.time }
        let points = awards + (previous?.awards ?? [])
        let ignored = nonPoints.merging(previous?.nonPoints ?? [:]) { current, _ in current }
        let noServe = (noServeSegments ?? []).union(previous?.noServe ?? [])
        let lets = (serviceLets ?? []).union(previous?.lets ?? [])
        let unclear = (sourceUnclear ?? []).union(previous?.unclear ?? [])
        let archived = InactiveReview(manualEntries: entries.filter { !containsTime($0.time) },
                                      awards: points.filter { !active.contains($0.id) },
                                      nonPoints: ignored.filter { !active.contains($0.key) },
                                      noServe: noServe.subtracting(active), lets: lets.subtracting(active),
                                      unclear: unclear.subtracting(active))
        inactiveReview = archived.isEmpty ? nil : archived
        manualEntries = entries.filter { containsTime($0.time) }
        awards = points.filter { active.contains($0.id) }
        nonPoints = ignored.filter { active.contains($0.key) }
        noServeSegments = active.intersection(noServe)
        if noServeSegments?.isEmpty == true { noServeSegments = nil }
        serviceLets = active.intersection(lets)
        if serviceLets?.isEmpty == true { serviceLets = nil }
        sourceUnclear = active.intersection(unclear)
        if sourceUnclear?.isEmpty == true { sourceUnclear = nil }
    }

    mutating func setWinner(_ winner: MatchSide, for rally: Rally, automatic: Bool) {
        if automatic && isNonPoint(rally) { return }
        setNonPoint(rally, ignored: false)
        let old = award(for: rally)
        if automatic && old?.automatic == false { return }
        removeAward(rally.id)
        // Confirming a scorer is independent of moving the score marker.
        let time = old?.time ?? awardTime(for: rally, near: rally.defaultScoreTime)
        awards.append(PointAward(id: rally.id, time: time, winner: winner, automatic: automatic, strokeReviews: old?.winner == winner ? old?.strokeReviews : nil,
                                 inferredReasonPlayer: old?.winner == winner ? old?.inferredReasonPlayer : nil, winningPlay: old?.winner == winner ? old?.winningPlay : nil, initiative: old?.initiative, timingEdited: old?.timingEdited ?? false))
    }

    // Only transfer explicit decisions from the same cut. Inferred service order
    // and visual winner suggestions are not confirmations.
    mutating func fillReviewedPoint(for clip: inout Rally, from other: Rally, board: Scoreboard) {
        guard clip.id == other.id, clip.start == other.start, clip.end == other.end,
              !clip.excludedAsDuplicate, !other.excludedAsDuplicate, !isNonPoint(clip),
              !manualEntries.contains(where: { clip.start <= $0.time && $0.time < clip.end }) else { return }
        let server = clip.serverOverride ?? clip.serveReceiveNote?.server
        if board.isNonPoint(other) {
            if board.isNoServeSegment(other), server == nil, award(for: clip) == nil {
                setNonPoint(clip, ignored: true, noServe: true)
            }
            return
        }
        if server == nil, let otherServer = other.serverOverride {
            clip.serverOverride = otherServer
            clip.serviceRunOffset = other.serviceRunOffset
            clip.serviceRunRevision = other.serviceRunRevision
        }
        guard award(for: clip) == nil, other.isBoundaryConfirmed,
              let point = board.award(for: other), !point.automatic, point.fromSourceScore != true,
              point.time.isFinite, awardTime(for: clip, near: point.time) == point.time else { return }
        clip.boundariesConfirmed = true
        awards.append(PointAward(id: clip.id, time: point.time, winner: point.winner,
                                 automatic: false, timingEdited: true))
        sourceUnclear?.remove(clip.id)
    }

    mutating func applySourceReadings(_ readings: [UUID:MatchSide], candidates: [Rally]) {
        if sourceUnclear == nil { sourceUnclear = [] }
        for clip in candidates where !isNonPoint(clip) && !clip.excludedAsDuplicate {
            let prior = award(for: clip)
            if let prior, !prior.automatic && prior.fromSourceScore != true { continue }
            if let winner = readings[clip.id] {
                setWinner(winner, for: clip, automatic: false)
                if let index = awards.firstIndex(where: { $0.id == clip.id }) { awards[index].fromSourceScore = true }
                sourceUnclear?.remove(clip.id)
            } else {
                removeAward(clip.id)
                sourceUnclear?.insert(clip.id)
            }
        }
    }

    mutating func setStrokeReview(_ entry: StrokeReview, for id: UUID, player: MatchSide, inferred: Bool = false) {
        guard let index = awards.firstIndex(where: { $0.id == id && !$0.automatic }) else { return }
        if awards[index].strokeReviews == nil { awards[index].strokeReviews = [:] }
        awards[index].strokeReviews?[player.rawValue] = entry
        if inferred { awards[index].inferredReasonPlayer = player }
        else if awards[index].inferredReasonPlayer == player { awards[index].inferredReasonPlayer = nil }
        awards[index].fromSourceScore = nil // Keep human-reviewed points on subsequent OCR passes.
    }

    mutating func clearPointReason(for id: UUID, player: MatchSide) {
        guard let index = awards.firstIndex(where: { $0.id == id && !$0.automatic }) else { return }
        awards[index].strokeReviews?.removeValue(forKey: player.rawValue)
        if awards[index].strokeReviews?.isEmpty == true { awards[index].strokeReviews = nil }
        if awards[index].inferredReasonPlayer == player { awards[index].inferredReasonPlayer = nil }
        if awards[index].winner == player { awards[index].winningPlay = nil }
    }

    mutating func setInitiative(_ review: InitiativeReview, for id: UUID) {
        guard let index = awards.firstIndex(where: { $0.id == id && !$0.automatic }) else { return }
        awards[index].initiative = review.isEmpty ? nil : review
    }

    mutating func setWinningPlay(_ play: WinningPlay?, for id: UUID) {
        guard let index = awards.firstIndex(where: { $0.id == id && !$0.automatic }) else { return }
        awards[index].winningPlay = play
    }

    mutating func removeAward(_ id: UUID) {
        awards.removeAll { $0.id == id }
    }

    // The merged rally keeps the second ID, even when its point came from the first.
    // Replace in place so unrelated entries and every annotation keep their order.
    mutating func mergeReviews(from first: Rally, into second: Rally, keeping point: PointAward?) {
        if var point {
            if point.id == first.id { removeAward(second.id) }
            if let index = awards.firstIndex(where: { $0.id == point.id }) {
                point.id = second.id
                awards[index] = point
            }
        }
        removeReview(for: first)
    }

    mutating func removeReview(for rally: Rally) {
        removeAward(rally.id)
        setNonPoint(rally, ignored: false)
    }

    mutating func setNonPoint(_ rally: Rally, ignored: Bool, noServe: Bool = false) {
        serviceLets?.remove(rally.id)
        if serviceLets?.isEmpty == true { serviceLets = nil }
        if ignored {
            if let award = award(for: rally) { removeAward(award.id) }
            nonPoints[rally.id] = rally.pointTime
        } else {
            nonPoints.removeValue(forKey: rally.id)
        }
        if ignored && noServe {
            if noServeSegments == nil { noServeSegments = [] }
            noServeSegments?.insert(rally.id)
        } else {
            noServeSegments?.remove(rally.id)
            if noServeSegments?.isEmpty == true { noServeSegments = nil }
        }
    }

    func hasManualPoint(in clip: Rally) -> Bool {
        hasManualPoint(from: clip.start, to: clip.end)
    }

    func hasManualPoint(from start: Double, to end: Double) -> Bool {
        manualEntries.contains { start <= $0.time && $0.time < end }
    }

    /// The review never retimes an award, even a provisional one. Read the
    /// terminal event's timestamp, not the automatic clip tail.
    mutating func acceptReviewedFinish(_ clip: Rally, review: RallyReviewSuggestion,
                                       service: ServiceTurn?, unresolvedReturn: Bool, verifiedExchange: Bool = false) -> Bool {
        guard !clip.excludedAsDuplicate, !isReviewed(clip), !unresolvedReturn,
              !manualEntries.contains(where: { clip.start <= $0.time && $0.time < clip.end }),
              review.restart == nil, service?.conflictsWithOpeningOrder != true,
              let side = review.winnerEnd,
              let time = review.ending?.time ?? review.finish,
              time.isFinite, time > clip.start, time < clip.end,
              awardTime(for: clip, near: time) == time else { return false }
        let swapped = swapsEnds(at: clip.start, score: score(at: clip.start))
        let winner = swapped ? side.opposite : side
        let serving = service.map { swapped ? $0.player.opposite : $0.player }
        guard review.consistentFinish(in: clip, serving: serving) else { return false }
        if let source = review.sourceWinner, source != winner { return false }
        let net = review.verifiedNet == true && review.ending?.kind == .net
        let corroborated = clip.isBoundaryConfirmed && sourceRegion != nil && review.sourceWinner == winner
        let knownEnds = firstGameLeftPlayer != nil || ((kind == .team || format.pointTarget != nil) &&
            games.last(where: { $0.start <= clip.start })?.leftEndOverride != nil)
        let exchange = verifiedExchange && knownEnds && review.ending?.kind == .unreturned &&
            service != nil && review.ending?.server == service.map { swapped ? $0.player.opposite : $0.player }
        guard (net && knownEnds) || corroborated || exchange else { return false }
        awards.append(PointAward(id: clip.id, time: time, winner: winner, automatic: false, timingEdited: true))
        sourceUnclear?.remove(clip.id)
        return true
    }

    mutating func applyInferred(_ points: [UUID: MatchSide], to rallies: [Rally]) {
        let ids = Set(rallies.map(\.id))
        awards.removeAll { $0.automatic && ids.contains($0.id) && points[$0.id] == nil }
        for rally in rallies {
            if let side = points[rally.id], !isConfirmed(rally) {
                let before = rally.start
                let swapped = swapsEnds(at: before, score: score(at: before))
                setWinner(swapped ? side.opposite : side, for: rally, automatic: true)
            }
        }
    }

    mutating func updateReviewTime(for rally: Rally) {
        if let index = awards.firstIndex(where: { $0.id == rally.id }) {
            let existing = awards[index].time
            if existing < rally.start || existing >= rally.end || gameID(at: existing) != gameID(at: rally.pointTime) {
                awards[index].time = awardTime(for: rally, near: existing)
            }
        }
        if nonPoints[rally.id] != nil { nonPoints[rally.id] = rally.pointTime }
    }

    mutating func addDraftPoint(_ point: PointAward, to rally: Rally) -> Bool {
        guard rally.id == point.id, award(for: rally) == nil, !point.automatic,
              !isNonPoint(rally), !hasManualPoint(in: rally),
              rally.start <= point.time, point.time < rally.end,
              gameID(at: point.time) == gameID(at: rally.pointTime) else { return false }
        awards.append(point)
        return true
    }

    // Splitting changes only the selected award's time. Keep the original
    // confirmation status, source, winner and stroke reviews intact.
    mutating func applySplitTime(_ time: Double, to rally: Rally) {
        guard rally.start <= time, time < rally.end,
              let index = awards.firstIndex(where: { $0.id == rally.id }),
              awards[index].time != time else { return }
        awards[index].time = time
        awards[index].timingEdited = true
    }

    mutating func moveAward(for rally: Rally, to time: Double) {
        guard let index = awards.firstIndex(where: { $0.id == rally.id }) else { return }
        let old = awards[index]
        let time = awardTime(for: rally, near: time)
        guard old.time != time else { return }
        awards[index] = PointAward(id: old.id, time: time, winner: old.winner, automatic: false, strokeReviews: old.strokeReviews, inferredReasonPlayer: old.inferredReasonPlayer, winningPlay: old.winningPlay, initiative: old.initiative, timingEdited: true)
    }

    var initialScore: MatchScore {
        format.showsGames ? openingScore : MatchScore(left: openingScore.left, right: openingScore.right)
    }

    var allChanges: [ScoreCue] { buildTimeline().all }
    var cues: [ScoreCue] { buildTimeline().manual }

    func confirmedGameScores(for rallies: Set<UUID>) -> [ScoreCue] {
        buildTimeline(confirmedRallies: rallies).all
    }

    func openingScore(for game: GameMark, confirmed: [ScoreCue]) -> MatchScore {
        guard game.start > 0 else { return initialScore }
        return confirmed.first { $0.time == game.start }?.score ?? MatchScore()
    }

    private func buildTimeline(confirmedRallies: Set<UUID>? = nil, includePointReasons: Bool = false) -> (all: [ScoreCue], manual: [ScoreCue]) {
        let target = format.pointTarget
        // Reports use marked boundaries, even when normal playback can infer games.
        let scoringFormat = confirmedRallies == nil || target != nil ? format : .singleGame
        var points = awards.filter { award in
            if let confirmedRallies { return !award.automatic && confirmedRallies.contains(award.id) }
            return !onlyConfirmedPoints || !award.automatic
        }.sorted { $0.time < $1.time }[...]
        var changes = manualEntries[...]
        var upcoming = games.dropFirst()
        var current = games.first ?? GameMark(start: 0)
        let markedGames = !upcoming.isEmpty
        var score = initialScore
        var all: [ScoreCue] = []
        var manual: [ScoreCue] = []
        while !points.isEmpty || !changes.isEmpty || !upcoming.isEmpty {
            let pointTime = points.first?.time ?? .infinity
            let changeTime = changes.first?.time ?? .infinity
            if let game = upcoming.first, game.start <= min(pointTime, changeTime) {
                upcoming.removeFirst()
                if target != nil {
                    if let resume = game.resumePoints ?? current.expected {
                        score.left = resume.left
                        score.right = resume.right
                    }
                } else {
                    score.left = 0
                    score.right = 0
                    if startsNewMatchup(game, after: current) {
                        score.leftGames = 0
                        score.rightGames = 0
                    }
                }
                current = game
                all.append(ScoreCue(time: game.start, score: score))
            } else if pointTime <= changeTime, let point = points.popFirst() {
                let before = score
                score.adjustPoint(for: point.winner, by: 1, format: scoringFormat, markedGames: markedGames)
                if score != before {
                    let reason = includePointReasons ? pointReason(for: point, in: current) : nil
                    all.append(ScoreCue(time: point.time, score: score, pointReason: reason))
                }
            } else if let change = changes.popFirst() {
                for action in change.changes { action.apply(to: &score, format: scoringFormat, markedGames: markedGames) }
                let cue = ScoreCue(time: change.time, score: score)
                manual.append(cue)
                all.append(cue)
            }
        }
        return (all, manual)
    }

    private func pointReason(for point: PointAward, in game: GameMark) -> String? {
        guard !point.automatic, let reviews = point.strokeReviews else { return nil }
        let preferred = markedPlayer ?? point.winner.opposite
        for side in [preferred, preferred.opposite] {
            let won = side == point.winner
            guard let review = reviews[side.rawValue], review.complete(won: won) else { continue }
            let reason: String
            switch review.stroke {
            case .unclear: continue
            case .opponentServe, .opponentError: reason = review.stroke.rawValue
            default:
                guard review.mainScenario != "只记拍次", let label = review.reasonLabel else { continue }
                reason = label
            }
            return lineupName(side, in: game) + (won ? "得分" : "失分") + " · " + reason
        }
        return nil
    }

    struct PointReasonCue: Equatable, Sendable {
        let start: Double
        let end: Double
        let title: String
    }

    func pointReasonCues() -> [PointReasonCue] {
        guard showsPointReasons == true else { return [] }
        return pointReasonCues(from: buildTimeline(includePointReasons: true).all, until: .infinity)
    }

    func pointReasonCues(for ranges: [CMTimeRange]) -> [PointReasonCue] {
        pointReasonCues(slices: ranges.map { ExportSlice(source: $0) })
    }

    func pointReasonCues(slices: [ExportSlice]) -> [PointReasonCue] {
        guard showsPointReasons == true else { return [] }
        let changes = buildTimeline(includePointReasons: true).all
        var outputChanges: [ScoreCue] = []
        var outputStart = 0.0
        var previousEnd: Double?
        var previousChange: Int?
        for slice in slices {
            let range = slice.source
            let start = range.start.seconds
            let end = range.end.seconds
            let openingChange = changes.lastIndex { $0.time <= start }
            let opening = openingChange.map { changes[$0] }
            // Continue through a forward cut only if the same score event still applies.
            if previousEnd == nil || start < (previousEnd ?? start) || openingChange != previousChange {
                let reason = opening?.time == start ? opening?.pointReason : nil
                outputChanges.append(ScoreCue(time: outputStart, score: opening?.score ?? initialScore, pointReason: reason))
            }
            for change in changes where start < change.time && change.time < end {
                outputChanges.append(ScoreCue(time: outputStart + slice.offset(at: change.time), score: change.score,
                                              pointReason: change.pointReason))
            }
            previousChange = changes.lastIndex { $0.time < end }
            previousEnd = end
            outputStart += slice.duration.seconds
        }
        return pointReasonCues(from: outputChanges, until: outputStart)
    }

    private func pointReasonCues(from changes: [ScoreCue], until end: Double) -> [PointReasonCue] {
        changes.enumerated().compactMap { index, change in
            guard let title = change.pointReason else { return nil }
            let nextTime = index + 1 < changes.count ? changes[index + 1].time : end
            let cutoff = min(change.time + 4, nextTime)
            guard cutoff > change.time else { return nil }
            return PointReasonCue(start: change.time, end: cutoff, title: title)
        }
    }

    /// Rebase source timestamps onto the exported movie and carry in the score at every cut.
    struct ServiceSpan: Sendable {
        let start: Double
        let end: Double
        let player: MatchSide?
    }

    func serviceSpans(for rallies: [Rally]) -> [ServiceSpan] {
        games.flatMap { game in
            let clips = rallies.filter { gameID(at: $0.pointTime) == game.id }.sorted { $0.start < $1.start }
            let turns = serviceTurns(in: clips)
            return clips.map { ServiceSpan(start: $0.start, end: $0.end, player: turns[$0.id]?.player) }
        }.sorted { $0.start < $1.start }
    }

    func timeline(for ranges: [CMTimeRange], service: [ServiceSpan] = []) -> [ScoreCue] {
        timeline(slices: ranges.map { ExportSlice(source: $0) }, service: service)
    }

    func timeline(slices: [ExportSlice], service: [ServiceSpan] = []) -> [ScoreCue] {
        var result: [ScoreCue] = []
        var outputStart = 0.0
        let changes = allChanges
        var boundaries = service.flatMap { [$0.start, $0.end] } + changes.map(\.time)
        // A switch can occur between points or in a gap omitted from the movie.
        // A continuous export must also revert to the next game's own order.
        boundaries += gameStarts
        boundaries += games.flatMap { $0.stripSwitches ?? [] }
        for slice in slices {
            let range = slice.source
            let start = range.start.seconds
            let end = range.end.seconds
            let times = Set(boundaries.filter { $0 > start && $0 < end }).union([start]).sorted()
            for time in times {
                let score = displayScore(at: time, changes: changes)
                let server = service.last { $0.start <= time && time < $0.end }?.player
                let cue = ScoreCue(time: outputStart + slice.offset(at: time), score: score, server: server,
                                   swapped: stripIsSwapped(at: time, score: score), lineup: lineup(at: time),
                                   segmentStart: format.pointTarget == nil ? nil : gameID(at: time))
                if result.last?.score != score || result.last?.server != server || result.last?.swapped != cue.swapped ||
                    result.last?.lineup != cue.lineup {
                    result.append(cue)
                }
            }
            outputStart += slice.duration.seconds
        }
        return result
    }
}

extension Scoreboard {
    func badge(score: MatchScore, swapped: Bool, server: MatchSide? = nil, lineup: GameLineup? = nil,
               pixelScale: CGFloat = 2) -> CGImage? {
        let left = lineupName(swapped ? .right : .left, lineup: lineup)
        let right = lineupName(swapped ? .left : .right, lineup: lineup)
        let displayed = swapped ? MatchScore(left: score.right, right: score.left, leftGames: score.rightGames, rightGames: score.leftGames) : score
        return ScoreboardRendering.image(left: left, right: right, score: displayed, format: format,
                                         pixelScale: pixelScale, strip: position == .topCenter, server: swapped ? server?.opposite : server)
    }
}

enum ScoreboardRendering {
    static let stripSize = CGSize(width: 520, height: 56)

    static func artboard(for format: MatchFormat) -> CGSize {
        format.showsGames ? CGSize(width: 320, height: 96) : CGSize(width: 276, height: 76)
    }

    static func fadeDigits(on layer: CALayer, board: Scoreboard, previous: MatchScore, swapped: Bool,
                           start: CFTimeInterval, duration: CFTimeInterval = 0.16, scale: CGFloat = 2) {
        guard board.fadesScoreChanges != false, duration > 0,
              let image = board.badge(score: previous, swapped: swapped, pixelScale: scale) else { return }
        let strip = board.position == .topCenter
        let size = strip ? stripSize : artboard(for: board.format)
        let width: CGFloat = strip ? 150 : (board.format.showsGames ? 116 : 65)
        let x = strip ? (size.width - width) / 2 : size.width - width
        let frame = CGRect(x: x / size.width, y: 0, width: width / size.width, height: 1)
        let crop = frame.applying(CGAffineTransform(scaleX: CGFloat(image.width), y: CGFloat(image.height)))
        guard let digits = image.cropping(to: crop) else { return }
        let cover = CALayer()
        cover.name = "previousDigits"
        cover.frame = frame.applying(CGAffineTransform(scaleX: layer.bounds.width, y: layer.bounds.height))
        cover.contents = digits
        cover.opacity = 0
        layer.addSublayer(cover)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.beginTime = start
        fade.duration = duration
        fade.isRemovedOnCompletion = false
        cover.add(fade, forKey: "fade")
    }

    private static let reasonHeight: CGFloat = 38

    static func reasonRect(attachedTo badge: CGRect, position: ScoreboardPosition, format: MatchFormat,
                           artworkWidth: CGFloat) -> CGRect {
        let scale = badge.width / (position == .topCenter ? stripSize.width : artboard(for: format).width)
        let width = artworkWidth * scale
        let height = reasonHeight * scale
        let gap = 6 * scale
        switch position {
        case .topCenter:
            return CGRect(x: badge.midX - width / 2, y: badge.maxY + gap, width: width, height: height)
        case .topLeft:
            return CGRect(x: badge.minX, y: badge.maxY + gap, width: width, height: height)
        case .topRight:
            return CGRect(x: badge.maxX - width, y: badge.maxY + gap, width: width, height: height)
        case .bottomLeft:
            return CGRect(x: badge.minX, y: badge.minY - gap - height, width: width, height: height)
        case .bottomRight:
            return CGRect(x: badge.maxX - width, y: badge.minY - gap - height, width: width, height: height)
        }
    }

    static func reasonImage(_ title: String, pixelScale: CGFloat = 2) -> (image: CGImage, width: CGFloat)? {
        let font = CTFontCreateWithName("PingFangSC-Semibold" as CFString, 18, nil)
        let text = NSAttributedString(string: title, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        let textWidth = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text), nil, nil, nil)
        let artworkWidth = min(480, max(120, CGFloat(ceil(textWidth)) + 44))
        let width = Int(ceil(artworkWidth * pixelScale))
        let height = Int(ceil(reasonHeight * pixelScale))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.scaleBy(x: pixelScale, y: pixelScale)
        let panel = CGRect(x: 0, y: 0, width: artworkWidth, height: reasonHeight)
        context.setFillColor(color(17, 38, 62).copy(alpha: 0.96) ?? color(17, 38, 62))
        context.addPath(CGPath(roundedRect: panel, cornerWidth: 7, cornerHeight: 7, transform: nil))
        context.fillPath()
        context.setFillColor(color(255, 211, 120))
        context.fillEllipse(in: CGRect(x: 13, y: 15, width: 8, height: 8))
        draw(title, font: font, in: CGRect(x: 29, y: 0, width: panel.width - 41, height: panel.height),
             centered: false, context: context)
        guard let image = context.makeImage() else { return nil }
        return (image, artworkWidth)
    }

    // Render once per movie. Keep the two-tone wordmark below the analysis cards.
    static func studioWordmark() -> CGImage? {
        guard let context = CGContext(data: nil, width: 420, height: 116, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.scaleBy(x: 4, y: 4)
        context.setFillColor(CGColor(red: 0.06, green: 0.15, blue: 0.25, alpha: 0.74))
        context.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: 105, height: 29),
                               cornerWidth: 8, cornerHeight: 8, transform: nil))
        context.fillPath()
        let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, 21, nil)
        draw("88", font: font, in: CGRect(x: 10, y: 0, width: 26, height: 29), centered: false,
             context: context, tint: color(255, 211, 120))
        draw("studio", font: font, in: CGRect(x: 34, y: 0, width: 65, height: 29), centered: false, context: context)
        return context.makeImage()
    }

    static func addOverlay(
        _ board: Scoreboard,
        slices: [ExportSlice],
        service: [Scoreboard.ServiceSpan] = [],
        duration: CMTime,
        analysisCards: [CGImage] = [],
        showScoreboard: Bool? = nil,
        studioLogo: Bool = false,
        to composition: AVMutableVideoComposition
    ) {
        let size = composition.renderSize
        let overlay = CALayer()
        overlay.frame = CGRect(origin: .zero, size: size)
        let video = CALayer()
        video.frame = overlay.bounds
        overlay.addSublayer(video)

        let drawBadge = showScoreboard ?? (board.enabled || board.sourceRegion == nil)
        let cues = drawBadge ? board.timeline(slices: slices, service: service) : []
        let placement = board.position.rect(in: size, format: board.format, sizeFactor: board.sizeFactor)
        let frame = CGRect(x: placement.minX, y: size.height - placement.maxY,
                           width: placement.width, height: placement.height)
        let badge = CALayer()
        badge.frame = frame
        badge.masksToBounds = true
        if drawBadge { overlay.addSublayer(badge) }
        let pixelScale = min(4, max(2, ceil(frame.width / artboard(for: board.format).width)))
        for (index, cue) in cues.enumerated() {
            let score = CALayer()
            score.frame = badge.bounds
            score.contents = board.badge(score: cue.score, swapped: cue.swapped, server: cue.server, lineup: cue.lineup, pixelScale: pixelScale)
            score.contentsScale = pixelScale
            if cues.count > 1 {
                score.opacity = 0
                let end = index + 1 < cues.count ? cues[index + 1].time : duration.seconds
                let animation = CABasicAnimation(keyPath: "opacity")
                animation.beginTime = AVCoreAnimationBeginTimeAtZero + cue.time
                animation.duration = end - cue.time
                animation.fromValue = 1
                animation.toValue = 1
                animation.isRemovedOnCompletion = false
                score.add(animation, forKey: "score")
                if index > 0, cues[index - 1].segmentStart == cue.segmentStart,
                   cues[index - 1].swapped == cue.swapped, cues[index - 1].lineup == cue.lineup,
                   cues[index - 1].score != cue.score {
                    fadeDigits(on: score, board: board, previous: cues[index - 1].score, swapped: cue.swapped,
                               start: animation.beginTime, duration: min(0.16, animation.duration), scale: pixelScale)
                }
            }
            badge.addSublayer(score)
        }

        if drawBadge, board.showsPointReasons == true {
            for cue in board.pointReasonCues(slices: slices) {
                guard let artwork = reasonImage(cue.title, pixelScale: pixelScale) else { continue }
                let rect = reasonRect(attachedTo: placement, position: board.position, format: board.format,
                                      artworkWidth: artwork.width)
                let label = CALayer()
                label.frame = CGRect(x: rect.minX, y: size.height - rect.maxY, width: rect.width, height: rect.height)
                label.contents = artwork.image
                label.opacity = 0
                let show = CABasicAnimation(keyPath: "opacity")
                show.beginTime = AVCoreAnimationBeginTimeAtZero + cue.start
                show.duration = cue.end - cue.start
                show.fromValue = 1
                show.toValue = 1
                show.isRemovedOnCompletion = false
                label.add(show, forKey: "reason")
                overlay.addSublayer(label)
            }
        }

        if studioLogo, let wordmark = studioWordmark() {
            let width = min(size.width * 0.15, size.height * 0.18)
            let inset = min(size.width, size.height) * 0.035
            let useLeft = (drawBadge && board.position == .bottomRight) || (board.sourceRegion?.rect.midX ?? 0) > 0.5
            let mark = CALayer()
            mark.frame = CGRect(x: useLeft ? inset : size.width - inset - width, y: inset,
                                width: width, height: width * 29 / 105)
            mark.contents = wordmark
            overlay.addSublayer(mark)
        }

        for (index, analysisCard) in analysisCards.enumerated() {
            let card = CALayer()
            card.frame = overlay.bounds
            card.backgroundColor = CGColor(red: 0.06, green: 0.15, blue: 0.25, alpha: 1)
            card.contents = analysisCard
            card.contentsGravity = .resizeAspect
            card.opacity = 0
            let show = CABasicAnimation(keyPath: "opacity")
            show.beginTime = AVCoreAnimationBeginTimeAtZero + duration.seconds + Double(index) * ShareVideo.cardSeconds
            show.duration = ShareVideo.cardSeconds
            show.fromValue = 1
            show.toValue = 1
            show.fillMode = .forwards
            show.isRemovedOnCompletion = false
            card.add(show, forKey: "analysis")
            overlay.addSublayer(card)
        }

        composition.animationTool = AVVideoCompositionCoreAnimationTool(
            postProcessingAsVideoLayer: video, in: overlay
        )
    }

    static func image(left: String, right: String, score: MatchScore, format: MatchFormat = .singleGame,
                      pixelScale: CGFloat = 2, strip: Bool = false, server: MatchSide? = nil) -> CGImage? {
        let size = strip ? stripSize : artboard(for: format)
        let width = Int(ceil(size.width * pixelScale))
        let height = Int(ceil(size.height * pixelScale))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.scaleBy(x: pixelScale, y: pixelScale)
        context.textMatrix = .identity
        if strip {
            context.setFillColor(CGColor(red: 0.055, green: 0.11, blue: 0.18, alpha: 0.91))
            context.fill(CGRect(origin: .zero, size: size))
            context.setStrokeColor(CGColor(gray: 1, alpha: 0.055))
            for x in stride(from: -60, to: 520, by: 6) {
                context.move(to: CGPoint(x: x, y: 0))
                context.addLine(to: CGPoint(x: x + 54, y: 56))
            }
            context.strokePath()
            context.setFillColor(color(10, 22, 36))
            context.beginPath()
            context.addLines(between: [CGPoint(x: 172,y: 0), CGPoint(x: 192,y: 56), CGPoint(x: 353,y: 56), CGPoint(x: 333,y: 0)])
            context.closePath()
            context.fillPath()
            let edge = color(162, 206, 255)
            if let glow = CGGradient(colorsSpace: colorSpace, colors: [
                edge.copy(alpha: 0.65)!, edge.copy(alpha: 0)!
            ] as CFArray, locations: [0, 1]) {
                for x: CGFloat in [84, 436] {
                    for depth: CGFloat in [12, 1.8] {
                        context.saveGState()
                        context.translateBy(x: x, y: 55)
                        context.scaleBy(x: 78, y: depth)
                        context.drawRadialGradient(glow, startCenter: .zero, startRadius: 0,
                                                   endCenter: .zero, endRadius: 1, options: [])
                        context.restoreGState()
                    }
                }
            }
            var italic = CGAffineTransform(a: 1,b: 0,c: 0.13,d: 1,tx: 0,ty: 0)
            let nameFont = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, 23, &italic)
            let pointsFont = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, 31, &italic)
            for (side, name, center) in [(MatchSide.left, left, CGFloat(87.5)), (.right, right, CGFloat(432.5))] {
                let textFrame = CGRect(x: center - 63, y: 0, width: 126, height: 56)
                let width = drawPlayerName(name, font: nameFont, in: textFrame, centered: true, context: context)
                if side == server {
                    let direction: CGFloat = side == .left ? -1 : 1
                    paddle(in: context, x: center + direction * (width / 2 + 12), y: 28)
                }
            }
            draw("\(score.left):\(score.right)", font: pointsFont, in: CGRect(x: 185,y: 0,width: 150,height: 56),
                 centered: true, context: context, tint: color(255, 211, 120))
            return context.makeImage()
        }
        let panel = CGMutablePath()
        panel.addLines(between: [
            CGPoint(x: 0, y: 0),
            CGPoint(x: 0, y: size.height),
            CGPoint(x: size.width - 9, y: size.height),
            CGPoint(x: size.width, y: size.height - 9),
            CGPoint(x: size.width, y: 0),
        ])
        panel.closeSubpath()
        context.addPath(panel)
        context.clip()

        let rowHeight: CGFloat = 38
        let scoreWidth: CGFloat = 65
        let gamesWidth: CGFloat = format.showsGames ? 51 : 0
        let scoreX = size.width - scoreWidth
        let gamesX = scoreX - gamesWidth
        let nameFont = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, 21, nil)
        let digitsFont = CTFontCreateWithName("Menlo-Bold" as CFString, 28, nil)
        let gamesFont = CTFontCreateWithName("Menlo-Bold" as CFString, 22, nil)
        let rows = [(left, score.left, score.right, score.leftGames),
                    (right, score.right, score.left, score.rightGames)]
        for (index, (name, points, opponent, games)) in rows.enumerated() {
            let y = CGFloat(1 - index) * rowHeight
            let row = CGRect(x: 0, y: y, width: size.width, height: rowHeight)
            context.setFillColor(index == 0 ? color(26, 18, 43) : color(19, 15, 33))
            context.fill(row)

            // A compact color key distinguishes the two names without implying serve order.
            let marker = CGRect(x: 10, y: y + 9, width: 4, height: rowHeight - 18)
            context.setFillColor(index == 0 ? color(177, 112, 255) : color(255, 105, 165))
            context.fill(marker)

            let tile = CGRect(x: scoreX, y: y, width: scoreWidth, height: rowHeight)
            if points > opponent, let gradient = CGGradient(
                colorsSpace: colorSpace,
                colors: [color(98, 42, 160), color(153, 39, 115)] as CFArray,
                locations: nil
            ) {
                context.saveGState()
                context.clip(to: tile)
                context.drawLinearGradient(gradient, start: CGPoint(x: tile.minX, y: tile.minY),
                                           end: CGPoint(x: tile.maxX, y: tile.midY), options: [])
                context.restoreGState()
            } else {
                context.setFillColor(color(54, 38, 84))
                context.fill(tile)
            }

            if format.showsGames {
                let gamesTile = CGRect(x: gamesX, y: y, width: gamesWidth, height: rowHeight)
                context.setFillColor(games == 2 ? color(101, 56, 149) : color(37, 27, 58))
                context.fill(gamesTile)
                draw(String(games), font: gamesFont, in: gamesTile, centered: true, context: context)
            }
            if (index == 0 ? MatchSide.left : .right) == server { paddle(in: context, x: 22, y: y + 19) }
            drawPlayerName(name, font: nameFont, in: CGRect(x: 35, y: y, width: gamesX - 45, height: rowHeight),
                           centered: false, context: context)
            draw(String(points), font: digitsFont, in: tile, centered: true, context: context)
        }
        if format.showsGames {
            let headerY = rowHeight * 2
            let headerHeight = size.height - headerY
            let headerFont = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, 13, nil)
            context.setFillColor(color(36, 26, 56))
            context.fill(CGRect(x: 0, y: headerY, width: size.width, height: headerHeight))
            draw("三局两胜", font: headerFont, in: CGRect(x: 12, y: headerY, width: gamesX - 20, height: headerHeight),
                 centered: false, context: context)
            draw("局", font: headerFont, in: CGRect(x: gamesX, y: headerY, width: gamesWidth, height: headerHeight),
                 centered: true, context: context)
            draw("分", font: headerFont, in: CGRect(x: scoreX, y: headerY, width: scoreWidth, height: headerHeight),
                 centered: true, context: context)
        }
        context.setFillColor(CGColor(gray: 1, alpha: 0.15))
        context.fill(CGRect(x: 0, y: rowHeight - 0.5, width: size.width, height: 1))
        context.setStrokeColor(CGColor(gray: 1, alpha: 0.16))
        context.setLineWidth(1.5)
        context.addPath(panel)
        context.strokePath()
        return context.makeImage()
    }

    private static func paddle(in ctx: CGContext, x: CGFloat, y: CGFloat) {
        ctx.saveGState()
        ctx.translateBy(x: x, y: y)
        ctx.rotate(by: -0.55)
        ctx.setFillColor(color(255, 211, 120))
        ctx.fillEllipse(in: CGRect(x: -6, y: -2, width: 12, height: 15))
        ctx.fill(CGRect(x: -2, y: -9, width: 4, height: 9))
        ctx.restoreGState()
    }

    @discardableResult
    private static func drawPlayerName(_ name: String, font: CTFont, in frame: CGRect,
                                       centered: Bool, context: CGContext) -> CGFloat {
        let text = NSAttributedString(string: name, attributes: [.init(kCTFontAttributeName as String): font])
        let width = CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text), nil, nil, nil))
        let size = CTFontGetSize(font)
        let fitted = size * min(1, (frame.width - 1) / max(1, width))
        let pair = name.components(separatedBy: " / ")
        if fitted < 15, pair.count == 2 {
            let half = frame.height / 2
            let small = CTFontCreateCopyWithAttributes(font, min(18, half - 3), nil, nil)
            let top = CGRect(x: frame.minX, y: frame.midY, width: frame.width, height: half)
            let first = draw(pair[0], font: small, in: top, centered: centered, context: context)
            let second = draw(pair[1], font: small, in: top.offsetBy(dx: 0, dy: -half), centered: centered, context: context)
            return max(first, second)
        }
        let scaled = fitted < size ? CTFontCreateCopyWithAttributes(font, max(15, fitted), nil, nil) : font
        return draw(name, font: scaled, in: frame, centered: centered, context: context)
    }

    @discardableResult
    private static func draw(_ value: String, font: CTFont, in frame: CGRect, centered: Bool, context: CGContext, tint: CGColor = color(250, 247, 255)) -> CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): tint,
        ]
        let raw = CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: attributes))
        let glyph = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
        let line = CTLineCreateTruncatedLine(raw, Double(frame.width), .end, glyph) ?? raw
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let textWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        let offset = centered ? max(0, (frame.width - textWidth) / 2) : 0
        context.saveGState()
        context.clip(to: frame)
        context.textPosition = CGPoint(x: frame.minX + offset, y: frame.minY + (frame.height - ascent + descent) / 2)
        CTLineDraw(line, context)
        context.restoreGState()
        return min(textWidth, frame.width)
    }

    private static func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> CGColor {
        CGColor(red: red / 255, green: green / 255, blue: blue / 255, alpha: 1)
    }
}
