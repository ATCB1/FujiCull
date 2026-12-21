import CryptoKit
import Darwin
import Foundation

enum VerifiedCopyError: LocalizedError {
    case contentsDiffer
    case cannotCreate(String)

    var errorDescription: String? {
        switch self {
        case .contentsDiffer:
            return "The copy did not match the original, so it was thrown away. Try importing this photo again."
        case .cannotCreate(let folder):
            return "Could not create a file in \"\(folder)\"."
        }
    }
}

/// Copies photos so that a file only appears under its real name once it is complete and matches the original.
///
/// Data goes into a hidden temporary file first, so a pulled card, full disk, or crash can never leave a truncated
/// photo that looks finished.
enum VerifiedCopy {
    private static let temporaryPrefix = ".fujicull-copy-"
    private static let temporarySuffix = ".part"
    private static let chunkSize = 4 * 1024 * 1024

    /// Copies `source` to `destination`, which must not exist yet.
    /// - Returns: the SHA-256 of the contents, or `nil` when the volume could clone the file without copying any data.
    @discardableResult
    static func copy(_ source: URL, to destination: URL, allowsCloning: Bool = true) throws -> Data? {
        let fm = FileManager.default
        let folder = destination.deletingLastPathComponent()
        let temporary = folder.appendingPathComponent("\(temporaryPrefix)\(UUID().uuidString)\(temporarySuffix)")
        defer { try? fm.removeItem(at: temporary) }

        var digest: Data?
        if allowsCloning, clonefile(source.path, temporary.path, 0) == 0 {
            // Cards mark photos protected in camera as locked, which would stop the copy being culled later.
            chflags(temporary.path, 0)
        } else {
            digest = try stream(source, to: temporary)
            guard try sha256(of: temporary, bypassingCache: true) == digest else {
                throw VerifiedCopyError.contentsDiffer
            }
            copyDatesAndTags(from: source, to: temporary)
        }
        try fm.moveItem(at: temporary, to: destination)
        return digest
    }

    /// Deletes temporary files left in `folder` by an import that was interrupted.
    static func removeLeftovers(in folder: URL) {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        where name.hasPrefix(temporaryPrefix) && name.hasSuffix(temporarySuffix) {
            try? fm.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    static func sha256(of url: URL, bypassingCache: Bool = false) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        if bypassingCache { _ = fcntl(handle.fileDescriptor, F_NOCACHE, 1) }
        var hasher = SHA256()
        while try readChunk(from: handle, { hasher.update(data: $0) }) {}
        return Data(hasher.finalize())
    }

    private static func stream(_ source: URL, to temporary: URL) throws -> Data {
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else {
            throw VerifiedCopyError.cannotCreate(temporary.deletingLastPathComponent().lastPathComponent)
        }
        let reader = try FileHandle(forReadingFrom: source)
        defer { try? reader.close() }
        let writer = try FileHandle(forWritingTo: temporary)
        defer { try? writer.close() }
        // Keep the new file out of the memory cache so that checking it reads what is really on the disk.
        _ = fcntl(writer.fileDescriptor, F_NOCACHE, 1)

        var hasher = SHA256()
        while try readChunk(from: reader, {
            hasher.update(data: $0)
            try writer.write(contentsOf: $0)
        }) {}
        try writer.synchronize()
        return Data(hasher.finalize())
    }

    private static func readChunk(from handle: FileHandle, _ body: (Data) throws -> Void) throws -> Bool {
        try autoreleasepool {
            guard let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty else { return false }
            try body(chunk)
            return true
        }
    }

    private static func copyDatesAndTags(from source: URL, to destination: URL) {
        copyfile(source.path, destination.path, nil, copyfile_flags_t(COPYFILE_XATTR))
        guard let dates = try? source.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey]) else { return }
        var values = URLResourceValues()
        values.creationDate = dates.creationDate
        values.contentModificationDate = dates.contentModificationDate
        var target = destination
        try? target.setResourceValues(values)
    }
}

/// The photos already in one destination folder, searchable by contents and by name.
final class ImportDestinationIndex {
    private var urlsBySize: [Int: [URL]] = [:]
    private var urlsByStem: [String: [URL]] = [:]
    private var digests: [URL: Data] = [:]

    init(folder: URL) {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        )) ?? []
        for url in contents where SupportedMediaExtensions.isAllowedImageURL(url) {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            add(url, size: values.fileSize)
        }
    }

    func add(_ url: URL, size: Int?, digest: Data? = nil) {
        if let size { urlsBySize[size, default: []].append(url) }
        urlsByStem[Self.stem(of: url), default: []].append(url)
        digests[url] = digest
    }

    /// Finds a file here with exactly the same contents as `source`. Files are only read when their sizes match.
    func match(for source: URL) -> URL? {
        guard let size = try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              let candidates = urlsBySize[size],
              let wanted = try? VerifiedCopy.sha256(of: source) else { return nil }
        return candidates.first { digest(of: $0) == wanted }
    }

    func files(named stem: String) -> [URL] {
        urlsByStem[stem.lowercased()] ?? []
    }

    private func digest(of url: URL) -> Data? {
        if let known = digests[url] { return known }
        let computed = try? VerifiedCopy.sha256(of: url)
        digests[url] = computed
        return computed
    }

    private static func stem(of url: URL) -> String {
        url.deletingPathExtension().lastPathComponent.lowercased()
    }
}
