import Foundation

/// Four consecutive periods on a circular, local-time clock, anchored at morning.
struct ScheduleTimeline {
    private let starts: [Int]
    private let offsets: [Int]

    init?(startTimes: [String]) {
        guard startTimes.count == 4 else { return nil }
        let starts = startTimes.compactMap(Self.minutes)
        guard starts.count == 4 else { return nil }
        let offsets = starts.map { ($0 - starts[0] + 1440) % 1440 }
        guard zip(offsets, offsets.dropFirst()).allSatisfy({ $0 < $1 }) else { return nil }
        self.starts = starts
        self.offsets = offsets
    }

    private static func minutes(_ text: String) -> Int? {
        let bytes = Array(text.utf8)
        guard bytes.count == 5, bytes[2] == 58,
              [0, 1, 3, 4].allSatisfy({ (48...57).contains(bytes[$0]) }) else { return nil }
        let hour = Int(bytes[0] - 48) * 10 + Int(bytes[1] - 48)
        let minute = Int(bytes[3] - 48) * 10 + Int(bytes[4] - 48)
        guard hour < 24, minute < 60 else { return nil }
        return hour * 60 + minute
    }

    func activeIndex(at date: Date, calendar: Calendar = .current) -> Int {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        let now = (components.hour ?? 0) * 60 + (components.minute ?? 0)
        let offset = (now - starts[0] + 1440) % 1440
        return offsets.lastIndex(where: { $0 <= offset }) ?? 0
    }

    func next(after date: Date, calendar: Calendar = .current) -> (index: Int, date: Date)? {
        starts.enumerated().compactMap { index, minutes -> (index: Int, date: Date)? in
            // Match wall-clock time rather than adding seconds to midnight (DST days vary in length).
            guard let next = calendar.nextDate(after: date,
                                              matching: DateComponents(hour: minutes / 60, minute: minutes % 60),
                                              matchingPolicy: .nextTime) else { return nil }
            return (index, next)
        }.min { $0.date < $1.date }
    }
}
