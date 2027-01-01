import CDecompress
import Compression
import Foundation

/// Decompresses the kinds of files that packages are made of.
enum Decompression {
    enum Problem: Error, Equatable {
        case damaged
        case tooLarge
        case unknownKind(String)
    }

    /// `kind` is the ending of the file name. `output` gets no larger than `limit`, whatever the input says about itself.
    static func decompress(_ input: Data, kind: String, to output: URL, limit: Int) throws {
        guard FileManager.default.createFile(atPath: output.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: output.path])
        }
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        let sink = Sink(handle, room: limit)
        switch kind {
        case "", "tar": sink.take(input)
        case "gz": try sink.run(CDecompressGzip, input)
        case "bz2": try sink.run(CDecompressBzip2, input)
        case "zst": try sink.run(CDecompressZstd, input)
        case "xz", "lzma": try lzma(input, sink)
        default: throw Problem.unknownKind(kind)
        }
        if let failure = sink.failure { throw failure }
    }

    /// Apple's decoder reads the current format as well as the one from before it. Their documentation only mentions the
    /// first, but both work, also on iOS 26.
    private static func lzma(_ input: Data, _ sink: Sink) throws {
        var rest = input
        do {
            let filter = try InputFilter(.decompress, using: .lzma, bufferCapacity: 1 << 16) { (count: Int) -> Data? in
                defer { rest = rest.dropFirst(count) }
                return rest.prefix(count)
            }
            while let piece = try autoreleasepool(invoking: { try filter.readData(ofLength: 1 << 18) }) {
                guard sink.take(piece) else { return }
            }
        } catch is FilterError {
            throw Problem.damaged
        }
    }

    private final class Sink {
        private let handle: FileHandle
        private var room: Int
        var failure: (any Error)?

        init(_ handle: FileHandle, room: Int) {
            self.handle = handle
            self.room = room
        }

        @discardableResult
        func take(_ piece: Data) -> Bool {
            room -= piece.count
            guard room >= 0 else {
                failure = Problem.tooLarge
                return false
            }
            do {
                try handle.write(contentsOf: piece)
                return true
            } catch {
                failure = error
                return false
            }
        }

        typealias Decoder = (
            UnsafePointer<UInt8>?, Int, CDecompressOutput?, UnsafeMutableRawPointer?
        ) -> Bool

        func run(_ decoder: Decoder, _ input: Data) throws {
            let isWhole = input.withUnsafeBytes { bytes in
                decoder(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, { context, piece, count in
                    guard let context, let piece else { return false }
                    return Unmanaged<Sink>.fromOpaque(context).takeUnretainedValue().take(Data(bytes: piece, count: count))
                }, Unmanaged.passUnretained(self).toOpaque())
            }
            if let failure { throw failure }
            guard isWhole else { throw Problem.damaged }
        }
    }
}
