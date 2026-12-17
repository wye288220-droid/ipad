import Foundation

public enum ZipArchiveError: LocalizedError, Equatable, Sendable {
    case ioFailed(String)
    case invalidArchive(String)
    case corruptedEntry(name: String, expectedCRC: UInt32, actualCRC: UInt32)
    case unsupportedCompression(method: UInt16, name: String)
    case unsafePath(String)

    public var errorDescription: String? {
        switch self {
        case .ioFailed(let detail):
            return "ZIP 文件读写失败：\(detail)"
        case .invalidArchive(let detail):
            return "ZIP 归档格式无效或已损坏：\(detail)"
        case .corruptedEntry(let name, let expectedCRC, let actualCRC):
            return String(format: "ZIP 条目校验失败（%@：期望 CRC 0x%08X，实际 0x%08X），已放弃导入以保护本地数据", name, expectedCRC, actualCRC)
        case .unsupportedCompression(let method, let name):
            return "暂不支持的 ZIP 压缩方式（method=\(method)，条目=\(name)）"
        case .unsafePath(let path):
            return "ZIP 包含非法路径，已拒绝解压：\(path)"
        }
    }
}

public struct StreamingZipSourceEntry: Sendable {
    public let name: String
    public let fileURL: URL?
    public let inMemoryData: Data?

    public init(name: String, fileURL: URL) {
        self.name = name
        self.fileURL = fileURL
        self.inMemoryData = nil
    }

    public init(name: String, data: Data) {
        self.name = name
        self.fileURL = nil
        self.inMemoryData = data
    }
}

/// 基于 FileHandle 的磁盘分块流式 Store-only ZIP 打包器（写临时文件后原子替换，峰值内存恒定 ~128KB）
public enum StreamingZipWriter {
    public static let defaultChunkSize = 128 * 1024

    public static func writeArchive(
        to destinationURL: URL,
        entries: [StreamingZipSourceEntry],
        chunkSize: Int = defaultChunkSize,
        date: Date = Date()
    ) throws {
        let fm = FileManager.default
        let resolvedChunk = max(16 * 1024, chunkSize)
        let parentDir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

        let tempURL = fm.temporaryDirectory.appendingPathComponent("exampad_zip_\(UUID().uuidString).tmp")
        _ = fm.createFile(atPath: tempURL.path, contents: nil)
        defer {
            if fm.fileExists(atPath: tempURL.path) {
                try? fm.removeItem(at: tempURL)
            }
        }

        let outHandle: FileHandle
        do {
            outHandle = try FileHandle(forWritingTo: tempURL)
        } catch {
            throw ZipArchiveError.ioFailed(error.localizedDescription)
        }

        let (dosTime, dosDate) = ZipWriter.dosTimeDate(date)
        var centralData = Data()
        var currentOffset: UInt64 = 0
        var writtenCount = 0

        do {
            for entry in entries {
                let cleanName = try sanitizeArchiveName(entry.name)
                let nameData = Data(cleanName.utf8)
                guard nameData.count <= Int(UInt16.max) else {
                    throw ZipArchiveError.invalidArchive("文件名过长：\(cleanName)")
                }

                let crc: UInt32
                let byteSize: UInt64

                if let fileURL = entry.fileURL {
                    let digest = try measureFileCRCAndSize(fileURL: fileURL, chunkSize: resolvedChunk)
                    crc = digest.crc
                    byteSize = digest.size
                } else {
                    let data = entry.inMemoryData ?? Data()
                    crc = ZipWriter.crc32(data)
                    byteSize = UInt64(data.count)
                }

                guard byteSize <= UInt64(UInt32.max), currentOffset <= UInt64(UInt32.max) else {
                    throw ZipArchiveError.invalidArchive("条目超过 4GB 标准 ZIP 上限：\(cleanName)")
                }

                let size32 = UInt32(byteSize)
                let offset32 = UInt32(currentOffset)
                let nameLen16 = UInt16(nameData.count)

                var lfh = Data()
                lfh.appendLE32(0x0403_4B50)
                lfh.appendLE16(20)
                lfh.appendLE16(0x0800) // UTF-8 filename flag
                lfh.appendLE16(0)      // Store only
                lfh.appendLE16(dosTime)
                lfh.appendLE16(dosDate)
                lfh.appendLE32(crc)
                lfh.appendLE32(size32)
                lfh.appendLE32(size32)
                lfh.appendLE16(nameLen16)
                lfh.appendLE16(0)
                lfh.append(nameData)
                try outHandle.write(contentsOf: lfh)

                if let fileURL = entry.fileURL {
                    let inHandle = try FileHandle(forReadingFrom: fileURL)
                    defer { try? inHandle.close() }
                    var shouldBreak = false
                    while !shouldBreak {
                        try autoreleasepool {
                            let chunk = try inHandle.read(upToCount: resolvedChunk) ?? Data()
                            if chunk.isEmpty {
                                shouldBreak = true
                                return
                            }
                            try outHandle.write(contentsOf: chunk)
                        }
                    }
                } else if let mem = entry.inMemoryData, !mem.isEmpty {
                    try outHandle.write(contentsOf: mem)
                }

                var cdh = Data()
                cdh.appendLE32(0x0201_4B50)
                cdh.appendLE16(20)
                cdh.appendLE16(20)
                cdh.appendLE16(0x0800)
                cdh.appendLE16(0)
                cdh.appendLE16(dosTime)
                cdh.appendLE16(dosDate)
                cdh.appendLE32(crc)
                cdh.appendLE32(size32)
                cdh.appendLE32(size32)
                cdh.appendLE16(nameLen16)
                cdh.appendLE16(0)
                cdh.appendLE16(0)
                cdh.appendLE16(0)
                cdh.appendLE16(0)
                cdh.appendLE32(0)
                cdh.appendLE32(offset32)
                cdh.append(nameData)
                centralData.append(cdh)

                currentOffset += UInt64(lfh.count) + byteSize
                writtenCount += 1
            }

            guard currentOffset <= UInt64(UInt32.max),
                  centralData.count <= Int(UInt32.max),
                  writtenCount <= Int(UInt16.max) else {
                throw ZipArchiveError.invalidArchive("归档总偏移或条目数超出标准 32 位 ZIP 范围")
            }

            let centralOffset32 = UInt32(currentOffset)
            let centralSize32 = UInt32(centralData.count)
            let count16 = UInt16(writtenCount)

            var eocd = Data()
            eocd.appendLE32(0x0605_4B50)
            eocd.appendLE16(0)
            eocd.appendLE16(0)
            eocd.appendLE16(count16)
            eocd.appendLE16(count16)
            eocd.appendLE32(centralSize32)
            eocd.appendLE32(centralOffset32)
            eocd.appendLE16(0)

            if !centralData.isEmpty {
                try outHandle.write(contentsOf: centralData)
            }
            try outHandle.write(contentsOf: eocd)
            try outHandle.synchronize()
            try outHandle.close()

            if fm.fileExists(atPath: destinationURL.path) {
                _ = try fm.replaceItemAt(destinationURL, withItemAt: tempURL)
            } else {
                try fm.moveItem(at: tempURL, to: destinationURL)
            }
        } catch let zipErr as ZipArchiveError {
            try? outHandle.close()
            throw zipErr
        } catch {
            try? outHandle.close()
            throw ZipArchiveError.ioFailed(error.localizedDescription)
        }
    }

    private static func measureFileCRCAndSize(fileURL: URL, chunkSize: Int) throws -> (crc: UInt32, size: UInt64) {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var crcSeed: UInt32 = 0xFFFF_FFFF
        var totalSize: UInt64 = 0
        var shouldBreak = false
        while !shouldBreak {
            try autoreleasepool {
                let chunk = try handle.read(upToCount: chunkSize) ?? Data()
                if chunk.isEmpty {
                    shouldBreak = true
                    return
                }
                crcSeed = ZipWriter.crc32Update(crcSeed, chunk: chunk)
                totalSize += UInt64(chunk.count)
            }
        }
        return (ZipWriter.crc32Finalize(crcSeed), totalSize)
    }

    private static func sanitizeArchiveName(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let parts = trimmed.split(separator: "/").map(String.init)
        guard !parts.isEmpty, !parts.contains(".."), !parts.contains(".") else {
            throw ZipArchiveError.unsafePath(raw)
        }
        return parts.joined(separator: "/")
    }
}

/// 基于 FileHandle 的磁盘流式 Store-only ZipReader（先流式解压到临时目录并逐项验证 CRC32 与字节数，任意异常不落库）
public enum StreamingZipReader {
    public static let defaultChunkSize = 128 * 1024

    public struct ExtractedEntry: Equatable, Sendable {
        public let relativePath: String
        public let fileURL: URL
        public let byteCount: Int
        public let crc32: UInt32
    }

    private struct CentralRecord {
        let name: String
        let compressionMethod: UInt16
        let crc32: UInt32
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let localHeaderOffset: UInt64
    }

    public static func extractArchive(
        from archiveURL: URL,
        to destinationDirectoryURL: URL,
        chunkSize: Int = defaultChunkSize
    ) throws -> [ExtractedEntry] {
        let fm = FileManager.default
        let resolvedChunk = max(16 * 1024, chunkSize)

        let attrs: [FileAttributeKey: Any]
        do {
            attrs = try fm.attributesOfItem(atPath: archiveURL.path)
        } catch {
            throw ZipArchiveError.ioFailed(error.localizedDescription)
        }
        let fileSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        guard fileSize >= 22 else {
            throw ZipArchiveError.invalidArchive("文件过小或已截断")
        }

        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: archiveURL)
        } catch {
            throw ZipArchiveError.ioFailed(error.localizedDescription)
        }
        defer { try? handle.close() }

        let tailSize = min(fileSize, UInt64(65_557))
        let tailOffset = fileSize - tailSize
        try handle.seek(toOffset: tailOffset)
        let tailData = try handle.read(upToCount: Int(tailSize)) ?? Data()

        guard let eocdOffsetInTail = locateEOCD(in: tailData) else {
            throw ZipArchiveError.invalidArchive("缺少 ZIP 中央目录结束标记 (EOCD)")
        }

        let entryCount = Int(tailData.readLE16(at: eocdOffsetInTail + 10))
        let cdSize = UInt64(tailData.readLE32(at: eocdOffsetInTail + 12))
        let cdOffset = UInt64(tailData.readLE32(at: eocdOffsetInTail + 16))

        guard cdOffset + cdSize <= fileSize else {
            throw ZipArchiveError.invalidArchive("中央目录越界或文件已被截断")
        }

        try handle.seek(toOffset: cdOffset)
        let cdData = try handle.read(upToCount: Int(cdSize)) ?? Data()
        guard UInt64(cdData.count) == cdSize else {
            throw ZipArchiveError.invalidArchive("无法完整读取中央目录")
        }

        var records: [CentralRecord] = []
        var cursor = 0
        for _ in 0..<entryCount {
            guard cursor + 46 <= cdData.count else {
                throw ZipArchiveError.invalidArchive("中央目录条目损坏")
            }
            let sig = cdData.readLE32(at: cursor)
            guard sig == 0x0201_4B50 else {
                throw ZipArchiveError.invalidArchive("无效的中央目录头签名")
            }
            let method = cdData.readLE16(at: cursor + 10)
            let crc = cdData.readLE32(at: cursor + 16)
            let compSize = UInt64(cdData.readLE32(at: cursor + 20))
            let uncompSize = UInt64(cdData.readLE32(at: cursor + 24))
            let nameLen = Int(cdData.readLE16(at: cursor + 28))
            let extraLen = Int(cdData.readLE16(at: cursor + 30))
            let commentLen = Int(cdData.readLE16(at: cursor + 32))
            let lfhOffset = UInt64(cdData.readLE32(at: cursor + 42))

            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLen
            let nextRecord = nameEnd + extraLen + commentLen
            guard nextRecord <= cdData.count else {
                throw ZipArchiveError.invalidArchive("中央目录变长字段越界")
            }
            let nameData = cdData.subdata(in: nameStart..<nameEnd)
            let name = String(data: nameData, encoding: .utf8) ?? String(decoding: nameData, as: UTF8.self)
            records.append(CentralRecord(
                name: name,
                compressionMethod: method,
                crc32: crc,
                compressedSize: compSize,
                uncompressedSize: uncompSize,
                localHeaderOffset: lfhOffset
            ))
            cursor = nextRecord
        }

        try fm.createDirectory(at: destinationDirectoryURL, withIntermediateDirectories: true)
        var extracted: [ExtractedEntry] = []

        for rec in records {
            if rec.name.hasSuffix("/") { continue }
            let cleanRel = try validatedRelativePath(rec.name)
            guard rec.compressionMethod == 0 else {
                throw ZipArchiveError.unsupportedCompression(method: rec.compressionMethod, name: rec.name)
            }
            guard rec.compressedSize == rec.uncompressedSize else {
                throw ZipArchiveError.invalidArchive("Store 条目大小不一致：\(rec.name)")
            }
            guard rec.localHeaderOffset + 30 <= fileSize else {
                throw ZipArchiveError.invalidArchive("本地文件头越界：\(rec.name)")
            }

            try handle.seek(toOffset: rec.localHeaderOffset)
            let lfhFixed = try handle.read(upToCount: 30) ?? Data()
            guard lfhFixed.count == 30, lfhFixed.readLE32(at: 0) == 0x0403_4B50 else {
                throw ZipArchiveError.invalidArchive("无效的本地文件头：\(rec.name)")
            }
            let lfhNameLen = UInt64(lfhFixed.readLE16(at: 26))
            let lfhExtraLen = UInt64(lfhFixed.readLE16(at: 28))
            let dataStart = rec.localHeaderOffset + 30 + lfhNameLen + lfhExtraLen
            let dataEnd = dataStart + rec.uncompressedSize
            guard dataEnd <= cdOffset else {
                throw ZipArchiveError.invalidArchive("条目内容越界：\(rec.name)")
            }

            let targetURL = destinationDirectoryURL.appendingPathComponent(cleanRel, isDirectory: false)
            try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            _ = fm.createFile(atPath: targetURL.path, contents: nil)
            let outHandle = try FileHandle(forWritingTo: targetURL)
            defer { try? outHandle.close() }

            try handle.seek(toOffset: dataStart)
            var remaining = rec.uncompressedSize
            var crcSeed: UInt32 = 0xFFFF_FFFF
            var totalWritten: UInt64 = 0

            while remaining > 0 {
                try autoreleasepool {
                    let toRead = Int(min(UInt64(resolvedChunk), remaining))
                    let chunk = try handle.read(upToCount: toRead) ?? Data()
                    if chunk.isEmpty {
                        throw ZipArchiveError.invalidArchive("条目流被意外截断：\(rec.name)")
                    }
                    try outHandle.write(contentsOf: chunk)
                    crcSeed = ZipWriter.crc32Update(crcSeed, chunk: chunk)
                    remaining -= UInt64(chunk.count)
                    totalWritten += UInt64(chunk.count)
                }
            }
            try outHandle.synchronize()

            guard totalWritten == rec.uncompressedSize else {
                throw ZipArchiveError.invalidArchive("条目字节数不足：\(rec.name)")
            }
            let actualCRC = ZipWriter.crc32Finalize(crcSeed)
            guard actualCRC == rec.crc32 else {
                throw ZipArchiveError.corruptedEntry(name: rec.name, expectedCRC: rec.crc32, actualCRC: actualCRC)
            }
            extracted.append(ExtractedEntry(
                relativePath: cleanRel,
                fileURL: targetURL,
                byteCount: Int(totalWritten),
                crc32: actualCRC
            ))
        }

        return extracted
    }

    private static func locateEOCD(in tail: Data) -> Int? {
        guard tail.count >= 22 else { return nil }
        let maxStart = tail.count - 22
        var i = maxStart
        while i >= 0 {
            if tail[i] == 0x50 && tail[i + 1] == 0x4B && tail[i + 2] == 0x05 && tail[i + 3] == 0x06 {
                let commentLen = Int(tail.readLE16(at: i + 20))
                if i + 22 + commentLen == tail.count {
                    return i
                }
            }
            i -= 1
        }
        return nil
    }

    private static func validatedRelativePath(_ raw: String) throws -> String {
        if raw.hasPrefix("/") || raw.contains("\\") || raw.contains("\0") {
            throw ZipArchiveError.unsafePath(raw)
        }
        let comps = raw.split(separator: "/").map(String.init)
        guard !comps.isEmpty, !comps.contains(".."), !comps.contains(".") else {
            throw ZipArchiveError.unsafePath(raw)
        }
        return comps.joined(separator: "/")
    }
}

private extension Data {
    mutating func appendLE16(_ value: UInt16) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendLE32(_ value: UInt32) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    func readLE16(at offset: Int) -> UInt16 {
        UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }

    func readLE32(at offset: Int) -> UInt32 {
        UInt32(self[offset])
            | (UInt32(self[offset + 1]) << 8)
            | (UInt32(self[offset + 2]) << 16)
            | (UInt32(self[offset + 3]) << 24)
    }
}
