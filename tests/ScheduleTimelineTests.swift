import Foundation

@main
struct ScheduleTimelineTests {
    static func main() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let midnight = calendar.date(from: DateComponents(year: 2026, month: 10, day: 6))!

        func verify(_ times: [String], expected: (Int) -> Int) {
            let timeline = ScheduleTimeline(startTimes: times)!
            // Verify every minute, including both sides of every period boundary.
            for minute in 0..<1440 {
                let date = midnight.addingTimeInterval(TimeInterval(minute * 60))
                precondition(timeline.activeIndex(at: date, calendar: calendar) == expected(minute), "\(times) minute \(minute)")
            }
        }
        verify(["06:00", "10:00", "17:00", "20:00"]) { minute in
            switch minute {
            case 360..<600: return 0
            case 600..<1020: return 1
            case 1020..<1200: return 2
            default: return 3
            }
        }
        verify(["05:00", "07:30", "22:45", "00:30"]) { minute in
            switch minute {
            case 300..<450: return 0
            case 450..<1365: return 1
            case 0..<30, 1365..<1440: return 2
            default: return 3
            }
        }
        verify(["23:00", "01:30", "10:00", "12:00"]) { minute in
            switch minute {
            case 0..<90, 1380..<1440: return 0
            case 90..<600: return 1
            case 600..<720: return 2
            default: return 3
            }
        }
        for invalid in [
            ["06:00", "06:00", "17:00", "20:00"],
            ["10:00", "12:30", "10:45", "12:45"],
            ["06:00", "10:00", "17:00", "06:00"],
            ["6:00", "10:00", "17:00", "20:00"],
            ["24:00", "10:00", "17:00", "20:00"],
            ["06:60", "10:00", "17:00", "20:00"],
            ["06:00", "", "17:00", "20:00"],
            ["06:00", "10:00", "17:00"]
        ] {
            precondition(ScheduleTimeline(startTimes: invalid) == nil, "Accepted invalid schedule: \(invalid)")
        }

        let wrapped = ScheduleTimeline(startTimes: ["05:00", "07:30", "22:45", "00:30"])!
        let late = midnight.addingTimeInterval(23 * 3600 + 59 * 60)
        let next = wrapped.next(after: late, calendar: calendar)!
        precondition(next.index == 3 && next.date == midnight.addingTimeInterval(24 * 3600 + 30 * 60))
        let afterBoundary = wrapped.next(after: next.date, calendar: calendar)!
        precondition(afterBoundary.index == 0 && afterBoundary.date == midnight.addingTimeInterval(29 * 3600))

        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let normal = ScheduleTimeline(startTimes: ["06:00", "10:00", "17:00", "20:00"])!
        for day in [(2026, 3, 8), (2026, 11, 1)] {
            let start = calendar.date(from: DateComponents(year: day.0, month: day.1, day: day.2))!
            let next = normal.next(after: start, calendar: calendar)!
            let components = calendar.dateComponents([.day, .hour, .minute], from: next.date)
            precondition(next.index == 0 && components.day == day.2 && components.hour == 6 && components.minute == 0)
        }
        print("ScheduleTimeline: 4,320 minute checks, invalid schedules, midnight and DST transitions passed")
    }
}
