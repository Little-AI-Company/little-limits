import Foundation

enum FastISO8601 {
    static func parse(_ buffer: UnsafeBufferPointer<UInt8>) -> Date? {
        guard let base = buffer.baseAddress else { return nil }
        return parse(base, count: buffer.count)
    }

    static func parse(_ ptr: UnsafePointer<UInt8>, count: Int) -> Date? {
        guard count >= 19, ptr[0] >= 48, ptr[0] <= 57 else { return nil }
        if ptr[4] == 45, ptr[7] == 45, (ptr[10] == 84 || ptr[10] == 116 || ptr[10] == 32),
           ptr[13] == 58, ptr[16] == 58,
           let year = digits(ptr, 0, 4),
           let month = digits(ptr, 5, 2), (1...12).contains(month),
           let day = digits(ptr, 8, 2), day >= 1, day <= daysInMonth(year: year, month: month),
           let hour = digits(ptr, 11, 2), hour <= 23,
           let minute = digits(ptr, 14, 2), minute <= 59,
           let second = digits(ptr, 17, 2), second <= 59 {
            var pos = 19
            var fraction = 0.0
            if pos < count, ptr[pos] == 46 {
                pos += 1
                var scale = 0.1
                var digitCount = 0
                while pos < count {
                    let b = ptr[pos]
                    guard b >= 48, b <= 57 else { break }
                    fraction += Double(b - 48) * scale
                    scale *= 0.1
                    pos += 1
                    digitCount += 1
                }
                if digitCount == 0 { return nil }
            }
            var offsetSeconds = 0
            if pos < count {
                let tz = ptr[pos]
                if tz == 90 || tz == 122 {
                    pos += 1
                } else if tz == 43 || tz == 45 {
                    let sign = tz == 43 ? 1 : -1
                    pos += 1
                    guard pos + 2 <= count, let tzHour = digits(ptr, pos, 2), tzHour <= 23 else { return nil }
                    pos += 2
                    var tzMin = 0
                    if pos < count {
                        if ptr[pos] == 58 { pos += 1 }
                        guard pos + 2 <= count, let parsedMin = digits(ptr, pos, 2), parsedMin <= 59 else { return nil }
                        tzMin = parsedMin
                        pos += 2
                    }
                    offsetSeconds = sign * (tzHour * 3_600 + tzMin * 60)
                } else {
                    return fallback(ptr, count: count)
                }
                guard pos == count else { return fallback(ptr, count: count) }
                let adjustedYear = month <= 2 ? year - 1 : year
                let era = (adjustedYear >= 0 ? adjustedYear : adjustedYear - 399) / 400
                let yearOfEra = adjustedYear - era * 400
                let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
                let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
                let days = Int64(era * 146_097 + dayOfEra - 719_468)
                let whole = days * 86_400 + Int64(hour * 3_600 + minute * 60 + second - offsetSeconds)
                return Date(timeIntervalSince1970: Double(whole) + fraction)
            }
        }
        return fallback(ptr, count: count)
    }

    private static func fallback(_ ptr: UnsafePointer<UInt8>, count: Int) -> Date? {
        let text = String(decoding: UnsafeBufferPointer(start: ptr, count: count), as: UTF8.self)
        if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
            return date
        }
        return try? Date(text, strategy: Date.ISO8601FormatStyle())
    }

    @inline(__always)
    private static func digits(_ ptr: UnsafePointer<UInt8>, _ start: Int, _ count: Int) -> Int? {
        var value = 0
        for i in 0..<count {
            let b = ptr[start + i]
            guard b >= 48, b <= 57 else { return nil }
            value = value * 10 + Int(b - 48)
        }
        return value
    }

    @inline(__always)
    private static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2:
            return (year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)) ? 29 : 28
        default:
            return 0
        }
    }
}
