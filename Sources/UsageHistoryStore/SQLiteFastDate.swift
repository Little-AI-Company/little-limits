import Foundation
import GRDB
import SQLite3

enum SQLiteFastDate {
    static func bindDate(_ date: Date, to stmt: SQLiteStatement, column: Int32) {
        let interval = date.timeIntervalSince1970
        if interval >= 0 && interval < 253_402_300_800 {
            let totalMillis = Int64((interval * 1000.0).rounded())
            if totalMillis >= 0 {
                let wholeSeconds = totalMillis / 1000
                let millis = Int(totalMillis % 1000)
                let days = wholeSeconds / 86_400
                let daySeconds = Int(wholeSeconds % 86_400)
                let hour = daySeconds / 3_600
                let minute = (daySeconds % 3_600) / 60
                let second = daySeconds % 60

                let z = days + 719_468
                let era = (z >= 0 ? z : z - 146_096) / 146_097
                let doe = Int(z - era * 146_097)
                let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365
                var year = yoe + Int(era) * 400
                let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
                let mp = (5 * doy + 2) / 153
                let day = doy - (153 * mp + 2) / 5 + 1
                let month = mp + (mp < 10 ? 3 : -9)
                if month <= 2 { year += 1 }

                if year >= 0 && year <= 9999 {
                    var buf: (
                        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
                    ) = (
                        0, 0, 0, 0, 45, 0, 0, 45,
                        0, 0, 32, 0, 0, 58, 0, 0,
                        58, 0, 0, 46, 0, 0, 0, 0
                    )
                    withUnsafeMutableBytes(of: &buf) { raw in
                        let p = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
                        p[0] = UInt8(48 + (year / 1000) % 10)
                        p[1] = UInt8(48 + (year / 100) % 10)
                        p[2] = UInt8(48 + (year / 10) % 10)
                        p[3] = UInt8(48 + year % 10)
                        p[5] = UInt8(48 + month / 10)
                        p[6] = UInt8(48 + month % 10)
                        p[8] = UInt8(48 + day / 10)
                        p[9] = UInt8(48 + day % 10)
                        p[11] = UInt8(48 + hour / 10)
                        p[12] = UInt8(48 + hour % 10)
                        p[14] = UInt8(48 + minute / 10)
                        p[15] = UInt8(48 + minute % 10)
                        p[17] = UInt8(48 + second / 10)
                        p[18] = UInt8(48 + second % 10)
                        p[20] = UInt8(48 + (millis / 100) % 10)
                        p[21] = UInt8(48 + (millis / 10) % 10)
                        p[22] = UInt8(48 + millis % 10)
                        sqlite3_bind_text(stmt, column, raw.baseAddress!.assumingMemoryBound(to: CChar.self), 23,
                                          unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                    }
                    return
                }
            }
        }
        let text = String.fromDatabaseValue(date.databaseValue) ?? ""
        bindText(text, to: stmt, column: column)
    }

    @inline(__always)
    static func bindOptionalDate(_ date: Date?, to stmt: SQLiteStatement, column: Int32) {
        if let date {
            bindDate(date, to: stmt, column: column)
        } else {
            sqlite3_bind_null(stmt, column)
        }
    }

    @inline(__always)
    static func bindText(_ text: String, to stmt: SQLiteStatement, column: Int32) {
        var copy = text
        copy.withUTF8 { buf in
            let ptr = buf.baseAddress.map { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) }
            sqlite3_bind_text(stmt, column, ptr, Int32(buf.count),
                              unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
    }

    @inline(__always)
    static func bindOptionalText(_ text: String?, to stmt: SQLiteStatement, column: Int32) {
        if let text {
            bindText(text, to: stmt, column: column)
        } else {
            sqlite3_bind_null(stmt, column)
        }
    }

    @inline(__always)
    static func bindOptionalInt(_ value: Int?, to stmt: SQLiteStatement, column: Int32) {
        if let value {
            sqlite3_bind_int64(stmt, column, Int64(value))
        } else {
            sqlite3_bind_null(stmt, column)
        }
    }

    @inline(__always)
    static func bindOptionalBool(_ value: Bool?, to stmt: SQLiteStatement, column: Int32) {
        if let value {
            sqlite3_bind_int64(stmt, column, value ? 1 : 0)
        } else {
            sqlite3_bind_null(stmt, column)
        }
    }

    @inline(__always)
    static func bindUUID(_ uuid: UUID, to stmt: SQLiteStatement, column: Int32) {
        var bytes = uuid.uuid
        _ = withUnsafeBytes(of: &bytes) { raw in
            sqlite3_bind_blob(stmt, column, raw.baseAddress, 16,
                              unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
    }

    struct ParsedTimestamp {
        let wholeSeconds: Int64
        let fraction: Double

        @inline(__always)
        var timeIntervalSince1970: Double {
            Double(wholeSeconds) + fraction
        }

        @inline(__always)
        func intervalSince(_ earlier: ParsedTimestamp) -> Double {
            Double(wholeSeconds - earlier.wholeSeconds) + (fraction - earlier.fraction)
        }

        @inline(__always)
        func isEarlierThan(_ other: ParsedTimestamp) -> Bool {
            if wholeSeconds != other.wholeSeconds { return wholeSeconds < other.wholeSeconds }
            return fraction < other.fraction
        }

        @inline(__always)
        func isLaterThan(_ other: ParsedTimestamp) -> Bool {
            if wholeSeconds != other.wholeSeconds { return wholeSeconds > other.wholeSeconds }
            return fraction > other.fraction
        }
    }

    @inline(__always)
    static func parseTimestamp(_ sqlite: SQLiteStatement, column: Int32) -> ParsedTimestamp? {
        switch sqlite3_column_type(sqlite, column) {
        case SQLITE_INTEGER, SQLITE_FLOAT:
            let value = sqlite3_column_double(sqlite, column)
            let whole = Int64(value.rounded(.towardZero))
            return ParsedTimestamp(wholeSeconds: whole, fraction: value - Double(whole))
        case SQLITE_TEXT:
            guard let ptr = sqlite3_column_text(sqlite, column) else { return nil }
            let length = Int(sqlite3_column_bytes(sqlite, column))
            if let fast = parseISO8601UTC(ptr, length) { return fast }
            guard let date = Date(sqliteStatement: sqlite, index: column) else { return nil }
            let value = date.timeIntervalSince1970
            let whole = Int64(value.rounded(.towardZero))
            return ParsedTimestamp(wholeSeconds: whole, fraction: value - Double(whole))
        default:
            return nil
        }
    }

    static func parseISO8601UTC(_ ptr: UnsafePointer<UInt8>, _ length: Int) -> ParsedTimestamp? {
        guard length >= 19,
              ptr[4] == 45, ptr[7] == 45,
              ptr[10] == 32 || ptr[10] == 84,
              ptr[13] == 58, ptr[16] == 58 else { return nil }
        guard let year = parseDigits(ptr, start: 0, count: 4),
              let month = parseDigits(ptr, start: 5, count: 2), (1...12).contains(month),
              let day = parseDigits(ptr, start: 8, count: 2), (1...31).contains(day),
              let hour = parseDigits(ptr, start: 11, count: 2), (0...23).contains(hour),
              let minute = parseDigits(ptr, start: 14, count: 2), (0...59).contains(minute),
              let second = parseDigits(ptr, start: 17, count: 2), (0...60).contains(second) else { return nil }
        var position = 19
        var fraction = 0.0
        if position < length, ptr[position] == 46 {
            position += 1
            var scale = 0.1
            var digits = 0
            while position < length {
                let byte = ptr[position]
                guard byte >= 48, byte <= 57 else { break }
                fraction += Double(byte - 48) * scale
                scale *= 0.1
                position += 1
                digits += 1
            }
            guard digits > 0 else { return nil }
        }
        if position < length, ptr[position] == 90 { position += 1 }
        guard position == length else { return nil }
        let adjustedYear = month <= 2 ? year - 1 : year
        let era = (adjustedYear >= 0 ? adjustedYear : adjustedYear - 399) / 400
        let yearOfEra = adjustedYear - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        let days = Int64(era * 146_097 + dayOfEra - 719_468)
        let whole = days * 86_400 + Int64(hour * 3_600 + minute * 60 + second)
        return ParsedTimestamp(wholeSeconds: whole, fraction: fraction)
    }

    @inline(__always)
    private static func parseDigits(_ ptr: UnsafePointer<UInt8>, start: Int, count: Int) -> Int? {
        var value = 0
        for offset in 0..<count {
            let byte = ptr[start + offset]
            guard byte >= 48, byte <= 57 else { return nil }
            value = value * 10 + Int(byte - 48)
        }
        return value
    }
}
