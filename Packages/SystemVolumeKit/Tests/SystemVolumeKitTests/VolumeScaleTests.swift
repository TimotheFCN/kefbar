import Testing
@testable import SystemVolumeKit

@Suite("VolumeScale")
struct VolumeScaleTests {
    static let maximums = [100, 60, 30, 16, 10, 5, 1]

    private func walk(_ scale: VolumeScale, _ direction: VolumeScale.Direction, fine: Bool = false, from level: Int) -> [Int] {
        var levels = [level]
        while true {
            let next = scale.level(after: direction, fine: fine, from: levels.last!)
            if next == levels.last! { return levels }
            levels.append(next)
        }
    }

    // MARK: Percent conversion

    @Test func clampsMaximum() {
        #expect(VolumeScale(maximum: 0).maximum == 1)
        #expect(VolumeScale(maximum: -5).maximum == 1)
        #expect(VolumeScale(maximum: 250).maximum == 100)
    }

    @Test func percentExamples() {
        #expect(VolumeScale(maximum: 100).percent(forLevel: 37) == 37)
        #expect(VolumeScale(maximum: 60).percent(forLevel: 30) == 50)
        #expect(VolumeScale(maximum: 60).percent(forLevel: 60) == 100)
        #expect(VolumeScale(maximum: 10).percent(forLevel: 3) == 30)
        #expect(VolumeScale(maximum: 1).percent(forLevel: 1) == 100)
        #expect(VolumeScale(maximum: 30).percent(forLevel: 0) == 0)
    }

    @Test(arguments: maximums)
    func levelToPercentToLevelIsIdentity(maximum: Int) {
        let scale = VolumeScale(maximum: maximum)
        for level in 0...maximum {
            #expect(scale.level(forPercent: scale.percent(forLevel: level)) == level)
        }
    }

    @Test(arguments: maximums)
    func percentToLevelIsStable(maximum: Int) {
        let scale = VolumeScale(maximum: maximum)
        for tenth in 0...1000 {
            let level = scale.level(forPercent: Double(tenth) / 10)
            #expect((0...maximum).contains(level))
            // Converting the snapped value again does not drift.
            #expect(scale.level(forPercent: scale.percent(forLevel: level)) == level)
        }
    }

    @Test func percentToLevelClampsAndRejectsNonFinite() {
        let scale = VolumeScale(maximum: 60)
        #expect(scale.level(forPercent: -10) == 0)
        #expect(scale.level(forPercent: 150) == 60)
        #expect(scale.level(forPercent: .nan) == 0)
        #expect(scale.level(forPercent: .infinity) == 0)
        #expect(scale.level(forPercent: 50) == 30)
    }

    // MARK: Key steps

    @Test func normalStepsWithMaximum100() {
        // Grid: round(i * 100 / 16).
        #expect(walk(VolumeScale(maximum: 100), .up, from: 0)
            == [0, 6, 13, 19, 25, 31, 38, 44, 50, 56, 63, 69, 75, 81, 88, 94, 100])
    }

    @Test func normalStepsWithMaximum60() {
        #expect(walk(VolumeScale(maximum: 60), .up, from: 0)
            == [0, 4, 8, 11, 15, 19, 23, 26, 30, 34, 38, 41, 45, 49, 53, 56, 60])
    }

    @Test func normalStepsWithMaximum30() {
        #expect(walk(VolumeScale(maximum: 30), .up, from: 0)
            == [0, 2, 4, 6, 8, 9, 11, 13, 15, 17, 19, 21, 23, 24, 26, 28, 30])
    }

    @Test func stepsBelowOneUnitMoveExactlyOneUnit() {
        #expect(walk(VolumeScale(maximum: 10), .up, from: 0) == Array(0...10))
        #expect(walk(VolumeScale(maximum: 10), .down, from: 10) == Array((0...10).reversed()))
        #expect(walk(VolumeScale(maximum: 1), .up, from: 0) == [0, 1])
        #expect(walk(VolumeScale(maximum: 1), .down, from: 1) == [1, 0])
        // Fine steps on a 60 scale are under one unit (60/64).
        #expect(walk(VolumeScale(maximum: 60), .up, fine: true, from: 0) == Array(0...60))
    }

    @Test func fineStepsWithMaximum100() {
        let fine = walk(VolumeScale(maximum: 100), .up, fine: true, from: 0)
        #expect(fine.prefix(6) == [0, 2, 3, 5, 6, 8])
        #expect(fine.count == 65)  // 64 steps
        // Every normal step boundary is also a fine step boundary.
        #expect(Set(walk(VolumeScale(maximum: 100), .up, from: 0)).isSubset(of: Set(fine)))
    }

    @Test func offGridLevelsMoveToTheNextGridPoint() {
        let scale = VolumeScale(maximum: 100)
        #expect(scale.level(after: .up, from: 7) == 13)
        #expect(scale.level(after: .down, from: 7) == 6)
        #expect(scale.level(after: .up, from: 99) == 100)
        #expect(scale.level(after: .down, from: 1) == 0)
    }

    @Test(arguments: maximums)
    func everyPressMovesAtLeastOneUnitWithinBounds(maximum: Int) {
        let scale = VolumeScale(maximum: maximum)
        for fine in [false, true] {
            for level in 0...maximum {
                let up = scale.level(after: .up, fine: fine, from: level)
                let down = scale.level(after: .down, fine: fine, from: level)
                if level < maximum { #expect(up > level && up <= maximum) } else { #expect(up == level) }
                if level > 0 { #expect(down < level && down >= 0) } else { #expect(down == 0) }
            }
        }
    }

    @Test(arguments: maximums)
    func upThenDownReturnsToTheStartingStepBoundary(maximum: Int) {
        let scale = VolumeScale(maximum: maximum)
        for fine in [false, true] {
            let boundaries = walk(scale, .up, fine: fine, from: 0)
            for (index, start) in boundaries.enumerated() {
                for steps in 0..<(boundaries.count - index) {
                    var level = start
                    for _ in 0..<steps { level = scale.level(after: .up, fine: fine, from: level) }
                    for _ in 0..<steps { level = scale.level(after: .down, fine: fine, from: level) }
                    #expect(level == start, "max \(maximum) fine \(fine) start \(start) steps \(steps)")
                }
            }
        }
    }

    @Test func mixedFineAndNormalStepsStayOnTheGrid() {
        let scale = VolumeScale(maximum: 100)
        var level = scale.level(after: .up, from: 0)          // 6
        level = scale.level(after: .up, fine: true, from: level)  // next fine point
        level = scale.level(after: .down, fine: true, from: level)
        #expect(level == 6)
    }

    // MARK: Above the maximum

    @Test func levelAboveTheMaximum() {
        let scale = VolumeScale(maximum: 30)
        #expect(scale.percent(forLevel: 50) == 100)
        #expect(scale.filledSegments(forLevel: 50) == 16)
        #expect(scale.isAtLimit(50))
        #expect(scale.level(after: .up, from: 50) == 50)
        #expect(scale.level(after: .up, fine: true, from: 50) == 50)
        // One step below the maximum, just as from the maximum itself.
        #expect(scale.level(after: .down, from: 50) == scale.level(after: .down, from: 30))
        #expect(scale.level(after: .down, from: 50) == 28)
        #expect(scale.level(after: .down, fine: true, from: 50) == 30 - 1)
    }

    @Test func levelAboveTheMaximumWithMaximumOne() {
        let scale = VolumeScale(maximum: 1)
        #expect(scale.level(after: .down, from: 40) == 0)
        #expect(scale.level(after: .up, from: 40) == 40)
    }

    @Test func outOfRangeInputIsClamped() {
        let scale = VolumeScale(maximum: 100)
        #expect(scale.level(after: .down, from: -3) == 0)
        #expect(scale.level(after: .up, from: -3) == 6)
        #expect(scale.percent(forLevel: -3) == 0)
        #expect(scale.filledSegments(forLevel: -3) == 0)
    }

    // MARK: Indicator

    @Test(arguments: maximums)
    func segments(maximum: Int) {
        let scale = VolumeScale(maximum: maximum)
        #expect(scale.filledSegments(forLevel: 0) == 0)
        #expect(scale.filledSegments(forLevel: maximum) == 16)
        var previous = 0
        for level in 1..<max(maximum, 1) {
            let segments = scale.filledSegments(forLevel: level)
            #expect((1...15).contains(segments), "level \(level) of \(maximum) shows \(segments)")
            #expect(segments >= previous)
            previous = segments
        }
    }

    @Test func segmentsMatchNormalSteps() {
        let scale = VolumeScale(maximum: 100)
        for (index, level) in walk(scale, .up, from: 0).enumerated() {
            #expect(scale.filledSegments(forLevel: level) == index)
        }
        #expect(VolumeScale(maximum: 60).filledSegments(forLevel: 30) == 8)
    }

    @Test func limit() {
        let scale = VolumeScale(maximum: 60)
        #expect(scale.isAtLimit(60))
        #expect(scale.isAtLimit(61))
        #expect(!scale.isAtLimit(59))
        #expect(!scale.isAtLimit(0))
    }
}
