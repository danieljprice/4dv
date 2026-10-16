import Foundation

/// Minimal ZIP central-directory reader: enough to locate STORED entries
/// (including ZIP64) so their bytes can be read in place.
public struct ZipIndex {
    public struct Entry {
        public let name: String
        public let method: UInt16          // 0 = stored
        public let size: UInt64            // uncompressed size
        public let compressedSize: UInt64
        public let headerOffset: UInt64    // offset of the local file header
        public let dataOffset: UInt64      // offset of the entry's data
    }

    public enum ZipError: Error, CustomStringConvertible {
        case notZip, truncated, badSignature(String)
        public var description: String {
            switch self {
            case .notZip: return "not a ZIP archive"
            case .truncated: return "ZIP archive is truncated"
            case .badSignature(let s): return "corrupt ZIP archive (\(s))"
            }
        }
    }

    /// Entries in central-directory order.
    public let entries: [Entry]

    public init(data: Data) throws {
        let r = ByteReader(data: data)
        // End of central directory record: search backwards (comment may follow it).
        let minEOCD = 22
        guard data.count >= minEOCD else { throw ZipError.notZip }
        let searchStart = max(0, data.count - minEOCD - 0xFFFF)
        guard let eocd = stride(from: data.count - minEOCD, through: searchStart, by: -1)
            .first(where: { r.u32($0) == 0x0605_4b50 }) else { throw ZipError.notZip }

        var count = UInt64(r.u16(eocd + 10))
        var cdOffset = UInt64(r.u32(eocd + 16))
        // ZIP64 end of central directory locator sits just before the EOCD.
        if eocd >= 20, r.u32(eocd - 20) == 0x0706_4b50 {
            let z64 = Int(r.u64(eocd - 20 + 8))
            guard z64 + 56 <= data.count, r.u32(z64) == 0x0606_4b50 else {
                throw ZipError.badSignature("zip64 end of central directory")
            }
            count = r.u64(z64 + 32)
            cdOffset = r.u64(z64 + 48)
        }

        var entries: [Entry] = []
        var p = Int(cdOffset)
        for _ in 0..<count {
            guard p + 46 <= data.count else { throw ZipError.truncated }
            guard r.u32(p) == 0x0201_4b50 else { throw ZipError.badSignature("central directory") }
            let method = r.u16(p + 10)
            var csize = UInt64(r.u32(p + 20)), usize = UInt64(r.u32(p + 24))
            let nameLen = Int(r.u16(p + 28)), extraLen = Int(r.u16(p + 30)),
                commentLen = Int(r.u16(p + 32))
            var offset = UInt64(r.u32(p + 42))
            let name = String(decoding: data[(p + 46)..<(p + 46 + nameLen)], as: UTF8.self)
            // ZIP64 extended information (header 0x0001) replaces 0xFFFFFFFF fields, in order.
            var e = p + 46 + nameLen
            let extraEnd = e + extraLen
            while e + 4 <= extraEnd {
                let id = r.u16(e), len = Int(r.u16(e + 2))
                if id == 0x0001 {
                    var q = e + 4
                    if usize == 0xFFFF_FFFF { usize = r.u64(q); q += 8 }
                    if csize == 0xFFFF_FFFF { csize = r.u64(q); q += 8 }
                    if offset == 0xFFFF_FFFF { offset = r.u64(q) }
                }
                e += 4 + len
            }
            // Data starts after the local header, whose extra field may differ from the central one.
            let h = Int(offset)
            guard h + 30 <= data.count else { throw ZipError.truncated }
            guard r.u32(h) == 0x0403_4b50 else { throw ZipError.badSignature("local header") }
            let dataOffset = offset + 30 + UInt64(r.u16(h + 26)) + UInt64(r.u16(h + 28))
            guard dataOffset + csize <= UInt64(data.count) else { throw ZipError.truncated }
            entries.append(Entry(name: name, method: method, size: usize, compressedSize: csize,
                                 headerOffset: offset, dataOffset: dataOffset))
            p = extraEnd + commentLen
        }
        self.entries = entries
    }

    public subscript(name: String) -> Entry? { entries.first { $0.name == name } }
}

/// Little-endian integer reads from Data at absolute offsets.
private struct ByteReader {
    let data: Data
    func u16(_ i: Int) -> UInt16 { UInt16(byte(i)) | UInt16(byte(i + 1)) << 8 }
    func u32(_ i: Int) -> UInt32 { UInt32(u16(i)) | UInt32(u16(i + 2)) << 16 }
    func u64(_ i: Int) -> UInt64 { UInt64(u32(i)) | UInt64(u32(i + 4)) << 32 }
    private func byte(_ i: Int) -> UInt8 { data[data.startIndex + i] }
}
