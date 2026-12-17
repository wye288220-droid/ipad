import Foundation

public struct ZipEntry: Sendable {
    public let name: String
    public let data: Data

    public init(name: String, data: Data) {
        self.name = name
        self.data = data
    }
}

/// 零依赖纯 Swift Store-only ZIP 打包器（含标准 IEEE CRC32，兼容 Python zipfile / macOS Archive Utility）
public enum ZipWriter {
    private static let crcTable: [UInt32] = {
        (0..<256).map { i in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    public static func crc32(_ data: Data) -> UInt32 {
        let updated = crc32Update(0xFFFF_FFFF, chunk: data)
        return crc32Finalize(updated)
    }

    public static func crc32Update(_ seed: UInt32, chunk: Data) -> UInt32 {
        var crc = seed
        for byte in chunk {
            let idx = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = crcTable[idx] ^ (crc >> 8)
        }
        return crc
    }

    public static func crc32Finalize(_ crc: UInt32) -> UInt32 {
        crc ^ 0xFFFF_FFFF
    }

    public static func dosTimeDate(_ date: Date) -> (dosTime: UInt16, dosDate: UInt16) {
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, comps.year ?? 1980)
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0
        let second = comps.second ?? 0

        let hBits = UInt16(hour & 0x1F) << 11
        let mBits = UInt16(minute & 0x3F) << 5
        let sBits = UInt16((second >> 1) & 0x1F)
        let dosTime: UInt16 = hBits | mBits | sBits

        let yBits = UInt16((year - 1980) & 0x7F) << 9
        let moBits = UInt16(month & 0x0F) << 5
        let dBits = UInt16(day & 0x1F)
        let dosDate: UInt16 = yBits | moBits | dBits
        return (dosTime, dosDate)
    }

    public static func buildZip(entries: [ZipEntry], date: Date = Date()) -> Data {
        let (dosTime, dosDate) = dosTimeDate(date)
        var localData = Data()
        var centralData = Data()
        var offset: UInt32 = 0

        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let crc = crc32(entry.data)
            let size = UInt32(entry.data.count)
            let nameLen = UInt16(nameData.count)

            var lfh = Data()
            lfh.appendLE32(0x0403_4B50)
            lfh.appendLE16(20)
            lfh.appendLE16(0x0800) // UTF-8 filename flag
            lfh.appendLE16(0)      // compression: store
            lfh.appendLE16(dosTime)
            lfh.appendLE16(dosDate)
            lfh.appendLE32(crc)
            lfh.appendLE32(size)
            lfh.appendLE32(size)
            lfh.appendLE16(nameLen)
            lfh.appendLE16(0)
            lfh.append(nameData)

            var cdh = Data()
            cdh.appendLE32(0x0201_4B50)
            cdh.appendLE16(20)
            cdh.appendLE16(20)
            cdh.appendLE16(0x0800)
            cdh.appendLE16(0)
            cdh.appendLE16(dosTime)
            cdh.appendLE16(dosDate)
            cdh.appendLE32(crc)
            cdh.appendLE32(size)
            cdh.appendLE32(size)
            cdh.appendLE16(nameLen)
            cdh.appendLE16(0)
            cdh.appendLE16(0)
            cdh.appendLE16(0)
            cdh.appendLE16(0)
            cdh.appendLE32(0)
            cdh.appendLE32(offset)
            cdh.append(nameData)

            offset += UInt32(lfh.count + entry.data.count)
            localData.append(lfh)
            localData.append(entry.data)
            centralData.append(cdh)
        }

        let centralOffset = UInt32(localData.count)
        let centralSize = UInt32(centralData.count)
        let entryCount = UInt16(entries.count)

        var eocd = Data()
        eocd.appendLE32(0x0605_4B50)
        eocd.appendLE16(0)
        eocd.appendLE16(0)
        eocd.appendLE16(entryCount)
        eocd.appendLE16(entryCount)
        eocd.appendLE32(centralSize)
        eocd.appendLE32(centralOffset)
        eocd.appendLE16(0)

        var out = Data(capacity: localData.count + centralData.count + eocd.count)
        out.append(localData)
        out.append(centralData)
        out.append(eocd)
        return out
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
}
