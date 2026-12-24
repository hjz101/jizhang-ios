import Foundation
import ZipArchive

public enum ArchiveError: Error, Equatable, Sendable {
    case passwordRequired
    case invalidZipPassword
    case unsafeArchivePath
    case emptyArchive
    case unsupportedEncoding
    case ioFailure(String)
}

public enum ArchiveAndEncodingHelper {
    private static let supportedExtensions: Set<String> = ["csv", "xlsx", "pdf"]
    private static let gb18030Encoding = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
    )

    public static let defaultMaxExtractedBytes: UInt64 = 200 * 1024 * 1024

    private struct ZipInspection: Sendable {
        let entryCount: UInt64
        let hasEncryptedEntry: Bool
        let declaredUncompressedBytes: UInt64
    }

    /// Safely validates ZIP central-directory entries before extracting into a private staging
    /// directory, then moves only supported bill files (`.csv`, `.xlsx`, `.pdf`) into `destinationDir`.
    public static func extractSupportedBillFiles(
        from zipURL: URL,
        password: String?,
        into destinationDir: URL,
        maxExtractedBytes: UInt64 = defaultMaxExtractedBytes
    ) throws -> [URL] {
        let inspection = try inspectZipCentralDirectory(at: zipURL)
        if inspection.entryCount == 0 {
            throw ArchiveError.emptyArchive
        }
        guard inspection.declaredUncompressedBytes <= maxExtractedBytes else {
            throw ArchiveError.ioFailure("Archive exceeds maximum allowed uncompressed size")
        }
        if inspection.hasEncryptedEntry {
            guard let password, !password.isEmpty else {
                throw ArchiveError.passwordRequired
            }
            var pwError: NSError?
            let valid = SSZipArchive.isPasswordValidForArchive(
                atPath: zipURL.path,
                password: password,
                error: &pwError
            )
            if !valid {
                if let pwError {
                    let code = SSZipArchiveErrorCode(rawValue: pwError.code)
                    if pwError.domain == SSZipArchiveErrorDomain,
                       code == .failedOpenFileInZip || code == .fileContentNotReadable {
                        throw ArchiveError.invalidZipPassword
                    }
                    throw ArchiveError.ioFailure(pwError.localizedDescription)
                }
                throw ArchiveError.invalidZipPassword
            }
        }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        } catch {
            throw ArchiveError.ioFailure(error.localizedDescription)
        }

        let stagingDir = destinationDir.appendingPathComponent(
            ".extract-\(UUID().uuidString)",
            isDirectory: true
        )
        do {
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        } catch {
            throw ArchiveError.ioFailure(error.localizedDescription)
        }
        defer {
            try? fm.removeItem(at: stagingDir)
        }

        var unzipError: NSError?
        let unzipped = SSZipArchive.unzipFile(
            atPath: zipURL.path,
            toDestination: stagingDir.path,
            preserveAttributes: false,
            overwrite: true,
            nestedZipLevel: 0,
            password: password,
            error: &unzipError,
            delegate: nil,
            progressHandler: nil,
            completionHandler: nil
        )
        if !unzipped {
            if let nsError = unzipError {
                if nsError.domain == SSZipArchiveErrorDomain {
                    let code = SSZipArchiveErrorCode(rawValue: nsError.code)
                    if code == .symlinkEscapesTargetDirectory {
                        throw ArchiveError.unsafeArchivePath
                    }
                    if inspection.hasEncryptedEntry,
                       code == .failedOpenFileInZip
                        || code == .fileContentNotReadable
                        || code == .fileInfoNotLoadable {
                        throw ArchiveError.invalidZipPassword
                    }
                }
                throw ArchiveError.ioFailure(nsError.localizedDescription)
            }
            if inspection.hasEncryptedEntry {
                throw ArchiveError.invalidZipPassword
            }
            throw ArchiveError.ioFailure("Failed to extract ZIP archive")
        }

        let canonicalStaging = stagingDir.standardizedFileURL.resolvingSymlinksInPath().path
        let stagingPrefix = canonicalStaging.hasSuffix("/") ? canonicalStaging : canonicalStaging + "/"
        guard let enumerator = fm.enumerator(
            at: stagingDir,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: []
        ) else {
            throw ArchiveError.ioFailure("Failed to enumerate extracted archive directory")
        }

        // shortcut: SSZipArchive lacks a streaming byte-cutoff callback, so forged CD sizes are caught post-extract before staging cleanup.
        var totalExtractedBytes: UInt64 = 0
        var candidates: [(relativePath: String, sourceURL: URL)] = []
        for case let itemURL as URL in enumerator {
            let values: URLResourceValues
            do {
                values = try itemURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            } catch {
                throw ArchiveError.ioFailure(error.localizedDescription)
            }
            if values.isSymbolicLink == true {
                throw ArchiveError.unsafeArchivePath
            }
            let canonicalItem = itemURL.standardizedFileURL.resolvingSymlinksInPath().path
            guard canonicalItem.hasPrefix(stagingPrefix) else {
                throw ArchiveError.unsafeArchivePath
            }
            guard values.isRegularFile == true else { continue }

            let fileBytes = UInt64(max(0, values.fileSize ?? 0))
            let (nextTotal, overflow) = totalExtractedBytes.addingReportingOverflow(fileBytes)
            guard !overflow, nextTotal <= maxExtractedBytes else {
                throw ArchiveError.ioFailure("Archive exceeds maximum allowed uncompressed size")
            }
            totalExtractedBytes = nextTotal

            let relativePath = String(canonicalItem.dropFirst(stagingPrefix.count))
            let components = relativePath.split(separator: "/")
            if components.contains("__MACOSX") || itemURL.lastPathComponent.hasPrefix("._") {
                continue
            }
            if supportedExtensions.contains(itemURL.pathExtension.lowercased()) {
                candidates.append((relativePath: relativePath, sourceURL: itemURL))
            }
        }

        guard !candidates.isEmpty else {
            throw ArchiveError.emptyArchive
        }
        candidates.sort { $0.relativePath < $1.relativePath }

        let canonicalDest = destinationDir.standardizedFileURL.resolvingSymlinksInPath().path
        let destPrefix = canonicalDest.hasSuffix("/") ? canonicalDest : canonicalDest + "/"
        var movedURLs: [URL] = []
        do {
            for candidate in candidates {
                let targetURL = destinationDir.appendingPathComponent(candidate.relativePath)
                let canonicalTarget = targetURL.standardizedFileURL.resolvingSymlinksInPath().path
                guard canonicalTarget.hasPrefix(destPrefix) else {
                    throw ArchiveError.unsafeArchivePath
                }
                try fm.createDirectory(
                    at: targetURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                if fm.fileExists(atPath: targetURL.path) {
                    try fm.removeItem(at: targetURL)
                }
                try fm.moveItem(at: candidate.sourceURL, to: targetURL)
                movedURLs.append(targetURL)
            }
        } catch let error as ArchiveError {
            for url in movedURLs { try? fm.removeItem(at: url) }
            throw error
        } catch {
            for url in movedURLs { try? fm.removeItem(at: url) }
            throw ArchiveError.ioFailure(error.localizedDescription)
        }

        return movedURLs
    }

    /// Decodes CSV/text bytes supporting UTF-8 BOM, UTF-16 BOM, strict UTF-8, and GB18030/GBK.
    public static func decodeText(from data: Data) throws -> (text: String, encodingName: String) {
        guard !data.isEmpty else {
            throw ArchiveError.unsupportedEncoding
        }

        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            let body = data.dropFirst(3)
            guard !body.contains(0), let text = String(data: body, encoding: .utf8) else {
                throw ArchiveError.unsupportedEncoding
            }
            return (text, "UTF-8-BOM")
        }

        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            guard data.count % 2 == 0, let text = String(data: data, encoding: .utf16) else {
                throw ArchiveError.unsupportedEncoding
            }
            let stripped = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
            return (stripped, "UTF-16")
        }

        guard !data.contains(0) else {
            throw ArchiveError.unsupportedEncoding
        }

        if let text = String(data: data, encoding: .utf8) {
            return (text, "UTF-8")
        }

        if let text = String(data: data, encoding: gb18030Encoding) {
            return (text, "GB18030")
        }

        throw ArchiveError.unsupportedEncoding
    }

    // MARK: - ZIP Central Directory Inspection

    private static func inspectZipCentralDirectory(at zipURL: URL) throws -> ZipInspection {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: zipURL)
        } catch {
            throw ArchiveError.ioFailure(error.localizedDescription)
        }
        defer { try? handle.close() }

        let fileSize: UInt64
        do {
            fileSize = try handle.seekToEnd()
        } catch {
            throw ArchiveError.ioFailure(error.localizedDescription)
        }
        guard fileSize >= 22 else {
            throw ArchiveError.ioFailure("ZIP archive is truncated or invalid")
        }

        let tailSize = min(fileSize, UInt64(65_557))
        let tailOffset = fileSize - tailSize
        let tailData = try readBytes(from: handle, at: tailOffset, count: Int(tailSize))

        guard let eocdRelativeOffset = findEndOfCentralDirectory(in: tailData) else {
            throw ArchiveError.ioFailure("ZIP end-of-central-directory record not found")
        }

        let eocdAbsoluteOffset = tailOffset + UInt64(eocdRelativeOffset)
        var totalEntries = UInt64(tailData.readUInt16LE(at: eocdRelativeOffset + 10))
        var cdSize = UInt64(tailData.readUInt32LE(at: eocdRelativeOffset + 12))
        var cdOffset = UInt64(tailData.readUInt32LE(at: eocdRelativeOffset + 16))

        if totalEntries == UInt64(UInt16.max)
            || cdSize == UInt64(UInt32.max)
            || cdOffset == UInt64(UInt32.max) {
            guard eocdAbsoluteOffset >= 20 else {
                throw ArchiveError.ioFailure("Invalid ZIP64 locator offset")
            }
            let locator = try readBytes(from: handle, at: eocdAbsoluteOffset - 20, count: 20)
            guard locator.readUInt32LE(at: 0) == 0x0706_4B50 else {
                throw ArchiveError.ioFailure("Missing ZIP64 end-of-central-directory locator")
            }
            let zip64EOCDOffset = locator.readUInt64LE(at: 8)
            guard zip64EOCDOffset <= fileSize, fileSize - zip64EOCDOffset >= 56 else {
                throw ArchiveError.ioFailure("Invalid ZIP64 end-of-central-directory offset")
            }
            let zip64EOCD = try readBytes(from: handle, at: zip64EOCDOffset, count: 56)
            guard zip64EOCD.readUInt32LE(at: 0) == 0x0606_4B50 else {
                throw ArchiveError.ioFailure("Invalid ZIP64 end-of-central-directory signature")
            }
            totalEntries = zip64EOCD.readUInt64LE(at: 32)
            cdSize = zip64EOCD.readUInt64LE(at: 40)
            cdOffset = zip64EOCD.readUInt64LE(at: 48)
        }

        if totalEntries == 0 {
            return ZipInspection(entryCount: 0, hasEncryptedEntry: false, declaredUncompressedBytes: 0)
        }
        guard cdOffset <= eocdAbsoluteOffset,
              cdSize <= eocdAbsoluteOffset - cdOffset,
              let cdByteCount = Int(exactly: cdSize) else {
            throw ArchiveError.ioFailure("ZIP central directory bounds are invalid")
        }

        let cdData = try readBytes(from: handle, at: cdOffset, count: cdByteCount)
        var cursor = 0
        var hasEncryptedEntry = false
        var declaredUncompressedBytes: UInt64 = 0

        for _ in 0..<totalEntries {
            guard cdData.count - cursor >= 46 else {
                throw ArchiveError.ioFailure("Truncated ZIP central directory header")
            }
            guard cdData.readUInt32LE(at: cursor) == 0x0201_4B50 else {
                throw ArchiveError.ioFailure("Invalid ZIP central directory header signature")
            }

            let flags = cdData.readUInt16LE(at: cursor + 8)
            let rawUncompressedSize = cdData.readUInt32LE(at: cursor + 24)
            let nameLen = Int(cdData.readUInt16LE(at: cursor + 28))
            let extraLen = Int(cdData.readUInt16LE(at: cursor + 30))
            let commentLen = Int(cdData.readUInt16LE(at: cursor + 32))
            let externalAttrs = cdData.readUInt32LE(at: cursor + 38)

            let recordLen = 46 + nameLen + extraLen + commentLen
            guard cdData.count - cursor >= recordLen else {
                throw ArchiveError.ioFailure("Truncated ZIP central directory entry")
            }

            // Unix S_IFLNK (0o120000) in upper 16 bits of external file attributes.
            if ((externalAttrs >> 16) & 0xF000) == 0xA000 {
                throw ArchiveError.unsafeArchivePath
            }

            let nameStart = cursor + 46
            let nameBytes = cdData.subdata(in: nameStart..<(nameStart + nameLen))
            if nameBytes.contains(0) {
                throw ArchiveError.unsafeArchivePath
            }

            let entryName = try decodeEntryName(nameBytes, isUTF8FlagSet: (flags & 0x0800) != 0)
            guard isSafeArchiveEntryPath(entryName) else {
                throw ArchiveError.unsafeArchivePath
            }

            let extraStart = nameStart + nameLen
            let entryUncompressedSize = resolveUncompressedSize(
                rawSize: rawUncompressedSize,
                extraField: cdData,
                extraRange: extraStart..<(extraStart + extraLen)
            )
            let (nextDeclared, overflow) = declaredUncompressedBytes.addingReportingOverflow(entryUncompressedSize)
            guard !overflow else {
                throw ArchiveError.ioFailure("Archive exceeds maximum allowed uncompressed size")
            }
            declaredUncompressedBytes = nextDeclared

            if !entryName.hasSuffix("/"), (flags & 0x0001) != 0 {
                hasEncryptedEntry = true
            }

            cursor += recordLen
        }

        return ZipInspection(
            entryCount: totalEntries,
            hasEncryptedEntry: hasEncryptedEntry,
            declaredUncompressedBytes: declaredUncompressedBytes
        )
    }

    private static func resolveUncompressedSize(
        rawSize: UInt32,
        extraField: Data,
        extraRange: Range<Int>
    ) -> UInt64 {
        guard rawSize == UInt32.max else { return UInt64(rawSize) }
        var extraCursor = extraRange.lowerBound
        while extraRange.upperBound - extraCursor >= 4 {
            let headerID = extraField.readUInt16LE(at: extraCursor)
            let dataSize = Int(extraField.readUInt16LE(at: extraCursor + 2))
            let payloadStart = extraCursor + 4
            guard extraRange.upperBound - payloadStart >= dataSize else { break }
            if headerID == 0x0001, dataSize >= 8 {
                return extraField.readUInt64LE(at: payloadStart)
            }
            extraCursor = payloadStart + dataSize
        }
        return UInt64(rawSize)
    }

    private static func findEndOfCentralDirectory(in tailData: Data) -> Int? {
        guard tailData.count >= 22 else { return nil }
        for offset in stride(from: tailData.count - 22, through: 0, by: -1) {
            if tailData.readUInt32LE(at: offset) == 0x0605_4B50 {
                let commentLength = Int(tailData.readUInt16LE(at: offset + 20))
                if offset + 22 + commentLength == tailData.count {
                    return offset
                }
            }
        }
        return nil
    }

    private static func decodeEntryName(_ bytes: Data, isUTF8FlagSet: Bool) throws -> String {
        if isUTF8FlagSet {
            guard let name = String(data: bytes, encoding: .utf8) else {
                throw ArchiveError.unsafeArchivePath
            }
            return name
        }
        if let name = String(data: bytes, encoding: .utf8) {
            return name
        }
        if let name = String(data: bytes, encoding: gb18030Encoding) {
            return name
        }
        if let name = String(data: bytes, encoding: .isoLatin1) {
            return name
        }
        throw ArchiveError.unsafeArchivePath
    }

    private static func isSafeArchiveEntryPath(_ path: String) -> Bool {
        guard !path.isEmpty,
              !path.hasPrefix("/"),
              !path.hasPrefix("\\"),
              !path.contains("\\"),
              !path.contains("\0") else {
            return false
        }
        let chars = Array(path)
        if chars.count >= 2, chars[0].isASCII, chars[0].isLetter, chars[1] == ":" {
            return false
        }
        return !path.split(separator: "/", omittingEmptySubsequences: true).contains("..")
    }

    private static func readBytes(from handle: FileHandle, at offset: UInt64, count: Int) throws -> Data {
        do {
            try handle.seek(toOffset: offset)
            let data = try handle.read(upToCount: count) ?? Data()
            guard data.count == count else {
                throw ArchiveError.ioFailure("Unexpected end of ZIP archive")
            }
            return data
        } catch let error as ArchiveError {
            throw error
        } catch {
            throw ArchiveError.ioFailure(error.localizedDescription)
        }
    }
}

private extension Data {
    func readUInt16LE(at offset: Int) -> UInt16 {
        let b0 = UInt16(self[startIndex + offset])
        let b1 = UInt16(self[startIndex + offset + 1]) << 8
        return b0 | b1
    }

    func readUInt32LE(at offset: Int) -> UInt32 {
        var value: UInt32 = 0
        for i in 0..<4 {
            value |= UInt32(self[startIndex + offset + i]) << (UInt32(i) * 8)
        }
        return value
    }

    func readUInt64LE(at offset: Int) -> UInt64 {
        var value: UInt64 = 0
        for i in 0..<8 {
            value |= UInt64(self[startIndex + offset + i]) << (UInt64(i) * 8)
        }
        return value
    }
}
