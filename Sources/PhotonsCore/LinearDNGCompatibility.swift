import Foundation
import CoreImage
import ImageIO
import CryptoKit
import PhotonsImageCodecs

/// Apple's RAW decoder can return a solid error image for large strip-based linear DNGs.
/// Repack the same 16-bit samples into lossless JPEG tiles in a disposable compatibility cache.
/// The original, its metadata, and the catalog's identity never change.
public enum LinearDNGCompatibility {
    private static let lock = NSLock()
    private static let tagByteLimit = 32 * 1024 * 1024
    private static let tileSize = 256
    public static let recipeVersion = "linear-dng-tiles-1"

    public static func filter(for url: URL, initial: CIRAWFilter) throws -> CIRAWFilter {
        guard url.pathExtension.lowercased() == "dng",
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber else {
            return initial
        }
        let area = width.doubleValue * height.doubleValue
        let native = initial.nativeSize.width * initial.nativeSize.height
        guard area > 0, native < area * 0.5 else { return initial }
        let compatible = try cachedURL(for: url)
        guard let filter = CIRAWFilter(imageURL: compatible),
              filter.nativeSize.width * filter.nativeSize.height > area * 0.9 else {
            throw DecodeError.badDimensions(initial.nativeSize)
        }
        return filter
    }

    public static func cachedURL(for url: URL) throws -> URL {
        lock.lock()
        defer { lock.unlock() }
        // Use a freshly constructed URL for the stat: Swift's URL caches resource values on the
        // value, which would hide an in-place rewrite from a caller that reuses the same URL.
        let standardizedPath = URL(fileURLWithPath: url.path).standardizedFileURL.path
        let probeURL = URL(fileURLWithPath: standardizedPath)
        let attributes = try probeURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let identity = "\(recipeVersion)|\(standardizedPath)|\(attributes.fileSize ?? 0)|\(attributes.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        let digest = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Photons/LinearDNG", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let result = root.appendingPathComponent(digest + ".dng")
        if FileManager.default.fileExists(atPath: result.path) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: result.path)
            pruneOldCache(root: root, keeping: result)
            return result
        }
        let staging = root.appendingPathComponent(UUID().uuidString + ".partial")
        defer {
            if FileManager.default.fileExists(atPath: staging.path) {
                try? FileManager.default.removeItem(at: staging)
            }
        }
        try retile(url, to: staging)
        do {
            try FileManager.default.moveItem(at: staging, to: result)
        } catch {
            if !FileManager.default.fileExists(atPath: result.path) { throw error }
        }
        pruneOldCache(root: root, keeping: result)
        return result
    }

    /// Delete cached `.dng` files whose modification time is older than 24 hours, never the result
    /// produced or touched by this call.
    private static func pruneOldCache(root: URL, keeping result: URL) {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
        guard let files = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]) else { return }
        for file in files where file.pathExtension.lowercased() == "dng" {
            if file.standardizedFileURL == result.standardizedFileURL { continue }
            guard let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate else { continue }
            if modified < cutoff { try? fm.removeItem(at: file) }
        }
    }

    // MARK: - Lossless strip → tile repacking

    private struct Tag {
        var type: UInt16
        var count: Int
        var data: Data
    }

    private static func align4(_ value: Int) -> Int { (value + 3) & ~3 }

    static func retile(_ source: URL, to destination: URL) throws {
        let input: Data
        do {
            input = try Data(contentsOf: source, options: .mappedIfSafe)
        } catch {
            throw DecodeError.unsupportedFile(source)
        }
        func fail() -> DecodeError { .unsupportedFile(source) }

        do {
            guard input.count >= 8, input[0] == 0x49, input[1] == 0x49 else { throw fail() }
            func integer(_ offset: Int, _ bytes: Int) throws -> Int {
                guard offset >= 0, bytes >= 0, bytes <= 8, offset <= input.count - bytes else {
                    throw fail()
                }
                var value: UInt64 = 0
                for i in 0..<bytes {
                    value |= UInt64(input[offset + i]) << UInt64(8 * i)
                }
                guard value <= UInt64(Int.max) else { throw fail() }
                return Int(value)
            }
            guard try integer(2, 2) == 42 else { throw fail() }
            let typeSizes: [Int: Int] = [
                1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 6: 1, 7: 1, 8: 2, 9: 4, 10: 8, 11: 4, 12: 8, 13: 4
            ]

            func parseIFD(_ offset: Int) throws -> [Int: Tag] {
                guard offset >= 0, offset <= input.count - 2 else { throw fail() }
                let count = try integer(offset, 2)
                guard count <= 512 else { throw fail() }
                let tableSize = 2 + count * 12 + 4
                guard offset <= input.count - tableSize else { throw fail() }
                var tags: [Int: Tag] = [:]
                for index in 0..<count {
                    let entry = offset + 2 + index * 12
                    let tag = try integer(entry, 2)
                    let type = try integer(entry + 2, 2)
                    let valueCount = try integer(entry + 4, 4)
                    guard let unit = typeSizes[type] else { continue }
                    let length64 = UInt64(valueCount) * UInt64(unit)
                    guard length64 <= UInt64(tagByteLimit) else { throw fail() }
                    let length = Int(length64)
                    let start: Int
                    if length <= 4 {
                        start = entry + 8
                    } else {
                        start = try integer(entry + 8, 4)
                    }
                    guard start >= 0, start <= input.count - length else { throw fail() }
                    let data = input.subdata(in: start..<start + length)
                    tags[tag] = Tag(type: UInt16(type), count: valueCount, data: data)
                }
                return tags
            }

            func numbers(_ tag: Tag?) -> [Int] {
                guard let tag else { return [] }
                let width: Int
                switch tag.type {
                case 1: width = 1
                case 3: width = 2
                case 4, 13: width = 4
                default: return []
                }
                guard tag.count >= 0, tag.data.count >= tag.count * width else { return [] }
                var values = [Int]()
                values.reserveCapacity(tag.count)
                for i in 0..<tag.count {
                    var value = 0
                    for b in 0..<width {
                        value |= Int(tag.data[i * width + b]) << (8 * b)
                    }
                    values.append(value)
                }
                return values
            }

            let rootOffset = try integer(4, 4)
            let root = try parseIFD(rootOffset)
            var raw: [Int: Tag]
            if numbers(root[262]).first == 34892 {
                raw = root
            } else {
                var found: [Int: Tag]?
                for pointer in numbers(root[330]) {
                    let candidate = try parseIFD(pointer)
                    if numbers(candidate[262]).first == 34892,
                       (numbers(candidate[254]).first ?? 0) == 0 {
                        found = candidate
                        break
                    }
                }
                guard let candidate = found else { throw fail() }
                raw = candidate
            }

            guard numbers(raw[262]).first == 34892,
                  numbers(raw[259]).first == 1,
                  numbers(raw[277]).first == 3,
                  numbers(raw[258]) == [16, 16, 16],
                  (numbers(raw[284]).first ?? 1) == 1,
                  let width = numbers(raw[256]).first,
                  let height = numbers(raw[257]).first,
                  width > 0, height > 0,
                  Int64(width) * Int64(height) < 600_000_000 else { throw fail() }

            let rowsPerStrip = numbers(raw[278]).first ?? height
            let stripOffsets = numbers(raw[273])
            let stripByteCounts = numbers(raw[279])
            guard rowsPerStrip > 0, !stripOffsets.isEmpty,
                  stripOffsets.count == stripByteCounts.count,
                  stripOffsets.count == (height + rowsPerStrip - 1) / rowsPerStrip else {
                throw fail()
            }
            for i in stripOffsets.indices {
                let rowCount = min(rowsPerStrip, height - i * rowsPerStrip)
                let required = rowCount * width * 6
                guard stripByteCounts[i] >= required,
                      stripOffsets[i] >= 0,
                      stripOffsets[i] <= input.count - required else { throw fail() }
            }

            func le16(_ value: UInt16) -> Data {
                var v = value.littleEndian
                return Data(bytes: &v, count: 2)
            }
            func le32(_ value: UInt32) -> Data {
                var v = value.littleEndian
                return Data(bytes: &v, count: 4)
            }
            func shortTag(_ values: [UInt16]) -> Tag {
                var data = Data()
                for value in values { data += le16(value) }
                return Tag(type: 3, count: values.count, data: data)
            }
            func longTag(_ values: [UInt32]) -> Tag {
                var data = Data()
                for value in values { data += le32(value) }
                return Tag(type: 4, count: values.count, data: data)
            }

            var merged = root
            for (key, value) in raw { merged[key] = value }
            var output: [Int: Tag] = [:]
            for (key, value) in merged {
                let isDNG = key >= 50706 && key <= 52544 && ![50740, 50827, 50828].contains(key)
                let isKept = [271, 272, 274, 700].contains(key)
                if isDNG || isKept { output[key] = value }
            }
            output[50706] = Tag(type: 1, count: 4, data: Data([1, 4, 0, 0]))
            output[50707] = Tag(type: 1, count: 4, data: Data([1, 3, 0, 0]))
            output[254] = longTag([0])
            output[256] = longTag([UInt32(width)])
            output[257] = longTag([UInt32(height)])
            output[258] = shortTag([16, 16, 16])
            output[259] = shortTag([7])
            output[262] = shortTag([34892])
            output[277] = shortTag([3])
            output[284] = shortTag([1])
            output[273] = nil
            output[278] = nil
            output[279] = nil
            output[330] = nil
            output[322] = longTag([UInt32(tileSize)])
            output[323] = longTag([UInt32(tileSize)])
            if output[50717] == nil {
                output[50717] = longTag([65535, 65535, 65535])
            }

            func buildHeader(_ tags: [Int: Tag]) throws -> Data {
                let sorted = tags.sorted { $0.key < $1.key }
                let ifdSize = 2 + sorted.count * 12 + 4
                let payloadStart = align4(8 + ifdSize)
                var cursor = payloadStart
                var offsets: [Int: Int] = [:]
                for (tag, value) in sorted where value.data.count > 4 {
                    offsets[tag] = cursor
                    cursor = align4(cursor + value.data.count)
                }
                let headerEnd = align4(cursor)
                var out = Data()
                out.append(contentsOf: [0x49, 0x49, 0x2A, 0x00])
                out += le32(8)
                guard sorted.count <= Int(UInt16.max) else { throw fail() }
                out += le16(UInt16(sorted.count))
                for (tag, value) in sorted {
                    out += le16(UInt16(tag))
                    out += le16(value.type)
                    out += le32(UInt32(value.count))
                    if value.data.count <= 4 {
                        out += value.data
                        out += Data(count: 4 - value.data.count)
                    } else {
                        guard let offset = offsets[tag], offset <= Int(UInt32.max) else {
                            throw fail()
                        }
                        out += le32(UInt32(offset))
                    }
                }
                out += le32(0)
                while out.count < payloadStart { out.append(0) }
                for (tag, value) in sorted where value.data.count > 4 {
                    guard out.count == offsets[tag] else { throw fail() }
                    out += value.data
                    while out.count % 4 != 0 { out.append(0) }
                }
                while out.count < headerEnd { out.append(0) }
                return out
            }

            let tile = tileSize
            let nx = (width + tile - 1) / tile
            let ny = (height + tile - 1) / tile
            let tileCount = nx * ny
            output[324] = longTag([UInt32](repeating: 0, count: tileCount))
            output[325] = longTag([UInt32](repeating: 0, count: tileCount))
            let initialHeader = try buildHeader(output)
            guard initialHeader.count <= Int(UInt32.max) else { throw fail() }

            let fm = FileManager.default
            try fm.createDirectory(at: destination.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            guard fm.createFile(atPath: destination.path, contents: nil) else { throw fail() }
            var completed = false
            defer {
                if !completed { try? fm.removeItem(at: destination) }
            }

            let handle = try FileHandle(forWritingTo: destination)
            do {
                try handle.write(contentsOf: initialHeader)
                var tileOffsets: [UInt32] = []
                var tileCounts: [UInt32] = []
                tileOffsets.reserveCapacity(tileCount)
                tileCounts.reserveCapacity(tileCount)

                try input.withUnsafeBytes { rawInput in
                    guard let base = rawInput.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                        throw fail()
                    }
                    for ty in 0..<ny {
                        for tx in 0..<nx {
                            var rgb = [UInt16](repeating: 0, count: tile * tile * 3)
                            let validCols = min(tile, width - tx * tile)
                            let validRows = min(tile, height - ty * tile)
                            rgb.withUnsafeMutableBytes { rawTarget in
                                guard let target = rawTarget.bindMemory(to: UInt8.self).baseAddress
                                else { return }
                                for y in 0..<validRows {
                                    let row = ty * tile + y
                                    let stripIndex = row / rowsPerStrip
                                    let rowInStrip = row % rowsPerStrip
                                    let start = stripOffsets[stripIndex]
                                        + rowInStrip * width * 6
                                        + tx * tile * 6
                                    memcpy(target + y * tile * 6, base + start, validCols * 6)
                                }
                            }
                            let tables = RawLosslessJPEG.buildTables([rgb], width: tile * 3,
                                                                     height: tile, components: 3)
                            let blob = rgb.withUnsafeBufferPointer { ptr in
                                RawLosslessJPEG.encode(ptr, width: tile * 3, height: tile,
                                                       components: 3, tables: tables)
                            }
                            let position = try handle.offset()
                            guard position + UInt64(blob.count) < UInt64(UInt32.max) else {
                                throw fail()
                            }
                            tileOffsets.append(UInt32(position))
                            tileCounts.append(UInt32(blob.count))
                            try handle.write(contentsOf: Data(blob))
                            let remainder = blob.count % 4
                            if remainder != 0 {
                                try handle.write(contentsOf: Data(count: 4 - remainder))
                            }
                        }
                    }
                }

                var finalTags = output
                finalTags[324] = longTag(tileOffsets)
                finalTags[325] = longTag(tileCounts)
                let finalHeader = try buildHeader(finalTags)
                try handle.seek(toOffset: 0)
                try handle.write(contentsOf: finalHeader)
                try handle.synchronize()
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
            completed = true
        } catch let error as DecodeError {
            throw error
        } catch {
            throw fail()
        }
    }
}
