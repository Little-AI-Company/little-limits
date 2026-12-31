public enum ProjectKey {
    public static func make(workingDirectory: String, salt: [UInt8]) -> String {
        var path = workingDirectory
        return path.withUTF8 { buffer in
            make(workingDirectoryUTF8: buffer, salt: salt)
        }
    }

    static func make(workingDirectoryUTF8 bytes: UnsafeBufferPointer<UInt8>, salt: [UInt8]) -> String {
        var end = bytes.count
        while end > 1, bytes[end - 1] == 0x2F { end -= 1 }
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in salt {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01b3
        }
        var i = 0
        while i < end {
            hash ^= UInt64(bytes[i])
            hash &*= 0x0000_0100_0000_01b3
            i += 1
        }
        return hex16(hash)
    }

    private static func hex16(_ value: UInt64) -> String {
        var buffer: (
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
        ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        return withUnsafeMutableBytes(of: &buffer) { raw in
            let dst = raw.bindMemory(to: UInt8.self)
            var v = value
            for i in stride(from: 15, through: 0, by: -1) {
                let nibble = UInt8(v & 0xF)
                dst[i] = nibble < 10 ? (0x30 + nibble) : (0x57 + nibble)
                v >>= 4
            }
            return String(decoding: dst, as: UTF8.self)
        }
    }
}
