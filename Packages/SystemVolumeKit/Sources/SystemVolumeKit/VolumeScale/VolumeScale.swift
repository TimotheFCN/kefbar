/// Maps between the speaker's volume units and the 0–100 % scale the UI and the keys use, where
/// 100 % is the user's maximum speaker level.
///
/// Key steps follow macOS: 16 steps per scale, 64 for a fine step (Option+Shift). Steps land on
/// grid points `round(i × maximum / steps)`, so going up then down the same number of steps from a
/// grid point returns to it. Every press moves at least one unit unless at a bound, which matters
/// for low maximums where a step is smaller than one unit.
public struct VolumeScale: Sendable, Hashable {
    public static let levelRange = 0...100
    public static let maximumRange = 1...100
    public static let segmentCount = 16
    static let fineStepsPerScale = 64

    public enum Direction: Sendable {
        case up
        case down
    }

    /// The speaker level shown as 100 %, clamped to 1...100.
    public let maximum: Int

    public init(maximum: Int) {
        self.maximum = min(max(maximum, Self.maximumRange.lowerBound), Self.maximumRange.upperBound)
    }

    /// 0...100. A level above the maximum (set from the KEF app or remote) reads as 100 %.
    public func percent(forLevel level: Int) -> Double {
        Double(clampedToScale(level)) * 100 / Double(maximum)
    }

    /// The nearest speaker level for `percent` (clamped to 0...100). `level(forPercent: percent(forLevel: l)) == l`
    /// for every level within the scale.
    public func level(forPercent percent: Double) -> Int {
        guard percent.isFinite else { return 0 }
        let clamped = min(max(percent, 0), 100)
        return Int((clamped * Double(maximum) / 100).rounded())
    }

    /// The speaker level after one key press, starting from the current speaker level.
    /// - Above the maximum: up does nothing; down returns to the grid point below the maximum
    ///   (the level displayed as 100 % moves one step down, as the user expects).
    public func level(after direction: Direction, fine: Bool = false, from level: Int) -> Int {
        let level = min(max(level, Self.levelRange.lowerBound), Self.levelRange.upperBound)
        let steps = fine ? Self.fineStepsPerScale : Self.segmentCount
        switch direction {
        case .up:
            guard level < maximum else { return level }
            // First grid point above the current level. Grid points are at most one unit apart
            // when a step is under one unit, so this is always at least level + 1.
            let next = (0...steps).lazy.map { gridLevel($0, steps: steps) }.first { $0 > level }
            return next ?? maximum
        case .down:
            guard level > 0 else { return 0 }
            // Above the maximum, step down from the maximum (where the display already is).
            let ceiling = min(level, maximum)
            let previous = (0...steps).reversed().lazy.map { gridLevel($0, steps: steps) }.first { $0 < ceiling }
            return previous ?? 0
        }
    }

    /// Filled segments out of `segmentCount` for an on-screen indicator: 0 only when silent, all 16
    /// only at (or above) the maximum.
    public func filledSegments(forLevel level: Int) -> Int {
        let level = clampedToScale(level)
        if level <= 0 { return 0 }
        if level >= maximum { return Self.segmentCount }
        let segments = Int((Double(level) * Double(Self.segmentCount) / Double(maximum)).rounded())
        return min(max(segments, 1), Self.segmentCount - 1)
    }

    /// True when the level is at the user's limit (or above it), so "up" will not raise it.
    public func isAtLimit(_ level: Int) -> Bool {
        level >= maximum
    }

    private func gridLevel(_ index: Int, steps: Int) -> Int {
        Int((Double(index) * Double(maximum) / Double(steps)).rounded())
    }

    private func clampedToScale(_ level: Int) -> Int {
        min(max(level, 0), maximum)
    }
}
