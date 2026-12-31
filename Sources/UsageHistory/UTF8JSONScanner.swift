import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

struct UTF8Slice {
    let base: UnsafePointer<UInt8>
    let start: Int
    let count: Int
    let hasEscape: Bool

    @inline(__always)
    func equals(_ literal: StaticString) -> Bool {
        if !hasEscape {
            guard count == literal.utf8CodeUnitCount else { return false }
            if count == 0 { return true }
            return memcmp(base.advanced(by: start), literal.utf8Start, count) == 0
        }
        guard let decoded = decodeString() else { return false }
        return decoded.utf8.withContiguousStorageIfAvailable { buffer in
            buffer.count == literal.utf8CodeUnitCount
                && (buffer.isEmpty || memcmp(buffer.baseAddress!, literal.utf8Start, buffer.count) == 0)
        } ?? (decoded == literal.withUTF8Buffer { String(decoding: $0, as: UTF8.self) })
    }

    @inline(__always)
    func equalsBytes(_ bytes: [UInt8]) -> Bool {
        if !hasEscape {
            guard count == bytes.count else { return false }
            if count == 0 { return true }
            return bytes.withUnsafeBufferPointer { memcmp(base.advanced(by: start), $0.baseAddress!, count) == 0 }
        }
        guard let decoded = decodeString() else { return false }
        return decoded.utf8.elementsEqual(bytes)
    }

    @inline(__always)
    var rawBuffer: UnsafeBufferPointer<UInt8> {
        UnsafeBufferPointer(start: base.advanced(by: start), count: count)
    }

    func decodeString() -> String? {
        if !hasEscape {
            return String(decoding: rawBuffer, as: UTF8.self)
        }
        return UTF8JSONScanner.unescapeString(base.advanced(by: start), count: count)
    }
}

struct UTF8JSONScanner {
    let base: UnsafePointer<UInt8>
    let count: Int
    var pos: Int

    init(buffer: UnsafeBufferPointer<UInt8>) {
        self.base = buffer.baseAddress ?? UnsafePointer<UInt8>(bitPattern: 1)!
        self.count = buffer.count
        self.pos = 0
    }

    init(base: UnsafePointer<UInt8>, start: Int, end: Int) {
        self.base = base
        self.count = end
        self.pos = start
    }

    @inline(__always)
    mutating func skipWhitespace() {
        while pos < count {
            let b = base[pos]
            if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
                pos += 1
            } else {
                break
            }
        }
    }

    @inline(__always)
    func peek() -> UInt8? {
        pos < count ? base[pos] : nil
    }

    @inline(__always)
    mutating func expectByte(_ byte: UInt8) -> Bool {
        skipWhitespace()
        guard pos < count, base[pos] == byte else { return false }
        pos += 1
        return true
    }

    mutating func readStringSlice() -> UTF8Slice? {
        skipWhitespace()
        guard pos < count, base[pos] == 0x22 else { return nil }
        pos += 1
        let start = pos
        var hasEscape = false
        while pos < count {
            guard let found = memchr(base.advanced(by: pos), 0x22, count - pos) else {
                return nil
            }
            let quotePos = base.distance(to: found.assumingMemoryBound(to: UInt8.self))
            var backslashes = 0
            var scan = quotePos - 1
            while scan >= start && base[scan] == 0x5C {
                backslashes += 1
                scan -= 1
            }
            if (backslashes & 1) == 0 {
                if !hasEscape {
                    if memchr(base.advanced(by: start), 0x5C, quotePos - start) != nil {
                        hasEscape = true
                    }
                }
                let slice = UTF8Slice(base: base, start: start, count: quotePos - start, hasEscape: hasEscape)
                pos = quotePos + 1
                return slice
            }
            hasEscape = true
            pos = quotePos + 1
        }
        return nil
    }

    @inline(__always)
    mutating func skipString() -> Bool {
        skipWhitespace()
        guard pos < count, base[pos] == 0x22 else { return false }
        pos += 1
        let start = pos
        while pos < count {
            guard let found = memchr(base.advanced(by: pos), 0x22, count - pos) else {
                return false
            }
            let quotePos = base.distance(to: found.assumingMemoryBound(to: UInt8.self))
            var backslashes = 0
            var scan = quotePos - 1
            while scan >= start && base[scan] == 0x5C {
                backslashes += 1
                scan -= 1
            }
            pos = quotePos + 1
            if (backslashes & 1) == 0 {
                return true
            }
        }
        return false
    }

    mutating func readString() -> String? {
        guard let slice = readStringSlice() else { return nil }
        return slice.decodeString()
    }

    mutating func readBool() -> Bool? {
        skipWhitespace()
        guard pos < count else { return nil }
        if base[pos] == 0x74 {
            guard pos + 4 <= count,
                  base[pos + 1] == 0x72, base[pos + 2] == 0x75, base[pos + 3] == 0x65 else { return nil }
            pos += 4
            return true
        }
        if base[pos] == 0x66 {
            guard pos + 5 <= count,
                  base[pos + 1] == 0x61, base[pos + 2] == 0x6C, base[pos + 3] == 0x73, base[pos + 4] == 0x65
            else { return nil }
            pos += 5
            return false
        }
        return nil
    }

    mutating func readOptionalBool() -> (valid: Bool, value: Bool?) {
        skipWhitespace()
        guard pos < count else { return (false, nil) }
        let b = base[pos]
        if b == 0x74 || b == 0x66 {
            if let v = readBool() { return (true, v) }
            return (false, nil)
        }
        return (skipValue(), nil)
    }

    mutating func readOptionalString() -> (valid: Bool, value: String?) {
        skipWhitespace()
        guard pos < count else { return (false, nil) }
        if base[pos] == 0x22 {
            if let s = readString() { return (true, s) }
            return (false, nil)
        }
        return (skipValue(), nil)
    }

    mutating func readOptionalStringSlice() -> (valid: Bool, value: UTF8Slice?) {
        skipWhitespace()
        guard pos < count else { return (false, nil) }
        if base[pos] == 0x22 {
            if let s = readStringSlice() { return (true, s) }
            return (false, nil)
        }
        return (skipValue(), nil)
    }

    mutating func readOptionalInt() -> (valid: Bool, value: Int?) {
        skipWhitespace()
        guard pos < count else { return (false, nil) }
        let first = base[pos]
        guard first == 0x2D || (first >= 0x30 && first <= 0x39) else {
            return (skipValue(), nil)
        }
        let start = pos
        var negative = false
        if base[pos] == 0x2D {
            negative = true
            pos += 1
            guard pos < count, base[pos] >= 0x30, base[pos] <= 0x39 else { return (false, nil) }
        }
        var acc: Int64 = 0
        var overflow = false
        if base[pos] == 0x30 {
            pos += 1
        } else {
            while pos < count {
                let b = base[pos]
                guard b >= 0x30, b <= 0x39 else { break }
                let digit = Int64(b - 48)
                let (mul, o1) = acc.multipliedReportingOverflow(by: 10)
                let (sum, o2) = mul.addingReportingOverflow(digit)
                if o1 || o2 { overflow = true } else { acc = sum }
                pos += 1
            }
        }
        if pos < count {
            let next = base[pos]
            if next == 0x2E || next == 0x65 || next == 0x45 {
                pos = start
                let (valid, dbl) = readOptionalDouble()
                guard valid, let dbl else { return (valid, nil) }
                return (true, Int(exactly: dbl))
            }
        }
        if overflow {
            pos = start
            let (valid, dbl) = readOptionalDouble()
            guard valid, let dbl else { return (valid, nil) }
            return (true, Int(exactly: dbl))
        }
        return (true, Int(negative ? -acc : acc))
    }

    mutating func readOptionalDouble() -> (valid: Bool, value: Double?) {
        skipWhitespace()
        guard pos < count else { return (false, nil) }
        let first = base[pos]
        guard first == 0x2D || (first >= 0x30 && first <= 0x39) else {
            return (skipValue(), nil)
        }
        let start = pos
        if base[pos] == 0x2D { pos += 1 }
        guard pos < count, base[pos] >= 0x30, base[pos] <= 0x39 else { return (false, nil) }
        while pos < count, base[pos] >= 0x30, base[pos] <= 0x39 { pos += 1 }
        var isFloat = false
        if pos < count, base[pos] == 0x2E {
            isFloat = true
            pos += 1
            guard pos < count, base[pos] >= 0x30, base[pos] <= 0x39 else { return (false, nil) }
            while pos < count, base[pos] >= 0x30, base[pos] <= 0x39 { pos += 1 }
        }
        if pos < count, base[pos] == 0x65 || base[pos] == 0x45 {
            isFloat = true
            pos += 1
            if pos < count, base[pos] == 0x2B || base[pos] == 0x2D { pos += 1 }
            guard pos < count, base[pos] >= 0x30, base[pos] <= 0x39 else { return (false, nil) }
            while pos < count, base[pos] >= 0x30, base[pos] <= 0x39 { pos += 1 }
        }
        let len = pos - start
        if !isFloat && len <= 15 {
            var p = start
            var neg = false
            if base[p] == 0x2D { neg = true; p += 1 }
            var acc: Int64 = 0
            while p < pos {
                acc = acc * 10 + Int64(base[p] - 48)
                p += 1
            }
            return (true, Double(neg ? -acc : acc))
        }
        if len < 63 {
            var stackBuf: (
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
            ) = (
                0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
            )
            let val: Double? = withUnsafeMutableBytes(of: &stackBuf) { raw in
                memcpy(raw.baseAddress!, base.advanced(by: start), len)
                raw[len] = 0
                var endPtr: UnsafeMutablePointer<CChar>?
                let cptr = raw.baseAddress!.assumingMemoryBound(to: CChar.self)
                let parsed = strtod(cptr, &endPtr)
                guard let endPtr, cptr.distance(to: endPtr) == len else { return nil }
                return parsed
            }
            return (val != nil, val)
        }
        let s = String(decoding: UnsafeBufferPointer(start: base.advanced(by: start), count: len), as: UTF8.self)
        return (Double(s) != nil, Double(s))
    }

    mutating func skipValue() -> Bool {
        skipWhitespace()
        guard pos < count else { return false }
        switch base[pos] {
        case 0x22:
            return skipString()
        case 0x7B, 0x5B:
            return skipContainer()
        case 0x74:
            guard pos + 4 <= count,
                  base[pos + 1] == 0x72, base[pos + 2] == 0x75, base[pos + 3] == 0x65 else { return false }
            pos += 4
            return true
        case 0x66:
            guard pos + 5 <= count,
                  base[pos + 1] == 0x61, base[pos + 2] == 0x6C, base[pos + 3] == 0x73, base[pos + 4] == 0x65
            else { return false }
            pos += 5
            return true
        case 0x6E:
            guard pos + 4 <= count,
                  base[pos + 1] == 0x75, base[pos + 2] == 0x6C, base[pos + 3] == 0x6C else { return false }
            pos += 4
            return true
        case 0x2D, 0x30...0x39:
            return skipNumber()
        default:
            return false
        }
    }

    @inline(__always)
    private mutating func skipNumber() -> Bool {
        if base[pos] == 0x2D { pos += 1 }
        guard pos < count, base[pos] >= 0x30, base[pos] <= 0x39 else { return false }
        while pos < count, base[pos] >= 0x30, base[pos] <= 0x39 { pos += 1 }
        if pos < count, base[pos] == 0x2E {
            pos += 1
            guard pos < count, base[pos] >= 0x30, base[pos] <= 0x39 else { return false }
            while pos < count, base[pos] >= 0x30, base[pos] <= 0x39 { pos += 1 }
        }
        if pos < count, base[pos] == 0x65 || base[pos] == 0x45 {
            pos += 1
            if pos < count, base[pos] == 0x2B || base[pos] == 0x2D { pos += 1 }
            guard pos < count, base[pos] >= 0x30, base[pos] <= 0x39 else { return false }
            while pos < count, base[pos] >= 0x30, base[pos] <= 0x39 { pos += 1 }
        }
        return true
    }

    private mutating func skipContainer() -> Bool {
        var depth = 0
        while pos < count {
            let b = base[pos]
            if b == 0x22 {
                guard skipString() else { return false }
            } else if b == 0x7B || b == 0x5B {
                depth += 1
                pos += 1
            } else if b == 0x7D || b == 0x5D {
                depth -= 1
                pos += 1
                if depth == 0 { return true }
            } else {
                pos += 1
            }
        }
        return false
    }

    mutating func scanObject(_ body: (UTF8Slice, inout UTF8JSONScanner) -> Bool) -> Bool {
        guard expectByte(0x7B) else { return false }
        skipWhitespace()
        if pos < count, base[pos] == 0x7D {
            pos += 1
            return true
        }
        while true {
            guard let key = readStringSlice() else { return false }
            guard expectByte(0x3A) else { return false }
            guard body(key, &self) else { return false }
            skipWhitespace()
            guard pos < count else { return false }
            let sep = base[pos]
            if sep == 0x2C {
                pos += 1
                continue
            }
            if sep == 0x7D {
                pos += 1
                return true
            }
            return false
        }
    }

    mutating func scanArray(_ body: (inout UTF8JSONScanner) -> Bool) -> Bool {
        guard expectByte(0x5B) else { return false }
        skipWhitespace()
        if pos < count, base[pos] == 0x5D {
            pos += 1
            return true
        }
        while true {
            guard body(&self) else { return false }
            skipWhitespace()
            guard pos < count else { return false }
            let sep = base[pos]
            if sep == 0x2C {
                pos += 1
                continue
            }
            if sep == 0x5D {
                pos += 1
                return true
            }
            return false
        }
    }

    mutating func isAtEnd() -> Bool {
        skipWhitespace()
        return pos == count
    }

    static func unescapeString(_ ptr: UnsafePointer<UInt8>, count: Int) -> String? {
        var out: [UInt8] = []
        out.reserveCapacity(count)
        var i = 0
        while i < count {
            let b = ptr[i]
            if b != 0x5C {
                if let nextSlash = memchr(ptr.advanced(by: i), 0x5C, count - i) {
                    let slashIdx = ptr.distance(to: nextSlash.assumingMemoryBound(to: UInt8.self))
                    out.append(contentsOf: UnsafeBufferPointer(start: ptr.advanced(by: i), count: slashIdx - i))
                    i = slashIdx
                } else {
                    out.append(contentsOf: UnsafeBufferPointer(start: ptr.advanced(by: i), count: count - i))
                    break
                }
                continue
            }
            i += 1
            guard i < count else { return nil }
            switch ptr[i] {
            case 0x22: out.append(0x22); i += 1
            case 0x5C: out.append(0x5C); i += 1
            case 0x2F: out.append(0x2F); i += 1
            case 0x62: out.append(0x08); i += 1
            case 0x66: out.append(0x0C); i += 1
            case 0x6E: out.append(0x0A); i += 1
            case 0x72: out.append(0x0D); i += 1
            case 0x74: out.append(0x09); i += 1
            case 0x75:
                i += 1
                guard let unit = parseHex4(ptr, at: i, count: count) else { return nil }
                i += 4
                let scalarValue: UInt32
                if (0xD800...0xDBFF).contains(unit) {
                    guard i + 6 <= count, ptr[i] == 0x5C, ptr[i + 1] == 0x75,
                          let low = parseHex4(ptr, at: i + 2, count: count),
                          (0xDC00...0xDFFF).contains(low) else { return nil }
                    i += 6
                    scalarValue = 0x10000 + ((UInt32(unit - 0xD800) << 10) | UInt32(low - 0xDC00))
                } else if (0xDC00...0xDFFF).contains(unit) {
                    return nil
                } else {
                    scalarValue = UInt32(unit)
                }
                appendUTF8(scalarValue, to: &out)
            default:
                return nil
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    @inline(__always)
    private static func parseHex4(_ ptr: UnsafePointer<UInt8>, at index: Int, count: Int) -> UInt16? {
        guard index + 4 <= count else { return nil }
        var value: UInt16 = 0
        for offset in 0..<4 {
            let b = ptr[index + offset]
            let digit: UInt16
            if b >= 0x30 && b <= 0x39 { digit = UInt16(b - 0x30) }
            else if b >= 0x61 && b <= 0x66 { digit = UInt16(b - 0x61 + 10) }
            else if b >= 0x41 && b <= 0x46 { digit = UInt16(b - 0x41 + 10) }
            else { return nil }
            value = (value << 4) | digit
        }
        return value
    }

    @inline(__always)
    private static func appendUTF8(_ scalar: UInt32, to out: inout [UInt8]) {
        if scalar < 0x80 {
            out.append(UInt8(scalar))
        } else if scalar < 0x800 {
            out.append(UInt8(0xC0 | (scalar >> 6)))
            out.append(UInt8(0x80 | (scalar & 0x3F)))
        } else if scalar < 0x10000 {
            out.append(UInt8(0xE0 | (scalar >> 12)))
            out.append(UInt8(0x80 | ((scalar >> 6) & 0x3F)))
            out.append(UInt8(0x80 | (scalar & 0x3F)))
        } else {
            out.append(UInt8(0xF0 | (scalar >> 18)))
            out.append(UInt8(0x80 | ((scalar >> 12) & 0x3F)))
            out.append(UInt8(0x80 | ((scalar >> 6) & 0x3F)))
            out.append(UInt8(0x80 | (scalar & 0x3F)))
        }
    }
}
