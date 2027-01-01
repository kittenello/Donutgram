import UIKit

struct DGScheduleStop: Equatable {
    enum Mark: Equatable {
        case text(String)
        case symbol(String)
    }

    let mark: Mark
    let date: Date?
    let relative: String

    var isCustom: Bool { date == nil }

    static func stops(from now: Date, russian: Bool, calendar: Calendar = .current) -> [DGScheduleStop] {
        var stops = [
            DGScheduleStop(mark: .text(russian ? "15м" : "15m"), date: now.addingTimeInterval(15 * 60), relative: russian ? "через 15 мин" : "in 15 min"),
            DGScheduleStop(mark: .text(russian ? "30м" : "30m"), date: now.addingTimeInterval(30 * 60), relative: russian ? "через 30 мин" : "in 30 min"),
            DGScheduleStop(mark: .text(russian ? "1ч" : "1h"), date: now.addingTimeInterval(60 * 60), relative: russian ? "через час" : "in 1 hour"),
            DGScheduleStop(mark: .text(russian ? "3ч" : "3h"), date: now.addingTimeInterval(3 * 60 * 60), relative: russian ? "через 3 часа" : "in 3 hours"),
        ]
        let startOfToday = calendar.startOfDay(for: now)
        if let tonight = calendar.date(bySettingHour: 21, minute: 0, second: 0, of: startOfToday),
           tonight.timeIntervalSince(now) > 3.5 * 60 * 60 {
            stops.append(DGScheduleStop(mark: .symbol("moon.fill"), date: tonight, relative: russian ? "вечером" : "tonight"))
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday),
           let morning = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) {
            stops.append(DGScheduleStop(mark: .symbol("sun.horizon.fill"), date: morning, relative: russian ? "завтра утром" : "tomorrow morning"))
        }
        stops.append(DGScheduleStop(mark: .symbol("calendar"), date: nil, relative: russian ? "другое время" : "Custom"))
        return stops
    }

    func detail(now: Date, russian: Bool) -> String {
        guard let date else { return russian ? "дата и время" : "pick date and time" }
        if russian {
            let time = Self.timeFormatter.string(from: date)
            return Calendar.current.isDate(date, inSameDayAs: now) ? "сегодня в " + time : "завтра в " + time
        }
        return Self.phrase(for: date, now: now)
    }

    static func phrase(for date: Date, now: Date, calendar: Calendar = .current) -> String {
        let time = timeFormatter.string(from: date)
        if calendar.isDate(date, inSameDayAs: now) { return "today at \(time)" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return "tomorrow at \(time)"
        }
        return "on \(dayFormatter.string(from: date)) at \(time)"
    }

    static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f
    }()

    static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = "MMM d"
        return f
    }()
}
