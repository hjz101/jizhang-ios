import Foundation
import UniformTypeIdentifiers

extension Notification.Name {
    static let jiZhangStagedImportReceived = Notification.Name("jizhang.app.stagedBillImportReceived")
}

enum StagedBillImportError: LocalizedError, Sendable {
    case emptyFile
    case invalidStagingLocation

    var errorDescription: String? {
        switch self {
        case .emptyFile:
            "收到的账单文件为空，无法导入。"
        case .invalidStagingLocation:
            "无法安全暂存账单文件，请重试。"
        }
    }
}

enum StagedBillImportStore: Sendable {
    static let pendingStagedImportPathKey = "jizhang.app.pendingStagedImportPath"

    private static let supportedExtensions: Set<String> = ["zip", "csv", "pdf", "xlsx"]
    private static let xlsxType = UTType("org.openxmlformats.spreadsheetml.sheet")
        ?? UTType(filenameExtension: "xlsx")
    private static let maxStemCharacterCount = 64

    static func rootDirectory(fileManager: FileManager = .default) throws -> URL {
        let appSupportURL = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        var rootURL = appSupportURL
            .appendingPathComponent("JiZhang", isDirectory: true)
            .appendingPathComponent("StagedImports", isDirectory: true)
        try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? rootURL.setResourceValues(resourceValues)
        return rootURL
    }

    static func stage(
        data: Data,
        suggestedFilename: String?,
        contentType: UTType? = nil,
        fileManager: FileManager = .default
    ) throws -> URL {
        guard !data.isEmpty else {
            throw StagedBillImportError.emptyFile
        }

        pruneExpired(olderThanHours: 24, fileManager: fileManager)

        let rootURL = try rootDirectory(fileManager: fileManager)
        let sanitizedName = sanitizeFilename(suggestedFilename, contentType: contentType)
        let itemDir = rootURL.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: itemDir, withIntermediateDirectories: true)

        let destinationURL = itemDir.appendingPathComponent(sanitizedName, isDirectory: false)
        guard isContained(destinationURL, inside: itemDir) else {
            try? fileManager.removeItem(at: itemDir)
            throw StagedBillImportError.invalidStagingLocation
        }

        do {
            try data.write(to: destinationURL, options: [.atomic])
            return destinationURL
        } catch {
            try? fileManager.removeItem(at: itemDir)
            throw error
        }
    }

    static func sanitizeFilename(_ suggestedFilename: String?, contentType: UTType? = nil) -> String {
        let fallbackExtension = inferredExtension(from: contentType) ?? "csv"

        let raw = (suggestedFilename ?? "")
            .unicodeScalars
            .filter { $0.value != 0 && !CharacterSet.controlCharacters.contains($0) }
            .map(String.init)
            .joined()

        let normalizedSeparators = raw
            .replacingOccurrences(of: "\\", with: "/")
            .replacingOccurrences(of: ":", with: "_")

        let lastComponent = normalizedSeparators
            .split(separator: "/", omittingEmptySubsequences: true)
            .last
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let isTraversalOrEmpty = lastComponent.isEmpty
            || lastComponent == "."
            || lastComponent == ".."
            || lastComponent.contains("..")

        guard !isTraversalOrEmpty else {
            return "bill.\(fallbackExtension)"
        }

        let trimmedLeadingDots = String(lastComponent.drop(while: { $0 == "." }))
        guard !trimmedLeadingDots.isEmpty else {
            return "bill.\(fallbackExtension)"
        }

        let rawExtension = (trimmedLeadingDots as NSString).pathExtension.lowercased()
        let rawStem = (trimmedLeadingDots as NSString)
            .deletingPathExtension
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let safeExtension: String
        if supportedExtensions.contains(rawExtension) {
            safeExtension = rawExtension
        } else if let inferred = inferredExtension(from: contentType) {
            safeExtension = inferred
        } else if isASCIIAlphanumericExtension(rawExtension) {
            safeExtension = rawExtension
        } else {
            safeExtension = fallbackExtension
        }

        let safeStemBase: String
        if rawStem.isEmpty || rawStem == "." || rawStem == ".." || rawStem.contains("..") {
            safeStemBase = "bill"
        } else {
            safeStemBase = String(rawStem.prefix(maxStemCharacterCount))
        }

        return "\(safeStemBase).\(safeExtension)"
    }

    static func pruneExpired(
        olderThanHours: Int = 24,
        fileManager: FileManager = .default,
        userDefaults: UserDefaults = .standard
    ) {
        guard let rootURL = try? rootDirectory(fileManager: fileManager) else { return }
        let cutoff = Date().addingTimeInterval(-TimeInterval(max(0, olderThanHours)) * 3600)
        let resourceKeys: Set<URLResourceKey> = [.contentModificationDateKey, .creationDateKey]

        guard let children = try? fileManager.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: Array(resourceKeys),
            options: []
        ) else {
            return
        }

        let pendingCanonicalPath = userDefaults.string(forKey: pendingStagedImportPathKey)
            .map { URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath().path }

        for child in children {
            let values = try? child.resourceValues(forKeys: resourceKeys)
            let timestamp = values?.contentModificationDate ?? values?.creationDate ?? .distantPast
            guard timestamp < cutoff else { continue }

            let childPrefix = canonicalDirectoryPrefix(for: child)
            if let pendingCanonicalPath, pendingCanonicalPath.hasPrefix(childPrefix) {
                userDefaults.removeObject(forKey: pendingStagedImportPathKey)
            }
            try? fileManager.removeItem(at: child)
        }
    }

    static func removeStagedItem(
        at url: URL,
        fileManager: FileManager = .default,
        userDefaults: UserDefaults = .standard
    ) {
        guard let rootURL = try? rootDirectory(fileManager: fileManager),
              let itemDirectory = stagedItemDirectory(containing: url, rootURL: rootURL) else {
            return
        }

        let itemPrefix = canonicalDirectoryPrefix(for: itemDirectory)
        if let storedPath = userDefaults.string(forKey: pendingStagedImportPathKey) {
            let canonicalStored = URL(fileURLWithPath: storedPath).standardizedFileURL.resolvingSymlinksInPath().path
            if canonicalStored.hasPrefix(itemPrefix) {
                userDefaults.removeObject(forKey: pendingStagedImportPathKey)
            }
        }
        try? fileManager.removeItem(at: itemDirectory)
    }

    static func savePendingURL(_ url: URL, userDefaults: UserDefaults = .standard) {
        userDefaults.set(url.path, forKey: pendingStagedImportPathKey)
    }

    static func loadPendingURL(
        fileManager: FileManager = .default,
        userDefaults: UserDefaults = .standard
    ) -> URL? {
        guard let path = userDefaults.string(forKey: pendingStagedImportPathKey), !path.isEmpty else {
            return nil
        }
        let candidateURL = URL(fileURLWithPath: path)
        guard let rootURL = try? rootDirectory(fileManager: fileManager),
              stagedItemDirectory(containing: candidateURL, rootURL: rootURL) != nil,
              fileManager.fileExists(atPath: candidateURL.path) else {
            userDefaults.removeObject(forKey: pendingStagedImportPathKey)
            return nil
        }
        return candidateURL
    }

    static func clearPendingURL(matching url: URL? = nil, userDefaults: UserDefaults = .standard) {
        guard let url else {
            userDefaults.removeObject(forKey: pendingStagedImportPathKey)
            return
        }
        guard let storedPath = userDefaults.string(forKey: pendingStagedImportPathKey) else { return }
        let storedCanonical = URL(fileURLWithPath: storedPath).standardizedFileURL.resolvingSymlinksInPath().path
        let targetCanonical = url.standardizedFileURL.resolvingSymlinksInPath().path
        if storedCanonical == targetCanonical {
            userDefaults.removeObject(forKey: pendingStagedImportPathKey)
        }
    }

    static func bundledSignedShortcuts() -> [URL] {
        let nested = Bundle.main.urls(forResourcesWithExtension: "shortcut", subdirectory: "Shortcuts") ?? []
        let topLevel = Bundle.main.urls(forResourcesWithExtension: "shortcut", subdirectory: nil) ?? []

        var seen = Set<String>()
        var result: [URL] = []
        for url in nested + topLevel {
            let key = url.standardizedFileURL.path
            if seen.insert(key).inserted {
                result.append(url)
            }
        }
        return result.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func inferredExtension(from contentType: UTType?) -> String? {
        guard let contentType else { return nil }
        if contentType.conforms(to: .zip) { return "zip" }
        if contentType.conforms(to: .commaSeparatedText) { return "csv" }
        if contentType.conforms(to: .pdf) { return "pdf" }
        if let xlsxType, contentType.conforms(to: xlsxType) { return "xlsx" }
        if contentType.conforms(to: .spreadsheet) { return "xlsx" }
        if let preferred = contentType.preferredFilenameExtension?.lowercased(),
           supportedExtensions.contains(preferred) {
            return preferred
        }
        return nil
    }

    private static func isASCIIAlphanumericExtension(_ ext: String) -> Bool {
        guard (1...8).contains(ext.count) else { return false }
        return ext.unicodeScalars.allSatisfy { scalar in
            (48...57).contains(scalar.value) || (97...122).contains(scalar.value)
        }
    }

    private static func stagedItemDirectory(containing url: URL, rootURL: URL) -> URL? {
        let rootPrefix = canonicalDirectoryPrefix(for: rootURL)
        let candidateCanonical = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard candidateCanonical.hasPrefix(rootPrefix) else { return nil }

        let relativePath = String(candidateCanonical.dropFirst(rootPrefix.count))
        guard let firstComponent = relativePath.split(separator: "/", omittingEmptySubsequences: true).first,
              let uuid = UUID(uuidString: String(firstComponent)) else {
            return nil
        }
        return rootURL.appendingPathComponent(uuid.uuidString, isDirectory: true)
    }

    private static func canonicalDirectoryPrefix(for url: URL) -> String {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        return path.hasSuffix("/") ? path : path + "/"
    }

    private static func isContained(_ candidate: URL, inside directory: URL) -> Bool {
        let dirPrefix = canonicalDirectoryPrefix(for: directory)
        let candidatePath = candidate.standardizedFileURL.resolvingSymlinksInPath().path
        return candidatePath.hasPrefix(dirPrefix)
    }
}
