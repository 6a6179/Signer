import Foundation

public extension Date {
    /// How often the date changes between `start` and then: 0 is the same day and 1 is the next one, however few hours
    /// are in between.
    func days(after start: Date, in zone: TimeZone = .current) -> Int {
        /// By what a clock on the wall says. The time from one midnight to another is no good, because where the clocks
        /// change at midnight, one day of the year does not have any.
        func number(_ date: Date) -> Int {
            Int(((date.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: date))) / 86400).rounded(.down))
        }
        return number(self) - number(start)
    }
}
