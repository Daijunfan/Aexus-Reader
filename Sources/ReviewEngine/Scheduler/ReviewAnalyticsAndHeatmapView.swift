import Foundation
import SwiftUI
import AppKit
import MarginCore

// MARK: - Review Analytics & 365-Day Heatmap Data Models (CLI --json & GUI Ready)

public struct ReviewHeatmapDay: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String { dateKey }
    public let dateKey: String // "YYYY-MM-DD"
    public let date: Date
    public let weekdayIndex: Int // 0 = Sun ... 6 = Sat
    public let weekColumn: Int   // 0 ..< 53
    public let count: Int
    public let againCount: Int
    public let hardCount: Int
    public let goodCount: Int
    public let easyCount: Int
    public let totalDurationMs: Int
    public let intensityLevel: Int // 0...4

    public var passRate: Double {
        guard count > 0 else { return 1.0 }
        return Double(hardCount + goodCount + easyCount) / Double(count)
    }

    public init(
        dateKey: String,
        date: Date,
        weekdayIndex: Int,
        weekColumn: Int,
        count: Int,
        againCount: Int,
        hardCount: Int,
        goodCount: Int,
        easyCount: Int,
        totalDurationMs: Int,
        intensityLevel: Int
    ) {
        self.dateKey = dateKey
        self.date = date
        self.weekdayIndex = weekdayIndex
        self.weekColumn = weekColumn
        self.count = count
        self.againCount = againCount
        self.hardCount = hardCount
        self.goodCount = goodCount
        self.easyCount = easyCount
        self.totalDurationMs = totalDurationMs
        self.intensityLevel = intensityLevel
    }
}

public struct ReviewForecastDay: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: Int { dayOffset }
    public let dayOffset: Int
    public let dateKey: String
    public let shortLabel: String
    public let dueCount: Int
    public let learningCount: Int
    public let reviewCount: Int

    public init(
        dayOffset: Int,
        dateKey: String,
        shortLabel: String,
        dueCount: Int,
        learningCount: Int,
        reviewCount: Int
    ) {
        self.dayOffset = dayOffset
        self.dateKey = dateKey
        self.shortLabel = shortLabel
        self.dueCount = dueCount
        self.learningCount = learningCount
        self.reviewCount = reviewCount
    }
}

public struct StabilityBucket: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let count: Int
    public let ratio: Double

    public init(id: String, label: String, count: Int, ratio: Double) {
        self.id = id
        self.label = label
        self.count = count
        self.ratio = ratio
    }
}

public struct DeckSummaryMetric: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String { "\(studySetID ?? "all")::\(deckName)" }
    public let studySetID: String?
    public let deckName: String
    public let totalCount: Int
    public let newCount: Int
    public let learningCount: Int
    public let dueReviewCount: Int
    public let averageStability: Double
    public let averageRetrievability: Double

    public var totalDueNow: Int {
        newCount + learningCount + dueReviewCount
    }

    public init(
        studySetID: String?,
        deckName: String,
        totalCount: Int,
        newCount: Int,
        learningCount: Int,
        dueReviewCount: Int,
        averageStability: Double,
        averageRetrievability: Double
    ) {
        self.studySetID = studySetID
        self.deckName = deckName
        self.totalCount = totalCount
        self.newCount = newCount
        self.learningCount = learningCount
        self.dueReviewCount = dueReviewCount
        self.averageStability = averageStability
        self.averageRetrievability = averageRetrievability
    }
}

public struct ReviewStatsReport: Codable, Equatable, Sendable {
    public let generatedAt: Date
    public let totalCards: Int
    public let dueNowCount: Int
    public let newCount: Int
    public let learningCount: Int
    public let reviewCount: Int
    public let relearningCount: Int
    public let reviewedTodayCount: Int
    public let totalReviewsAllTime: Int
    public let todayRetentionRate: Double
    public let overallRetentionRate: Double
    public let averageRetrievability: Double
    public let averageStabilityDays: Double
    public let averageDifficulty: Double
    public let todayStudySeconds: Double
    public let currentStreakDays: Int
    public let longestStreakDays: Int
    public let activeDaysLast365: Int
    public let heatmap365: [ReviewHeatmapDay]
    public let forecast14Days: [ReviewForecastDay]
    public let stabilityDistribution: [StabilityBucket]
    public let deckBreakdowns: [DeckSummaryMetric]
}

// MARK: - High-Speed Analytics Engine

public enum ReviewAnalyticsEngine {
    public static func computeStats(
        studySetID: String? = nil,
        deckName: String? = nil,
        in database: MarginDatabase,
        scheduler: FSRSv5Scheduler = .standard,
        now: Date = Date()
    ) -> ReviewStatsReport {
        var cards = database.listFlashcards(studySetID: studySetID)
        var logs = database.listReviewLogs(studySetID: studySetID)
        if studySetID == nil {
            let trashedSetIDs = Set(database.listStudySets(includeTrashed: true).filter(\.isTrashed).map(\.id))
            if !trashedSetIDs.isEmpty {
                cards = cards.filter { !trashedSetIDs.contains($0.studySetID) }
                logs = logs.filter { !trashedSetIDs.contains($0.studySetID) }
            }
        }
        if let deckName, !deckName.isEmpty {
            let matchingCardIDs = Set(cards.filter { $0.deckName == deckName }.map(\.id))
            cards = cards.filter { $0.deckName == deckName }
            logs = logs.filter { matchingCardIDs.contains($0.cardID) }
        }
        return computeStats(cards: cards, logs: logs, scheduler: scheduler, now: now)
    }

    public static func computeStats(
        cards: [Flashcard],
        logs: [ReviewLog],
        scheduler: FSRSv5Scheduler = .standard,
        now: Date = Date()
    ) -> ReviewStatsReport {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let todayStart = cal.startOfDay(for: now)
        let tomorrowStart = cal.date(byAdding: .day, value: 1, to: todayStart) ?? now.addingTimeInterval(86400)

        var dueNowCount = 0
        var newCount = 0
        var learningCount = 0
        var reviewCount = 0
        var relearningCount = 0
        var studiedStabilitySum = 0.0
        var studiedDifficultySum = 0.0
        var studiedRetrievabilitySum = 0.0
        var studiedCardCount = 0

        for card in cards {
            if card.dueAt <= now {
                dueNowCount += 1
            }
            switch card.state {
            case .new:
                newCount += 1
            case .learning:
                learningCount += 1
            case .review:
                reviewCount += 1
            case .relearning:
                relearningCount += 1
            }
            if card.state != .new {
                let s = card.stability > 0 ? card.stability : max(0.2, card.sm2Interval)
                studiedStabilitySum += s
                studiedDifficultySum += FSRSv5Scheduler.clampDifficulty(card.difficulty)
                studiedRetrievabilitySum += scheduler.retrievability(of: card, at: now)
                studiedCardCount += 1
            }
        }

        let avgStability = studiedCardCount > 0 ? (studiedStabilitySum / Double(studiedCardCount)) : 0.0
        let avgDifficulty = studiedCardCount > 0 ? (studiedDifficultySum / Double(studiedCardCount)) : 5.0
        let avgRetrievability = studiedCardCount > 0 ? (studiedRetrievabilitySum / Double(studiedCardCount)) : 1.0

        // Aggregate logs by day key "YYYY-MM-DD"
        struct DayAccumulator {
            var count = 0
            var again = 0
            var hard = 0
            var good = 0
            var easy = 0
            var durationMs = 0
        }
        var dayBuckets: [String: DayAccumulator] = [:]
        var todayLogsCount = 0
        var todayPassedCount = 0
        var todayDurationMs = 0
        var allPassedCount = 0

        for log in logs {
            let key = formatDateKey(log.reviewedAt, calendar: cal)
            var acc = dayBuckets[key, default: DayAccumulator()]
            acc.count += 1
            acc.durationMs += max(0, log.durationMs)
            switch log.rating {
            case .again: acc.again += 1
            case .hard:
                acc.hard += 1
                allPassedCount += 1
            case .good:
                acc.good += 1
                allPassedCount += 1
            case .easy:
                acc.easy += 1
                allPassedCount += 1
            }
            dayBuckets[key] = acc

            if log.reviewedAt >= todayStart && log.reviewedAt < tomorrowStart {
                todayLogsCount += 1
                todayDurationMs += max(0, log.durationMs)
                if log.rating != .again {
                    todayPassedCount += 1
                }
            }
        }

        let todayRetention = todayLogsCount > 0 ? Double(todayPassedCount) / Double(todayLogsCount) : 1.0
        let overallRetention = logs.isEmpty ? 1.0 : Double(allPassedCount) / Double(logs.count)

        // Align 53-week x 7-day heatmap ending at the end of current week (Sunday-Saturday)
        let todayWeekday = cal.component(.weekday, from: todayStart) - 1 // 0 = Sun ... 6 = Sat
        let endOfCurrentWeek = cal.date(byAdding: .day, value: 6 - todayWeekday, to: todayStart) ?? todayStart
        let totalGridDays = 53 * 7 // 371 cells covering full 365 days aligned to Sunday rows
        let gridStart = cal.date(byAdding: .day, value: -(totalGridDays - 1), to: endOfCurrentWeek) ?? todayStart

        // Determine dynamic non-zero quartiles for crisp 1..4 color intensity scaling
        let recentCounts: [Int] = (0..<365).compactMap { offset in
            guard let d = cal.date(byAdding: .day, value: -offset, to: todayStart) else { return nil }
            let c = dayBuckets[formatDateKey(d, calendar: cal)]?.count ?? 0
            return c > 0 ? c : nil
        }.sorted()

        let q1 = recentCounts.isEmpty ? 2 : max(1, recentCounts[recentCounts.count / 4])
        let q2 = recentCounts.isEmpty ? 6 : max(q1 + 1, recentCounts[recentCounts.count / 2])
        let q3 = recentCounts.isEmpty ? 15 : max(q2 + 1, recentCounts[(recentCounts.count * 3) / 4])

        func intensity(for count: Int) -> Int {
            if count <= 0 { return 0 }
            if count <= q1 { return 1 }
            if count <= q2 { return 2 }
            if count <= q3 { return 3 }
            return 4
        }

        var heatmap: [ReviewHeatmapDay] = []
        heatmap.reserveCapacity(totalGridDays)
        var activeDaysLast365 = 0
        let window365Start = cal.date(byAdding: .day, value: -364, to: todayStart) ?? todayStart

        for i in 0..<totalGridDays {
            let cellDate = cal.date(byAdding: .day, value: i, to: gridStart) ?? todayStart
            let key = formatDateKey(cellDate, calendar: cal)
            let acc = dayBuckets[key] ?? DayAccumulator()
            let weekCol = i / 7
            let weekdayIdx = i % 7
            if cellDate >= window365Start && cellDate <= todayStart && acc.count > 0 {
                activeDaysLast365 += 1
            }
            heatmap.append(
                ReviewHeatmapDay(
                    dateKey: key,
                    date: cellDate,
                    weekdayIndex: weekdayIdx,
                    weekColumn: weekCol,
                    count: acc.count,
                    againCount: acc.again,
                    hardCount: acc.hard,
                    goodCount: acc.good,
                    easyCount: acc.easy,
                    totalDurationMs: acc.durationMs,
                    intensityLevel: intensity(for: acc.count)
                )
            )
        }

        // Compute current & longest daily streak
        var currentStreak = 0
        var checkCursor = todayStart
        if (dayBuckets[formatDateKey(todayStart, calendar: cal)]?.count ?? 0) == 0,
           let yesterday = cal.date(byAdding: .day, value: -1, to: todayStart),
           (dayBuckets[formatDateKey(yesterday, calendar: cal)]?.count ?? 0) > 0 {
            checkCursor = yesterday
        }
        while (dayBuckets[formatDateKey(checkCursor, calendar: cal)]?.count ?? 0) > 0 {
            currentStreak += 1
            guard let prev = cal.date(byAdding: .day, value: -1, to: checkCursor) else { break }
            checkCursor = prev
        }

        var longestStreak = 0
        var runningStreak = 0
        for offset in stride(from: 365, through: 0, by: -1) {
            guard let d = cal.date(byAdding: .day, value: -offset, to: todayStart) else { continue }
            if (dayBuckets[formatDateKey(d, calendar: cal)]?.count ?? 0) > 0 {
                runningStreak += 1
                if runningStreak > longestStreak { longestStreak = runningStreak }
            } else {
                runningStreak = 0
            }
        }
        longestStreak = max(longestStreak, currentStreak)

        // 14-Day Due Workload Forecast
        var forecast: [ReviewForecastDay] = []
        forecast.reserveCapacity(14)
        for dayOffset in 0..<14 {
            let bucketStart = cal.date(byAdding: .day, value: dayOffset, to: todayStart) ?? todayStart
            let bucketEnd = cal.date(byAdding: .day, value: 1, to: bucketStart) ?? bucketStart.addingTimeInterval(86400)
            var dueTotal = 0
            var learnDue = 0
            var revDue = 0

            for card in cards {
                let matchesWindow: Bool
                if dayOffset == 0 {
                    matchesWindow = card.dueAt < bucketEnd
                } else {
                    matchesWindow = card.dueAt >= bucketStart && card.dueAt < bucketEnd
                }
                if matchesWindow {
                    dueTotal += 1
                    if card.state == .review {
                        revDue += 1
                    } else {
                        learnDue += 1
                    }
                }
            }

            let shortLabel: String = {
                if dayOffset == 0 { return "今日" }
                if dayOffset == 1 { return "明日" }
                let m = cal.component(.month, from: bucketStart)
                let d = cal.component(.day, from: bucketStart)
                return "\(m)/\(d)"
            }()

            forecast.append(
                ReviewForecastDay(
                    dayOffset: dayOffset,
                    dateKey: formatDateKey(bucketStart, calendar: cal),
                    shortLabel: shortLabel,
                    dueCount: dueTotal,
                    learningCount: learnDue,
                    reviewCount: revDue
                )
            )
        }

        // Stability Buckets
        var bNew = 0
        var bUnder3d = 0
        var b3To14d = 0
        var b15To60d = 0
        var bOver60d = 0
        for c in cards {
            if c.state == .new || (c.stability <= 0 && c.sm2Interval <= 0) {
                bNew += 1
            } else {
                let s = c.stability > 0 ? c.stability : c.sm2Interval
                if s < 3.0 { bUnder3d += 1 }
                else if s < 15.0 { b3To14d += 1 }
                else if s < 60.0 { b15To60d += 1 }
                else { bOver60d += 1 }
            }
        }
        let denom = Double(max(1, cards.count))
        let stabilityDist: [StabilityBucket] = [
            .init(id: "new", label: "新卡未学", count: bNew, ratio: Double(bNew) / denom),
            .init(id: "lt3d", label: "< 3天 (短期)", count: bUnder3d, ratio: Double(bUnder3d) / denom),
            .init(id: "3to14d", label: "3~14天 (巩固)", count: b3To14d, ratio: Double(b3To14d) / denom),
            .init(id: "15to60d", label: "15~60天 (中期)", count: b15To60d, ratio: Double(b15To60d) / denom),
            .init(id: "gt60d", label: "60天+ (长期记忆)", count: bOver60d, ratio: Double(bOver60d) / denom)
        ]

        // Per-Deck Breakdown
        let groupedDecks = Dictionary(grouping: cards, by: \.deckName)
        let deckMetrics: [DeckSummaryMetric] = groupedDecks.keys.sorted().map { dName in
            let dCards = groupedDecks[dName] ?? []
            var nC = 0, lC = 0, rC = 0
            var sSum = 0.0, rSum = 0.0, sCnt = 0
            for c in dCards {
                switch c.state {
                case .new:
                    if c.dueAt <= now { nC += 1 }
                case .learning, .relearning:
                    if c.dueAt <= now { lC += 1 }
                case .review:
                    if c.dueAt <= now { rC += 1 }
                }
                if c.state != .new {
                    sSum += max(0.2, c.stability > 0 ? c.stability : c.sm2Interval)
                    rSum += scheduler.retrievability(of: c, at: now)
                    sCnt += 1
                }
            }
            return DeckSummaryMetric(
                studySetID: dCards.first?.studySetID,
                deckName: dName,
                totalCount: dCards.count,
                newCount: nC,
                learningCount: lC,
                dueReviewCount: rC,
                averageStability: sCnt > 0 ? sSum / Double(sCnt) : 0.0,
                averageRetrievability: sCnt > 0 ? rSum / Double(sCnt) : 1.0
            )
        }

        return ReviewStatsReport(
            generatedAt: now,
            totalCards: cards.count,
            dueNowCount: dueNowCount,
            newCount: newCount,
            learningCount: learningCount,
            reviewCount: reviewCount,
            relearningCount: relearningCount,
            reviewedTodayCount: todayLogsCount,
            totalReviewsAllTime: logs.count,
            todayRetentionRate: todayRetention,
            overallRetentionRate: overallRetention,
            averageRetrievability: avgRetrievability,
            averageStabilityDays: avgStability,
            averageDifficulty: avgDifficulty,
            todayStudySeconds: Double(todayDurationMs) / 1000.0,
            currentStreakDays: currentStreak,
            longestStreakDays: longestStreak,
            activeDaysLast365: activeDaysLast365,
            heatmap365: heatmap,
            forecast14Days: forecast,
            stabilityDistribution: stabilityDist,
            deckBreakdowns: deckMetrics
        )
    }

    private static func formatDateKey(_ date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 2026, comps.month ?? 1, comps.day ?? 1)
    }
}

// MARK: - 120Hz 365-Day Review Heatmap View (`ReviewHeatmapView`)

public struct ReviewHeatmapView: View {
    public let days: [ReviewHeatmapDay]
    public let palette: MarginThemePalette
    public let currentStreak: Int
    public let longestStreak: Int
    public let activeDaysCount: Int

    @State private var hoveredDay: ReviewHeatmapDay? = nil
    @State private var pinnedDay: ReviewHeatmapDay? = nil
    @State private var measuredContainerWidth: CGFloat = 0

    private let weekColumns = 53
    private let weekdayLabelWidth: CGFloat = 20
    private let weekdayLabelGap: CGFloat = MarginTokens.Spacing.xs

    private struct HeatmapLayoutMetrics {
        let cellSize: CGFloat
        let cellGap: CGFloat
        let step: CGFloat
        let gridWidth: CGFloat
        let gridHeight: CGFloat
        let cornerRadius: CGFloat
        let labelPrefixWidth: CGFloat
    }

    private func layoutMetrics(for containerWidth: CGFloat) -> HeatmapLayoutMetrics {
        let labelPrefix = weekdayLabelWidth + weekdayLabelGap
        let effectiveContainerWidth = containerWidth > 160 ? containerWidth : 960
        let availableGridWidth = max(320, effectiveContainerWidth - labelPrefix)
        let gap: CGFloat = availableGridWidth >= 720 ? 3.5 : (availableGridWidth >= 520 ? 3.0 : 2.5)
        let size = max(7.5, (availableGridWidth - CGFloat(weekColumns - 1) * gap) / CGFloat(weekColumns))
        let step = size + gap
        let gridW = CGFloat(weekColumns) * size + CGFloat(weekColumns - 1) * gap
        let gridH = CGFloat(7) * size + CGFloat(6) * gap
        let corner = min(3.0, max(2.0, size * 0.22))
        return HeatmapLayoutMetrics(
            cellSize: size,
            cellGap: gap,
            step: step,
            gridWidth: gridW,
            gridHeight: gridH,
            cornerRadius: corner,
            labelPrefixWidth: labelPrefix
        )
    }

    public init(
        days: [ReviewHeatmapDay],
        palette: MarginThemePalette,
        currentStreak: Int = 0,
        longestStreak: Int = 0,
        activeDaysCount: Int = 0
    ) {
        self.days = days
        self.palette = palette
        self.currentStreak = currentStreak
        self.longestStreak = longestStreak
        self.activeDaysCount = activeDaysCount
    }

    public init(store: MarginWorkspaceStore, studySetID: String? = nil) {
        let report = ReviewAnalyticsEngine.computeStats(
            studySetID: studySetID,
            in: store.database,
            scheduler: FSRSv5Scheduler(algorithm: store.reviewAlgorithm)
        )
        self.days = report.heatmap365
        self.palette = store.palette
        self.currentStreak = report.currentStreakDays
        self.longestStreak = report.longestStreakDays
        self.activeDaysCount = report.activeDaysLast365
    }

    private var monthHeaders: [(col: Int, title: String)] {
        var result: [(col: Int, title: String)] = []
        let cal = Calendar(identifier: .gregorian)
        var seenMonthKeys = Set<Int>()

        for day in days.sorted(by: { $0.date < $1.date }) {
            let comps = cal.dateComponents([.year, .month, .day], from: day.date)
            guard let year = comps.year, let month = comps.month, let dayOfMonth = comps.day else { continue }
            let monthKey = year * 100 + month
            guard !seenMonthKeys.contains(monthKey) else { continue }
            guard dayOfMonth == 1 || day.weekColumn == 0 else { continue }
            seenMonthKeys.insert(monthKey)

            let candidate = (col: day.weekColumn, title: "\(month)月")

            if let previous = result.last,
               candidate.col - previous.col < 3 {
                if result.count == 1 {
                    result[0] = candidate
                }
            } else {
                result.append(candidate)
            }
        }

        return result
    }

    private var inspectedDay: ReviewHeatmapDay? {
        guard let key = (hoveredDay ?? pinnedDay)?.dateKey else { return nil }
        return days.first { $0.dateKey == key }
    }

    private func cellColor(for level: Int, isFuture: Bool) -> Color {
        if isFuture {
            return palette.segmentedTrack.withOpacity(palette.isDark ? 0.22 : 0.18).color
        }
        switch level {
        case 0: return palette.subtleSurface.color
        case 1: return palette.accent.withOpacity(palette.isDark ? 0.34 : 0.24).color
        case 2: return palette.accent.withOpacity(palette.isDark ? 0.54 : 0.46).color
        case 3: return palette.accent.withOpacity(palette.isDark ? 0.76 : 0.70).color
        default: return palette.accent.color
        }
    }

    private func day(at point: CGPoint, metrics: HeatmapLayoutMetrics, before dayLimit: Date) -> ReviewHeatmapDay? {
        guard point.x.isFinite, point.y.isFinite,
              point.x >= 0, point.y >= 0,
              point.x < metrics.gridWidth,
              point.y < metrics.gridHeight else { return nil }
        let column = Int(point.x / metrics.step)
        let row = Int(point.y / metrics.step)
        guard point.x - CGFloat(column) * metrics.step < metrics.cellSize,
              point.y - CGFloat(row) * metrics.step < metrics.cellSize else { return nil }
        return days.first {
            $0.weekColumn == column && $0.weekdayIndex == row && $0.date < dayLimit
        }
    }

    public var body: some View {
        let metrics = layoutMetrics(for: measuredContainerWidth)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let dayLimit = calendar.date(byAdding: .day, value: 1, to: today) ?? today

        VStack(alignment: .leading, spacing: MarginTokens.Spacing.lg) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: MarginTokens.Spacing.lg) {
                    heading
                    Spacer(minLength: MarginTokens.Spacing.lg)
                    streakSummary
                }
                VStack(alignment: .leading, spacing: MarginTokens.Spacing.sm) {
                    heading
                    streakSummary
                }
            }

            VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
                ZStack(alignment: .leading) {
                    ForEach(monthHeaders, id: \.col) { item in
                        let labelWidth: CGFloat = 28
                        let colX = metrics.labelPrefixWidth + CGFloat(item.col) * metrics.step
                        let maxX = metrics.labelPrefixWidth + metrics.gridWidth - labelWidth
                        Text(item.title)
                            .font(MarginTokens.Typography.microNumeric)
                            .foregroundStyle(palette.mutedText.color)
                            .lineLimit(1)
                            .frame(width: labelWidth, alignment: .leading)
                            .offset(x: min(colX, maxX))
                    }
                }
                .frame(width: metrics.labelPrefixWidth + metrics.gridWidth, height: 14, alignment: .leading)

                HStack(alignment: .top, spacing: weekdayLabelGap) {
                    VStack(alignment: .trailing, spacing: 0) {
                        ForEach(0..<7, id: \.self) { row in
                            Text(weekdayLabel(row))
                                .font(MarginTokens.Typography.microNumeric)
                                .foregroundStyle(palette.mutedText.color)
                                .frame(width: weekdayLabelWidth, height: metrics.cellSize, alignment: .trailing)
                                .padding(.bottom, row < 6 ? metrics.cellGap : 0)
                        }
                    }

                    Canvas { context, _ in
                        let activeKey = inspectedDay?.dateKey
                        for day in days where (0..<weekColumns).contains(day.weekColumn) && (0..<7).contains(day.weekdayIndex) {
                            let rect = CGRect(
                                x: CGFloat(day.weekColumn) * metrics.step,
                                y: CGFloat(day.weekdayIndex) * metrics.step,
                                width: metrics.cellSize,
                                height: metrics.cellSize
                            )
                            let path = Path(roundedRect: rect, cornerRadius: metrics.cornerRadius)
                            let isFuture = day.date >= dayLimit
                            context.fill(path, with: .color(cellColor(for: day.intensityLevel, isFuture: isFuture)))
                            if !isFuture && day.intensityLevel == 0 {
                                context.stroke(path, with: .color(palette.divider.color), lineWidth: MarginTokens.Stroke.hairline)
                            }
                            if activeKey == day.dateKey {
                                context.stroke(path, with: .color(palette.primaryText.color), lineWidth: MarginTokens.Stroke.card)
                            }
                        }
                    }
                    .frame(width: metrics.gridWidth, height: metrics.gridHeight)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let point):
                            let candidate = day(at: point, metrics: metrics, before: dayLimit)
                            if hoveredDay?.dateKey != candidate?.dateKey {
                                hoveredDay = candidate
                            }
                        case .ended:
                            hoveredDay = nil
                        }
                    }
                    .gesture(
                        SpatialTapGesture().onEnded { value in
                            guard let candidate = day(at: value.location, metrics: metrics, before: dayLimit) else { return }
                            pinnedDay = pinnedDay?.dateKey == candidate.dateKey ? nil : candidate
                        }
                    )
                    .accessibilityLabel("过去一年复习记录，共 \(activeDaysCount) 个活跃日")
                }
            }
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear {
                            let w = geo.size.width
                            if w > 120 && abs(measuredContainerWidth - w) > 0.5 {
                                measuredContainerWidth = w
                            }
                        }
                        .onChange(of: geo.size.width) { _, newWidth in
                            if newWidth > 120 && abs(measuredContainerWidth - newWidth) > 0.5 {
                                measuredContainerWidth = newWidth
                            }
                        }
                }
            )

            inspectionReadout

            HStack(spacing: MarginTokens.Spacing.xxs) {
                Text("少")
                ForEach(0..<5, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(cellColor(for: level, isFuture: false))
                        .frame(width: 9, height: 9)
                }
                Text("多")
                Spacer()
                Text("点击日期可固定记录")
            }
            .font(MarginTokens.Typography.caption)
            .foregroundStyle(palette.mutedText.color)
        }
        .padding(MarginTokens.Spacing.lg)
        .reviewAnalyticsSurface(palette)
    }

    private var heading: some View {
        HStack(spacing: MarginTokens.Spacing.sm) {
            Text("复习记录")
                .font(MarginTokens.Typography.cardTitle)
                .foregroundStyle(palette.primaryText.color)
            Text("过去一年")
                .font(MarginTokens.Typography.caption)
                .foregroundStyle(palette.mutedText.color)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var streakSummary: some View {
        HStack(spacing: MarginTokens.Spacing.lg) {
            streakMetricItem(label: "连续", value: "\(currentStreak) 天")
            streakMetricItem(label: "最长", value: "\(longestStreak) 天")
            streakMetricItem(label: "活跃", value: "\(activeDaysCount) 天")
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var inspectionReadout: some View {
        HStack(alignment: .top, spacing: MarginTokens.Spacing.sm) {
            VStack(alignment: .leading, spacing: 3) {
                if let day = inspectedDay {
                    Text(day.count > 0
                         ? "\(day.dateKey) · 复习 \(day.count) 次 · 通过率 \(Int((day.passRate * 100).rounded()))%"
                         : "\(day.dateKey) · 当日暂无复习记录")
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.secondaryText.color)
                        .monospacedDigit()
                    if day.count > 0 {
                        Text("重来 \(day.againCount) · 困难 \(day.hardCount) · 良好 \(day.goodCount) · 简单 \(day.easyCount)")
                            .font(MarginTokens.Typography.caption)
                            .foregroundStyle(palette.mutedText.color)
                            .monospacedDigit()
                    }
                } else {
                    Text("悬停日期查看复习记录")
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.mutedText.color)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .topLeading)

            if pinnedDay != nil {
                Button {
                    pinnedDay = nil
                } label: {
                    Text("取消固定")
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.accent.color)
                        .padding(.horizontal, MarginTokens.Spacing.xs)
                        .padding(.vertical, 2)
                }
                .buttonStyle(MN4ReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: MarginTokens.Radius.micro, pressedScale: 0.96))
            }
        }
    }

    private func weekdayLabel(_ row: Int) -> String {
        switch row {
        case 1: return "一"
        case 3: return "三"
        case 5: return "五"
        default: return ""
        }
    }

    private func streakMetricItem(label: String, value: String) -> some View {
        HStack(spacing: MarginTokens.Spacing.xxs) {
            Text(label)
                .font(MarginTokens.Typography.caption)
                .foregroundStyle(palette.mutedText.color)
            Text(value)
                .font(MarginTokens.Typography.microNumeric)
                .foregroundStyle(palette.secondaryText.color)
        }
    }
}

// MARK: - Compact review activity, with an action only when a destination exists

public struct ReviewCompactStreakStripView: View {
    public let days: [ReviewHeatmapDay]
    public let palette: MarginThemePalette
    public let currentStreak: Int
    public let reviewedTodayCount: Int
    public var onTapExpandStats: (() -> Void)?

    public init(
        days: [ReviewHeatmapDay],
        palette: MarginThemePalette,
        currentStreak: Int,
        reviewedTodayCount: Int,
        onTapExpandStats: (() -> Void)? = nil
    ) {
        self.days = days
        self.palette = palette
        self.currentStreak = currentStreak
        self.reviewedTodayCount = reviewedTodayCount
        self.onTapExpandStats = onTapExpandStats
    }

    public var body: some View {
        if let onTapExpandStats {
            Button(action: onTapExpandStats) {
                stripContent
            }
            .buttonStyle(MN4ReviewTactileButtonStyle(surface: .custom, cornerRadius: MarginTokens.Radius.control, pressedScale: 0.99))
            .help("查看复习记录")
        } else {
            stripContent
        }
    }

    private var stripContent: some View {
        let weekColumns = 16
        let cell: CGFloat = 7.5
        let gap: CGFloat = 2
        let step = cell + gap
        let maxColumn = days.map(\.weekColumn).max() ?? 52
        let minColumn = max(0, maxColumn - weekColumns + 1)
        let recentDays = days.filter { $0.weekColumn >= minColumn && $0.weekColumn <= maxColumn }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let dayLimit = calendar.date(byAdding: .day, value: 1, to: today) ?? today

        return VStack(alignment: .leading, spacing: MarginTokens.Spacing.sm) {
            HStack(spacing: MarginTokens.Spacing.sm) {
                Text("连续学习 \(currentStreak) 天")
                    .font(MarginTokens.Typography.subbarTitle)
                    .foregroundStyle(palette.primaryText.color)
                    .monospacedDigit()
                Spacer(minLength: MarginTokens.Spacing.xxs)
                Text("今日 \(reviewedTodayCount) 次")
                    .font(MarginTokens.Typography.microNumeric)
                    .foregroundStyle(palette.secondaryText.color)
                if onTapExpandStats != nil {
                    MarginMN4Icon(.chevronRight, size: 12)
                        .foregroundStyle(palette.mutedText.color)
                }
            }

            Canvas { context, _ in
                for day in recentDays where (0..<7).contains(day.weekdayIndex) {
                    let rect = CGRect(
                        x: CGFloat(day.weekColumn - minColumn) * step,
                        y: CGFloat(day.weekdayIndex) * step,
                        width: cell,
                        height: cell
                    )
                    let path = Path(roundedRect: rect, cornerRadius: 1.5)
                    context.fill(path, with: .color(miniCellColor(level: day.intensityLevel, isFuture: day.date >= dayLimit)))
                }
            }
            .frame(width: CGFloat(weekColumns) * step - gap, height: 7 * step - gap)
            .accessibilityLabel("最近 16 周复习活动")
        }
        .padding(MarginTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .reviewAnalyticsSurface(palette)
    }

    private func miniCellColor(level: Int, isFuture: Bool) -> Color {
        if isFuture { return palette.segmentedTrack.withOpacity(0.20).color }
        switch level {
        case 0: return palette.subtleSurface.color
        case 1: return palette.accent.withOpacity(palette.isDark ? 0.34 : 0.24).color
        case 2: return palette.accent.withOpacity(palette.isDark ? 0.54 : 0.46).color
        case 3: return palette.accent.withOpacity(palette.isDark ? 0.76 : 0.70).color
        default: return palette.accent.color
        }
    }
}

// MARK: - Auxiliary review statistics, using the same quiet surfaces as card records

public struct ReviewHeatmapAndStatsView: View {
    public let report: ReviewStatsReport
    public let palette: MarginThemePalette
    public var onSelectDeckForReview: ((String) -> Void)?

    public init(
        report: ReviewStatsReport,
        palette: MarginThemePalette,
        onSelectDeckForReview: ((String) -> Void)? = nil
    ) {
        self.report = report
        self.palette = palette
        self.onSelectDeckForReview = onSelectDeckForReview
    }

    public init(
        store: MarginWorkspaceStore,
        studySetID: String? = nil,
        deckName: String? = nil,
        onSelectDeckForReview: ((String) -> Void)? = nil
    ) {
        let scheduler = FSRSv5Scheduler.load(from: store.database)
        self.report = ReviewAnalyticsEngine.computeStats(
            studySetID: studySetID,
            deckName: deckName,
            in: store.database,
            scheduler: scheduler
        )
        self.palette = store.palette
        self.onSelectDeckForReview = onSelectDeckForReview
    }

    public var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: MarginTokens.Spacing.lg) {
                kpiSummaryGrid

                ReviewHeatmapView(
                    days: report.heatmap365,
                    palette: palette,
                    currentStreak: report.currentStreakDays,
                    longestStreak: report.longestStreakDays,
                    activeDaysCount: report.activeDaysLast365
                )

                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: MarginTokens.Spacing.lg) {
                        forecastBarChartCard.frame(minWidth: 360)
                        stabilityAndCurveCard.frame(minWidth: 320)
                    }
                    VStack(alignment: .leading, spacing: MarginTokens.Spacing.lg) {
                        forecastBarChartCard
                        stabilityAndCurveCard
                    }
                }

                fourGradeBreakdownCard

                if !report.deckBreakdowns.isEmpty {
                    deckBreakdownCard
                }
            }
            .frame(maxWidth: 1080, alignment: .leading)
            .padding(MarginTokens.Spacing.xl)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .background(palette.windowBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }

    private var kpiSummaryGrid: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: MarginTokens.Spacing.lg) {
                summaryMetrics
            }
            .frame(minWidth: 676)

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: MarginTokens.Spacing.lg),
                    GridItem(.flexible(), spacing: MarginTokens.Spacing.lg)
                ],
                alignment: .leading,
                spacing: MarginTokens.Spacing.lg
            ) {
                summaryMetrics
            }
        }
        .padding(MarginTokens.Spacing.lg)
        .reviewAnalyticsSurface(palette)
    }

    @ViewBuilder
    private var summaryMetrics: some View {
        let totalYearReviews = report.heatmap365.reduce(0) { $0 + $1.count }
        let todaySubtitle = report.reviewedTodayCount > 0
            ? "今日已完成 \(report.reviewedTodayCount) 次 · 共 \(report.totalCards) 张"
            : (totalYearReviews > 0
                ? "今日待完成 · 累计 \(totalYearReviews) 次"
                : "今日已完成 0 次 · 共 \(report.totalCards) 张")
        kpiCard(
            title: "今日待复习",
            value: "\(report.dueNowCount)",
            subtitle: todaySubtitle
        )
        kpiCard(
            title: "新卡片",
            value: "\(report.newCount)",
            subtitle: report.newCount > 0 ? "待首次学习" : "全部已进入复习"
        )
        kpiCard(
            title: "学习中",
            value: "\(report.learningCount + report.relearningCount)",
            subtitle: report.relearningCount > 0 ? "包含重新学习 \(report.relearningCount) 张" : "正在巩固记忆"
        )
        kpiCard(
            title: "进入复习",
            value: "\(report.reviewCount)",
            subtitle: report.totalCards > report.newCount
                ? String(format: "平均回忆率 %.0f%%", report.averageRetrievability * 100)
                : "暂无记忆数据"
        )
    }

    private func kpiCard(title: String, value: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.xxs) {
            Text(title)
                .font(MarginTokens.Typography.caption)
                .foregroundStyle(palette.secondaryText.color)
            Text(value)
                .font(.system(size: 20, weight: .medium).monospacedDigit())
                .foregroundStyle(palette.primaryText.color)
            Text(subtitle)
                .font(MarginTokens.Typography.caption)
                .foregroundStyle(palette.mutedText.color)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var forecastBarChartCard: some View {
        let rawMaxDue = report.forecast14Days.map(\.dueCount).max() ?? 0
        let yAxisMax: Int = {
            if rawMaxDue <= 4 { return 4 }
            return rawMaxDue % 2 == 0 ? rawMaxDue : rawMaxDue + 1
        }()
        let yAxisMid = yAxisMax / 2
        let upcomingAllZero = report.forecast14Days.dropFirst().allSatisfy { $0.dueCount == 0 }
        let plotHeight: CGFloat = 104
        let yAxisWidth: CGFloat = 22

        return VStack(alignment: .leading, spacing: MarginTokens.Spacing.lg) {
            Text("接下来 14 天")
                .font(MarginTokens.Typography.cardTitle)
                .foregroundStyle(palette.primaryText.color)

            HStack(spacing: MarginTokens.Spacing.lg) {
                legendDot(color: palette.accent.color, text: "复习卡")
                legendDot(color: palette.statusSuccess.color, text: "新卡与学习中")
                Spacer()
            }

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .bottom, spacing: MarginTokens.Spacing.xs) {
                    // Y-axis max / mid / 0 tick labels
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("\(yAxisMax)")
                        Spacer(minLength: 0)
                        Text("\(yAxisMid)")
                        Spacer(minLength: 0)
                        Text("0")
                    }
                    .font(MarginTokens.Typography.microNumeric)
                    .foregroundStyle(palette.mutedText.color)
                    .frame(width: yAxisWidth, height: plotHeight, alignment: .trailing)

                    // Plot area: reference gridlines + baseline + stacked bars + calm empty-future hint
                    ZStack(alignment: .bottom) {
                        // Subtle horizontal reference gridlines (top & mid) + crisp baseline
                        Canvas { context, size in
                            let gridStyle = StrokeStyle(lineWidth: MarginTokens.Stroke.hairline, dash: [3, 3])
                            for frac in [CGFloat(0.0), CGFloat(0.5)] {
                                let y = max(0.5, frac * size.height)
                                var line = Path()
                                line.move(to: CGPoint(x: 0, y: y))
                                line.addLine(to: CGPoint(x: size.width, y: y))
                                context.stroke(line, with: .color(palette.divider.withOpacity(0.65).color), style: gridStyle)
                            }
                            let baseY = size.height - 0.5
                            var baseline = Path()
                            baseline.move(to: CGPoint(x: 0, y: baseY))
                            baseline.addLine(to: CGPoint(x: size.width, y: baseY))
                            context.stroke(baseline, with: .color(palette.cardBorder.color), lineWidth: MarginTokens.Stroke.subtle)
                        }
                        .frame(height: plotHeight)
                        .allowsHitTesting(false)

                        // Calm inline hint in the empty right region when days 2..14 have zero due cards
                        if upcomingAllZero {
                            HStack(spacing: 0) {
                                Color.clear.frame(width: 34)
                                Text("未来几天暂无到期")
                                    .font(MarginTokens.Typography.caption)
                                    .foregroundStyle(palette.mutedText.color)
                                    .padding(.horizontal, MarginTokens.Spacing.sm)
                                    .padding(.vertical, MarginTokens.Spacing.xxs)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(palette.subtleSurface.withOpacity(0.85).color)
                                    )
                                    .frame(maxWidth: .infinity, maxHeight: plotHeight, alignment: .center)
                            }
                            .allowsHitTesting(false)
                        }

                        // 14-day stacked bars resting on baseline
                        HStack(alignment: .bottom, spacing: MarginTokens.Spacing.xxs) {
                            ForEach(report.forecast14Days) { item in
                                let learningH = item.learningCount > 0
                                    ? max(3, CGFloat(item.learningCount) / CGFloat(yAxisMax) * (plotHeight - 16))
                                    : 0
                                let reviewH = item.reviewCount > 0
                                    ? max(3, CGFloat(item.reviewCount) / CGFloat(yAxisMax) * (plotHeight - 16))
                                    : 0
                                VStack(spacing: 2) {
                                    if item.dueCount > 0 {
                                        Text("\(item.dueCount)")
                                            .font(MarginTokens.Typography.microNumeric)
                                            .foregroundStyle(palette.secondaryText.color)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.75)
                                    }
                                    if item.dueCount > 0 {
                                        VStack(spacing: 0) {
                                            if learningH > 0 {
                                                Rectangle()
                                                    .fill(palette.statusSuccess.color)
                                                    .frame(height: learningH)
                                            }
                                            if reviewH > 0 {
                                                Rectangle()
                                                    .fill(palette.accent.color)
                                                    .frame(height: reviewH)
                                            }
                                        }
                                        .clipShape(
                                            UnevenRoundedRectangle(
                                                topLeadingRadius: 2.5,
                                                bottomLeadingRadius: 0,
                                                bottomTrailingRadius: 0,
                                                topTrailingRadius: 2.5,
                                                style: .continuous
                                            )
                                        )
                                    }
                                }
                                .frame(maxWidth: .infinity, minHeight: plotHeight, alignment: .bottom)
                                .help("\(item.dateKey)：共 \(item.dueCount) 张，复习 \(item.reviewCount) 张，新卡与学习中 \(item.learningCount) 张")
                            }
                        }
                    }
                    .frame(height: plotHeight)
                }

                // X-axis tick marks + aligned day labels (`今日`, `+3天`, `+7天`, `+14天`)
                HStack(alignment: .top, spacing: MarginTokens.Spacing.xxs) {
                    ForEach(report.forecast14Days) { item in
                        let tickLabel = forecastXAxisTickLabel(for: item.dayOffset)
                        VStack(spacing: 2) {
                            Rectangle()
                                .fill(tickLabel != nil ? palette.cardBorder.color : Color.clear)
                                .frame(width: MarginTokens.Stroke.hairline, height: 3)
                            Text(tickLabel ?? " ")
                                .font(MarginTokens.Typography.microNumeric)
                                .foregroundStyle(item.dayOffset == 0 ? palette.primaryText.color : palette.mutedText.color)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.leading, yAxisWidth + MarginTokens.Spacing.xs)
            }
        }
        .padding(MarginTokens.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .reviewAnalyticsSurface(palette)
    }

    private func forecastXAxisTickLabel(for dayOffset: Int) -> String? {
        switch dayOffset {
        case 0: return "今日"
        case 3: return "+3天"
        case 7: return "+7天"
        case 13: return "+14天"
        default: return nil
        }
    }

    private var stabilityAndCurveCard: some View {
        let effectiveStability = max(1, report.averageStabilityDays)

        return VStack(alignment: .leading, spacing: MarginTokens.Spacing.lg) {
            Text("记忆状态")
                .font(MarginTokens.Typography.cardTitle)
                .foregroundStyle(palette.primaryText.color)

            ForEach(Array(report.stabilityDistribution.enumerated()), id: \.element.id) { index, bucket in
                HStack(spacing: MarginTokens.Spacing.sm) {
                    Text(bucket.label)
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.secondaryText.color)
                        .frame(width: 98, alignment: .leading)

                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(palette.subtleSurface.color)
                            Capsule()
                                .fill(palette.accent.withOpacity(0.42 + Double(min(index, 4)) * 0.14).color)
                                .frame(width: geometry.size.width * min(1, max(0, bucket.ratio)))
                        }
                    }
                    .frame(height: 5)

                    Text("\(bucket.count)")
                        .font(MarginTokens.Typography.microNumeric)
                        .foregroundStyle(palette.secondaryText.color)
                        .frame(width: 34, alignment: .trailing)
                }
            }

            Rectangle()
                .fill(palette.divider.color)
                .frame(height: MarginTokens.Stroke.hairline)

            if report.averageStabilityDays > 0 {
                HStack(spacing: MarginTokens.Spacing.md) {
                    Canvas { context, size in
                        // The plot maps retention 1.0...0.5 to height 0...1.
                        let thresholdY = size.height * 0.20
                        var threshold = Path()
                        threshold.move(to: CGPoint(x: 0, y: thresholdY))
                        threshold.addLine(to: CGPoint(x: size.width, y: thresholdY))
                        context.stroke(
                            threshold,
                            with: .color(palette.dashedSeparator.color),
                            style: StrokeStyle(lineWidth: MarginTokens.Stroke.hairline, dash: [3, 3])
                        )

                        var curve = Path()
                        let maxTime = max(14, effectiveStability * 2.4)
                        for index in 0...48 {
                            let fraction = Double(index) / 48
                            let time = fraction * maxTime
                            let retention = pow(1 + (19.0 / 81.0) * (time / effectiveStability), -0.5)
                            let point = CGPoint(
                                x: CGFloat(fraction) * size.width,
                                y: CGFloat(1 - (min(1, max(0.5, retention)) - 0.5) * 2) * size.height
                            )
                            if index == 0 { curve.move(to: point) } else { curve.addLine(to: point) }
                        }
                        context.stroke(curve, with: .color(palette.accent.color), lineWidth: 1.5)
                    }
                    .frame(width: 100, height: 32)
                    .accessibilityLabel("记忆保持曲线")

                    VStack(alignment: .leading, spacing: 3) {
                        Text("记忆保持")
                            .font(MarginTokens.Typography.caption)
                            .foregroundStyle(palette.secondaryText.color)
                        Text(String(format: "平均记忆间隔 %.1f 天", report.averageStabilityDays))
                            .font(MarginTokens.Typography.caption)
                            .foregroundStyle(palette.mutedText.color)
                    }
                }
            } else {
                Text("完成复习后查看记忆变化")
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.mutedText.color)
            }
        }
        .padding(MarginTokens.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .reviewAnalyticsSurface(palette)
    }

    private var deckBreakdownCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("卡片组")
                .font(MarginTokens.Typography.cardTitle)
                .foregroundStyle(palette.primaryText.color)
                .padding(MarginTokens.Spacing.lg)

            ForEach(report.deckBreakdowns) { deck in
                Rectangle()
                    .fill(palette.divider.color)
                    .frame(height: MarginTokens.Stroke.hairline)
                    .padding(.horizontal, MarginTokens.Spacing.lg)

                if let onSelectDeckForReview {
                    Button {
                        onSelectDeckForReview(deck.deckName)
                    } label: {
                        deckRow(deck, showsAction: true)
                    }
                    .buttonStyle(MN4ReviewTactileButtonStyle(surface: .row(palette: palette, isSelected: false), cornerRadius: MarginTokens.Radius.control, pressedScale: 0.995))
                    .help("复习「\(deck.deckName)」")
                } else {
                    deckRow(deck, showsAction: false)
                }
            }
        }
        .reviewAnalyticsSurface(palette)
    }

    private func deckRow(_ deck: DeckSummaryMetric, showsAction: Bool) -> some View {
        VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
            HStack(spacing: MarginTokens.Spacing.sm) {
                MarginMN4Icon(.libraryReview, size: 18)
                    .foregroundStyle(palette.secondaryText.color)
                Text(deck.deckName)
                    .font(MarginTokens.Typography.shelfItemTitle)
                    .foregroundStyle(palette.primaryText.color)
                    .lineLimit(1)
                Spacer(minLength: MarginTokens.Spacing.sm)
                Text("\(deck.totalCount) 张")
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.mutedText.color)
                if showsAction {
                    MarginMN4Icon(.chevronRight, size: 12)
                        .foregroundStyle(palette.mutedText.color)
                }
            }

            HStack(spacing: MarginTokens.Spacing.lg) {
                countLabel(value: deck.newCount, tint: palette.statusInfo.color, label: "新卡")
                countLabel(value: deck.learningCount, tint: palette.statusDanger.color, label: "学习中")
                countLabel(value: deck.dueReviewCount, tint: palette.statusSuccess.color, label: "待复习")
                Spacer(minLength: 0)
            }
            .padding(.leading, 26)
        }
        .padding(MarginTokens.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var fourGradeBreakdownCard: some View {
        let againTotal = report.heatmap365.reduce(0) { $0 + $1.againCount }
        let hardTotal = report.heatmap365.reduce(0) { $0 + $1.hardCount }
        let goodTotal = report.heatmap365.reduce(0) { $0 + $1.goodCount }
        let easyTotal = report.heatmap365.reduce(0) { $0 + $1.easyCount }
        let total = againTotal + hardTotal + goodTotal + easyTotal
        let items: [(title: String, count: Int, color: Color)] = [
            ("重来", againTotal, MarginTokens.Review.again.color),
            ("困难", hardTotal, MarginTokens.Review.hard.color),
            ("良好", goodTotal, MarginTokens.Review.good.color),
            ("简单", easyTotal, MarginTokens.Review.easy.color)
        ]

        return VStack(alignment: .leading, spacing: MarginTokens.Spacing.lg) {
            HStack(spacing: MarginTokens.Spacing.sm) {
                Text("复习评分")
                    .font(MarginTokens.Typography.cardTitle)
                    .foregroundStyle(palette.primaryText.color)
                Spacer()
                Text(total > 0 ? "过去一年 · \(total) 次" : "暂无评分")
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.mutedText.color)
            }

            Canvas { context, size in
                if total == 0 {
                    context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(palette.subtleSurface.color))
                } else {
                    var start: CGFloat = 0
                    for item in items where item.count > 0 {
                        let width = size.width * CGFloat(item.count) / CGFloat(total)
                        let rect = CGRect(x: start, y: 0, width: width, height: size.height)
                        context.fill(Path(rect), with: .color(item.color))
                        start += width
                    }
                }
            }
            .frame(height: 6)
            .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                        ratingLegendItem(item, total: total)
                        if idx < items.count - 1 {
                            Spacer(minLength: MarginTokens.Spacing.xl)
                        }
                    }
                }
                .frame(maxWidth: .infinity)

                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: MarginTokens.Spacing.lg, alignment: .leading),
                        GridItem(.flexible(), spacing: MarginTokens.Spacing.lg, alignment: .leading)
                    ],
                    alignment: .leading,
                    spacing: MarginTokens.Spacing.sm
                ) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        ratingLegendItem(item, total: total)
                    }
                }
            }
        }
        .padding(MarginTokens.Spacing.lg)
        .reviewAnalyticsSurface(palette)
    }

    private func ratingLegendItem(_ item: (title: String, count: Int, color: Color), total: Int) -> some View {
        HStack(spacing: MarginTokens.Spacing.xs) {
            Circle().fill(item.color).frame(width: 5, height: 5)
            Text(item.title)
                .font(MarginTokens.Typography.caption)
                .foregroundStyle(palette.secondaryText.color)
            Text(total > 0
                 ? "\(item.count) · \(Int((Double(item.count) / Double(total) * 100).rounded()))%"
                 : "0")
                .font(MarginTokens.Typography.microNumeric)
                .foregroundStyle(palette.mutedText.color)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func legendDot(color: Color, text: String) -> some View {
        HStack(spacing: MarginTokens.Spacing.xxs) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(text)
                .font(MarginTokens.Typography.caption)
                .foregroundStyle(palette.mutedText.color)
        }
    }

    private func countLabel(value: Int, tint: Color, label: String) -> some View {
        Text("\(label) \(value)")
            .font(MarginTokens.Typography.microNumeric)
            .foregroundStyle(value > 0 ? tint : palette.mutedText.color)
    }
}

private struct ReviewAnalyticsSurface: ViewModifier {
    let palette: MarginThemePalette

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .fill(palette.cardBackground.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .stroke(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
            )
    }
}

private extension View {
    func reviewAnalyticsSurface(_ palette: MarginThemePalette) -> some View {
        modifier(ReviewAnalyticsSurface(palette: palette))
    }
}
