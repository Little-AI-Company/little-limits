import Foundation
import libzstd
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public struct LogFileLine: Sendable, Equatable {
    public let data: Data
    public let byteOffset: Int64

    public init(data: Data, byteOffset: Int64) {
        self.data = data
        self.byteOffset = byteOffset
    }
}

public enum LogLineReaderError: Error, Equatable {
    case decompressorUnavailable
    case decompressionFailed(String)
    case truncatedCompressedFile
}

public final class LogLineReader {
    public static let defaultMaximumLineLength = 64 << 20
    private static let plainChunkSize = 256 << 10

    private let handle: FileHandle
    private let fd: Int32
    private let decompressor: ZstandardDecompressor?
    private let maximumLineLength: Int
    private var storage: UnsafeMutablePointer<UInt8>
    private var capacity: Int
    private var count = 0
    private var cursor = 0
    private var scanned = 0
    private var cursorOffset: Int64
    private var bytesToSkip: Int64
    private var isSkippingLongLine = false

    public init(path: String, startOffset: Int64 = 0, maximumLineLength: Int = LogLineReader.defaultMaximumLineLength)
        throws {
        handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        fd = handle.fileDescriptor
        self.maximumLineLength = maximumLineLength
        cursorOffset = startOffset
        let initialCapacity = Self.plainChunkSize * 2
        storage = UnsafeMutablePointer<UInt8>.allocate(capacity: initialCapacity)
        capacity = initialCapacity
        if path.hasSuffix(".zst") {
            do { decompressor = try ZstandardDecompressor() } catch {
                storage.deallocate()
                try? handle.close()
                throw error
            }
            bytesToSkip = startOffset
        } else {
            decompressor = nil
            bytesToSkip = 0
            do { try handle.seek(toOffset: UInt64(startOffset)) } catch {
                storage.deallocate()
                try? handle.close()
                throw error
            }
        }
    }

    deinit {
        storage.deallocate()
        try? handle.close()
    }

    public func nextLine() throws -> LogFileLine? {
        while let span = try nextLineSpan() {
            return LogFileLine(data: Data(bytes: storage.advanced(by: span.start), count: span.length),
                               byteOffset: span.offset)
        }
        return nil
    }

    public func forEachLine(_ body: (UnsafeBufferPointer<UInt8>, Int64) throws -> Void) throws {
        while let span = try nextLineSpan() {
            try body(UnsafeBufferPointer(start: storage.advanced(by: span.start), count: span.length), span.offset)
        }
    }

    private func nextLineSpan() throws -> (start: Int, length: Int, offset: Int64)? {
        while true {
            if scanned < count,
               let found = memchr(storage.advanced(by: scanned), 0x0A, count - scanned) {
                let newline = storage.distance(to: found.assumingMemoryBound(to: UInt8.self))
                let length = newline - cursor
                let isTooLong = isSkippingLongLine || length > maximumLineLength
                let lineStart = cursor
                let lineOffset = cursorOffset
                cursorOffset += Int64(length + 1)
                cursor = newline + 1
                scanned = cursor
                isSkippingLongLine = false
                if !isTooLong {
                    return (lineStart, length, lineOffset)
                }
                continue
            }
            scanned = count
            if count - cursor > maximumLineLength {
                cursorOffset += Int64(count - cursor)
                count = 0
                cursor = 0
                scanned = 0
                isSkippingLongLine = true
            }
            guard try readMore() else { return nil }
        }
    }

    private func readMore() throws -> Bool {
        if cursor > 0 {
            let remaining = count - cursor
            if remaining > 0 {
                memmove(storage, storage.advanced(by: cursor), remaining)
            }
            count = remaining
            scanned -= cursor
            cursor = 0
        }
        let countBefore = count
        while count == countBefore {
            if let decompressor {
                guard try decompressor.decompressBlock(fd: fd, into: { append($0) }) else { return false }
            } else {
                ensureCapacity(count + Self.plainChunkSize)
                while true {
                    let n = read(fd, storage.advanced(by: count), Self.plainChunkSize)
                    if n > 0 {
                        count += n
                        break
                    } else if n == 0 {
                        return false
                    } else if errno == EINTR {
                        continue
                    } else {
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                    }
                }
            }
        }
        return true
    }

    private func ensureCapacity(_ required: Int) {
        guard required > capacity else { return }
        var newCapacity = capacity
        while newCapacity < required { newCapacity *= 2 }
        let newStorage = UnsafeMutablePointer<UInt8>.allocate(capacity: newCapacity)
        if count > 0 {
            memcpy(newStorage, storage, count)
        }
        storage.deallocate()
        storage = newStorage
        capacity = newCapacity
    }

    private func append(_ bytes: UnsafeRawBufferPointer) {
        var offset = 0
        var available = bytes.count
        if bytesToSkip > 0 {
            let skipped = Int(min(bytesToSkip, Int64(available)))
            bytesToSkip -= Int64(skipped)
            offset = skipped
            available -= skipped
        }
        guard available > 0, let src = bytes.baseAddress else { return }
        ensureCapacity(count + available)
        memcpy(storage.advanced(by: count), src.advanced(by: offset), available)
        count += available
    }
}

private final class ZstandardDecompressor {
    private let inputChunkSize = ZSTD_DStreamInSize()
    private let context: OpaquePointer
    private var input: [UInt8]
    private var inputCount = 0
    private var inputPosition = 0
    private var output: [UInt8]
    private var mayHoldOutput = false
    private var isAtFrameBoundary = true

    init() throws {
        guard let context = ZSTD_createDCtx() else { throw LogLineReaderError.decompressorUnavailable }
        self.context = context
        input = [UInt8](repeating: 0, count: ZSTD_DStreamInSize())
        output = [UInt8](repeating: 0, count: ZSTD_DStreamOutSize())
    }

    deinit { ZSTD_freeDCtx(context) }

    func decompressBlock(fd: Int32, into sink: (UnsafeRawBufferPointer) -> Void) throws -> Bool {
        if inputPosition == inputCount && !mayHoldOutput {
            let bytesRead: Int = try input.withUnsafeMutableBytes { buf in
                while true {
                    let n = read(fd, buf.baseAddress!, inputChunkSize)
                    if n >= 0 { return n }
                    if errno == EINTR { continue }
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
            }
            if bytesRead == 0 {
                if !isAtFrameBoundary { throw LogLineReaderError.truncatedCompressedFile }
                return false
            }
            inputCount = bytesRead
            inputPosition = 0
        }
        try input.withUnsafeBytes { source in
            var inBuffer = ZSTD_inBuffer(src: source.baseAddress, size: inputCount, pos: inputPosition)
            try output.withUnsafeMutableBytes { destination in
                var outBuffer = ZSTD_outBuffer(dst: destination.baseAddress, size: destination.count, pos: 0)
                let result = ZSTD_decompressStream(context, &outBuffer, &inBuffer)
                if ZSTD_isError(result) != 0 {
                    throw LogLineReaderError.decompressionFailed(String(cString: ZSTD_getErrorName(result)))
                }
                inputPosition = inBuffer.pos
                mayHoldOutput = outBuffer.pos == outBuffer.size && result != 0
                isAtFrameBoundary = result == 0
                sink(UnsafeRawBufferPointer(rebasing: destination[..<outBuffer.pos]))
            }
        }
        return true
    }
}
