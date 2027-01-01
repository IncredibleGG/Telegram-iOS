import Foundation
import CryptoKit
import zlib

/// Checksums and unzipping of whole files, in pieces: a pack is 50 MB. Blocking: never on the main thread.
enum LuminaSpeechFiles {
    enum Failure: Error, Equatable {
        /// Not the bytes it should be.
        case damaged
        case noSpace
        case disk(String)
    }

    private static let pieceSize = 1024 * 1024

    static func size(_ url: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path), (attributes[.type] as? FileAttributeType) == .typeRegular else {
            return nil
        }
        return (attributes[.size] as? NSNumber)?.int64Value
    }

    /// Whether the file is `size` bytes long with this SHA-256.
    static func matches(_ url: URL, size: Int64, sha256: String) -> Bool {
        guard LuminaSpeechFiles.size(url) == size, let handle = try? FileHandle(forReadingFrom: url) else {
            return false
        }
        defer {
            try? handle.close()
        }
        var hasher = SHA256()
        var isReadable = true
        var isAtEnd = false
        while isReadable && !isAtEnd {
            autoreleasepool {
                do {
                    if let piece = try handle.read(upToCount: LuminaSpeechFiles.pieceSize), !piece.isEmpty {
                        hasher.update(data: piece)
                    } else {
                        isAtEnd = true
                    }
                } catch {
                    isReadable = false
                }
            }
        }
        return isReadable && LuminaSpeechFiles.hex(hasher.finalize()) == sha256
    }

    static func matches(_ data: Data, size: Int64, sha256: String) -> Bool {
        return Int64(data.count) == size && LuminaSpeechFiles.hex(SHA256.hash(data: data)) == sha256
    }

    private static func hex(_ digest: SHA256Digest) -> String {
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Unzips `source` into the new file `destination`, which has to come out exactly `size` bytes long with this
    /// SHA-256; one byte more and it stops, whatever the zip file still holds. On any failure there is no
    /// `destination`.
    static func unzip(_ source: URL, to destination: URL, size: Int64, sha256: String) throws {
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: destination)
        guard fileManager.createFile(atPath: destination.path, contents: nil) else {
            throw Failure.disk("can't create \(destination.lastPathComponent)")
        }
        do {
            try LuminaSpeechFiles.inflate(source, into: destination, size: size, sha256: sha256)
        } catch {
            try? fileManager.removeItem(at: destination)
            throw LuminaSpeechFiles.failure(error)
        }
    }

    private static func inflate(_ source: URL, into destination: URL, size: Int64, sha256: String) throws {
        guard let input = gzopen(source.path, "rb") else {
            throw Failure.disk("can't open \(source.lastPathComponent)")
        }
        defer {
            gzclose(input)
        }
        let output = try FileHandle(forWritingTo: destination)
        defer {
            try? output.close()
        }
        gzbuffer(input, 256 * 1024)
        var hasher = SHA256()
        var written: Int64 = 0
        var buffer = [UInt8](repeating: 0, count: LuminaSpeechFiles.pieceSize)
        while true {
            let count = gzread(input, &buffer, UInt32(buffer.count))
            guard count >= 0 else {
                throw Failure.damaged
            }
            if count == 0 {
                break
            }
            written += Int64(count)
            guard written <= size else {
                throw Failure.damaged
            }
            try autoreleasepool {
                let piece = Data(buffer[0 ..< Int(count)])
                hasher.update(data: piece)
                try output.write(contentsOf: piece)
            }
        }
        guard written == size, LuminaSpeechFiles.hex(hasher.finalize()) == sha256 else {
            throw Failure.damaged
        }
        try output.synchronize()
    }

    /// Puts `source` in place of `destination` in one step: a reader sees the old file, the new one or none, never half
    /// of one.
    static func rename(_ source: URL, to destination: URL) throws {
        let status = source.withUnsafeFileSystemRepresentation { from in
            destination.withUnsafeFileSystemRepresentation { to -> Int32 in
                guard let from, let to else {
                    return -1
                }
                return Foundation.rename(from, to)
            }
        }
        guard status == 0 else {
            throw Failure.disk("can't rename \(source.lastPathComponent): \(String(cString: strerror(errno)))")
        }
    }

    static func failure(_ error: Error) -> Failure {
        if let failure = error as? Failure {
            return failure
        }
        var current: NSError? = error as NSError
        while let error = current {
            if (error.domain == NSCocoaErrorDomain && error.code == NSFileWriteOutOfSpaceError) || (error.domain == NSPOSIXErrorDomain && (error.code == Int(ENOSPC) || error.code == Int(EDQUOT))) {
                return .noSpace
            }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return .disk(error.localizedDescription)
    }
}
