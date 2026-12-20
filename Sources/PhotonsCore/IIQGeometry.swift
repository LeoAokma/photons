import Foundation

/// Phase One stores the active Bayer dimensions in sensor order. EXIF pixel
/// dimensions may already be upright. Treating both as sensor order swaps twice.
public struct IIQGeometry {
    package static func accepts(_ url: URL) -> Bool {
        url.pathExtension.caseInsensitiveCompare("iiq") == .orderedSame
    }

    public let width: Int
    public let height: Int
    public let cameraOrientation: ImageOrientation

    public func orientation(imageIO: Int?) -> ImageOrientation {
        // Honour explicit rotations and mirrors. Some ImageIO versions report
        // normal (or no orientation) when there is no standard TIFF tag.
        if let imageIO, let value = ImageOrientation(exif: imageIO), value != .up { return value }
        return cameraOrientation
    }

    /// Read only the header and bounded maker directory, never the image payload.
    /// Unknown IIQ layouts continue through the existing ImageIO path.
    public static func read(_ url: URL) -> Self? {
        guard accepts(url), let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let header = try? file.read(upToCount: 20), header.count == 20,
              header.starts(with: [0x49, 0x49, 42, 0]) || header.starts(with: [0x4d, 0x4d, 0, 42]) else { return nil }
        let little = header[8..<12].elementsEqual([0x49, 0x49, 0x49, 0x49])
        guard little || header[8..<12].elementsEqual([0x4d, 0x4d, 0x4d, 0x4d]) else { return nil }
        func word(_ bytes: Data, _ offset: Int) -> Int {
            let value = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
            return Int(little ? value.littleEndian : value.bigEndian)
        }
        // The Raw directory uses offsets relative to byte 8 of the enclosing TIFF.
        guard word(header, 12) >> 8 == 0x526177 else { return nil }
        let offset = word(header, 16)
        guard offset >= 12, (try? file.seek(toOffset: UInt64(offset + 8))) != nil,
              let directory = try? file.read(upToCount: 8), directory.count == 8 else { return nil }
        let count = word(directory, 0)
        guard (3...4096).contains(count), let entries = try? file.read(upToCount: count * 16),
              entries.count == count * 16 else { return nil }
        var values: [Int: Int] = [:]
        for i in stride(from: 0, to: entries.count, by: 16) {
            let tag = word(entries, i)
            guard tag == 0x100 || tag == 0x10c || tag == 0x10d else { continue }
            guard word(entries, i + 4) == 4, word(entries, i + 8) == 4, values[tag] == nil else { return nil }
            values[tag] = word(entries, i + 12)
        }
        guard let w = values[0x10c], let h = values[0x10d], let turn = values[0x100],
              (1...100_000).contains(w), (1...100_000).contains(h) else { return nil }
        let orientations: [ImageOrientation] = [.up, .right, .left, .down]
        return Self(width: w, height: h, cameraOrientation: orientations[turn & 3])
    }

    /// A fractional RAW scale can round either side to an adjacent pixel.
    package static func matchesAspect(_ decoded: CGSize, expected: CGSize) -> Bool {
        let scale = min(decoded.width / expected.width, decoded.height / expected.height)
        return scale.isFinite && scale > 0
            && abs(decoded.width - expected.width * scale) <= 2
            && abs(decoded.height - expected.height * scale) <= 2
    }
}
