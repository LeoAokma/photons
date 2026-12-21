import PhotonsLocalization
import Foundation

/// Decodes a DNG's **mosaic** — the `PhotometricInterpretation = 32803` pixels, before demosaicing.
///
/// `CIRAWFilter` cannot give us this: it renders the *developed* picture, and every stage a denoise
/// pass must not touch (demosaic, white balance, tone) has already happened by the time it produces
/// pixels. So reading a RAW whose samples we intend to replace needs its own decoder.
///
/// Supported layouts, which is everything a capture DNG realistically is:
///
///  - `Compression = 1` — one uncompressed strip, or uncompressed tiles.
///  - `Compression = 7` — lossless-JPEG (SOF3) tiles, with 1 or 2 column-interleaved components,
///    `Ss = 1` (left-neighbour prediction) or `Ss = 7` unchanged. This is what Leica, Adobe and our
///    own writer emit.
///
/// Anything else throws. A wrong decode here would look like a correct picture, so guessing is the
/// one thing this must not do.
extension SourceDNG {

    public enum DecodeError: Error, CustomStringConvertible {
        case missingTileGeometry
        case unsupportedCompression(UInt16)
        case unsupportedPredictor(Int)
        case unsupportedComponents(Int)
        case unsupportedPrecision(Int)
        case truncatedTile(Int)
        case badHuffmanTable

        public var description: String {
            switch self {
            case .missingTileGeometry: return Loc.t("既没有 Tile 也没有 Strip 的几何信息")
            case .unsupportedCompression(let c): return Loc.t("不支持的压缩方式 {0}（支持 1 和 7）", String(describing: (c)))
            case .unsupportedPredictor(let s): return Loc.t("不支持的 SOF3 预测器 Ss={0}（支持 1 和 7）", String(describing: (s)))
            case .unsupportedComponents(let n): return Loc.t("不支持的 SOF3 分量数 {0}（支持 1 和 2）", String(describing: (n)))
            case .unsupportedPrecision(let p): return Loc.t("不支持的 SOF3 精度 {0}", String(describing: (p)))
            case .truncatedTile(let i): return Loc.t("瓦片 {0} 的数据被截断", String(describing: (i)))
            case .badHuffmanTable: return Loc.t("DHT 损坏")
            }
        }
    }

    /// Returns the mosaic, row-major, `width * height` entries, and the pixel geometry.
    public func readMosaic(data: Data) throws -> (samples: [UInt16], width: Int, height: Int) {
        let width = try requiredUInt32(256, in: raw)
        let height = try requiredUInt32(257, in: raw)
        let compression = UInt16(truncatingIfNeeded: try requiredUInt32(259, in: raw))
        guard width > 0, height > 0 else { throw DecodeError.missingTileGeometry }

        var samples = [UInt16](repeating: 0, count: width * height)

        if let tileWidthRaw = raw[322]?.firstUInt32, let tileHeightRaw = raw[323]?.firstUInt32,
           let tileOffsets = raw[324], let tileCounts = raw[325] {
            let tileWidth = Int(tileWidthRaw)
            let tileHeight = Int(tileHeightRaw)
            guard tileWidth > 0, tileHeight > 0 else { throw DecodeError.missingTileGeometry }
            let nx = (width + tileWidth - 1) / tileWidth
            let ny = (height + tileHeight - 1) / tileHeight
            var index = 0
            for ty in 0..<ny {
                for tx in 0..<nx {
                    guard let offset = tileOffsets.uint32Array[safe: index],
                          let count = tileCounts.uint32Array[safe: index] else {
                        throw DecodeError.truncatedTile(index)
                    }
                    let start = Int(offset), end = start + Int(count)
                    guard start >= 0, end >= start, end <= data.count else {
                        throw DecodeError.truncatedTile(index)
                    }
                    let blob = [UInt8](data[start..<end])

                    let pixels: [UInt16]
                    switch compression {
                    case 1:
                        guard blob.count >= tileWidth * tileHeight * 2 else {
                            throw DecodeError.truncatedTile(index)
                        }
                        pixels = blob.withUnsafeBytes { rawBuffer -> [UInt16] in
                            let bound = rawBuffer.bindMemory(to: UInt16.self)
                            return Array(bound.prefix(tileWidth * tileHeight))
                        }
                    case 7:
                        pixels = try SOF3.decode(blob, expectWidth: tileWidth, expectHeight: tileHeight,
                                                tileIndex: index)
                    default:
                        throw DecodeError.unsupportedCompression(compression)
                    }

                    for y in 0..<tileHeight {
                        let dy = ty * tileHeight + y
                        if dy >= height { break }
                        let dstRow = dy * width
                        let srcRow = y * tileWidth
                        let copyWidth = min(tileWidth, width - tx * tileWidth)
                        for x in 0..<copyWidth {
                            samples[dstRow + tx * tileWidth + x] = pixels[srcRow + x]
                        }
                    }
                    index += 1
                }
            }
            return (samples, width, height)
        }

        if let stripOffsets = raw[273], let stripCounts = raw[279] {
            guard compression == 1 else { throw DecodeError.unsupportedCompression(compression) }
            var cursor = 0
            for i in 0..<min(stripOffsets.count, stripCounts.count) {
                guard let offset = stripOffsets.uint32Array[safe: i],
                      let count = stripCounts.uint32Array[safe: i] else { break }
                let start = Int(offset)
                let available = min(Int(count), data.count - start)
                guard available > 0 else { throw DecodeError.truncatedTile(i) }
                let rows = available / 2 / width
                for r in 0..<rows where cursor < height {
                    let base = start + r * width * 2
                    for x in 0..<width {
                        let lo = data[base + x * 2], hi = data[base + x * 2 + 1]
                        samples[cursor * width + x] = UInt16(lo) | (UInt16(hi) << 8)
                    }
                    cursor += 1
                }
            }
            return (samples, width, height)
        }

        throw DecodeError.missingTileGeometry
    }

    private func requiredUInt32(_ tag: UInt16, in ifd: [UInt16: TIFFEntry]) throws -> Int {
        guard let entry = ifd[tag], let value = entry.firstUInt32 else {
            throw DNGRawWriter.WriteError.missingTag(tag)
        }
        return Int(value)
    }
}

extension TIFFEntry {
    /// First component as UInt32. Handles both LONG and SHORT so a tag's numeric width does not
    /// decide whether we can read it (Adobe writes some of these as SHORT, Leica as LONG).
    var firstUInt32: UInt32? {
        switch type {
        case 3 where value.count >= 2:
            return UInt32(value[0]) | (UInt32(value[1]) << 8)
        case 4 where value.count >= 4:
            return UInt32(value[0]) | (UInt32(value[1]) << 8)
                | (UInt32(value[2]) << 16) | (UInt32(value[3]) << 24)
        case 1 where value.count >= 1:
            return UInt32(value[0])
        default:
            return nil
        }
    }

    var uint32Array: [UInt32] {
        guard type == 4 else { return [] }
        var out: [UInt32] = []
        out.reserveCapacity(count)
        var i = 0
        while i + 4 <= value.count {
            out.append(UInt32(value[i]) | (UInt32(value[i + 1]) << 8)
                       | (UInt32(value[i + 2]) << 16) | (UInt32(value[i + 3]) << 24))
            i += 4
        }
        return out
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

/// SOF3 (lossless JPEG) decoder — the read half of `RawLosslessJPEG`, written from the spec rather
/// than by mirroring the encoder so a shared misunderstanding cannot cancel out.
enum SOF3 {
    enum Failure: Error, CustomStringConvertible {
        case noSOF3, noSOS, badTable
        var description: String {
            switch self {
            case .noSOF3: return Loc.t("JPEG 流里没有 SOF3")
            case .noSOS: return Loc.t("JPEG 流里没有 SOS")
            case .badTable: return Loc.t("Huffman 表损坏")
            }
        }
    }

    static func decode(_ data: [UInt8], expectWidth: Int, expectHeight: Int,
                       tileIndex: Int = 0) throws -> [UInt16] {
        func truncated() -> SourceDNG.DecodeError { .truncatedTile(tileIndex) }

        guard expectWidth > 0, expectHeight > 0,
              data.count >= 2, data[0] == 0xFF, data[1] == 0xD8 else {
            throw truncated()
        }

        var i = 2
        var precision = 16
        var components = 1
        var componentWidth = expectWidth
        var height = expectHeight
        var predictors = 1
        var tables: [[(length: Int, code: Int, symbol: Int)]] = []
        var sosStart: Int?
        var sawSOF = false

        while i < data.count {
            guard i + 1 < data.count, data[i] == 0xFF else { throw truncated() }
            let marker = data[i + 1]
            if marker == 0xD8 { i += 2; continue }
            if marker == 0xD9 { break }
            if marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7) { i += 2; continue }
            guard i + 4 <= data.count else { throw truncated() }
            let length = Int(data[i + 2]) << 8 | Int(data[i + 3])
            guard length >= 2 else { throw truncated() }
            let segmentEnd = i + 2 + length
            guard segmentEnd <= data.count else { throw truncated() }
            let body = i + 4
            switch marker {
            case 0xC3:
                // SOF3: Lf must cover P (1), Y (2), X (2), Nf (1) and 3 bytes per component.
                guard segmentEnd - body >= 6 else { throw truncated() }
                let p = Int(data[body])
                let h = Int(data[body + 1]) << 8 | Int(data[body + 2])
                let w = Int(data[body + 3]) << 8 | Int(data[body + 4])
                let nf = Int(data[body + 5])
                guard (1...4).contains(nf) else {
                    throw SourceDNG.DecodeError.unsupportedComponents(nf)
                }
                guard length >= 8 + 3 * nf, body + 6 + 3 * nf <= segmentEnd else {
                    throw truncated()
                }
                guard (2...16).contains(p) else {
                    throw SourceDNG.DecodeError.unsupportedPrecision(p)
                }
                // This decoder writes column-interleaved samples in one tile; reject a frame whose
                // geometry disagrees with the DNG tile instead of indexing past the output buffer.
                guard h > 0, w > 0, h == expectHeight, w * nf == expectWidth else {
                    throw truncated()
                }
                precision = p
                height = h
                componentWidth = w
                components = nf
                sawSOF = true
            case 0xC4:
                var p = body
                while p < segmentEnd {
                    guard p + 17 <= segmentEnd else {
                        throw SourceDNG.DecodeError.badHuffmanTable
                    }
                    let isDC = (Int(data[p]) & 0xF0) == 0
                    let id = Int(data[p]) & 0x0F
                    var counts: [Int] = []
                    for l in 0..<16 { counts.append(Int(data[p + 1 + l])) }
                    let total = counts.reduce(0, +)
                    guard p + 17 + total <= segmentEnd else {
                        throw SourceDNG.DecodeError.badHuffmanTable
                    }
                    var symbols: [Int] = []
                    for s in 0..<total { symbols.append(Int(data[p + 17 + s])) }
                    p += 17 + total
                    guard isDC else { continue }
                    var code = 0
                    var symbolIndex = 0
                    var entries: [(Int, Int, Int)] = []
                    for l in 1...16 {
                        for _ in 0..<counts[l - 1] {
                            guard symbolIndex < symbols.count, code < (1 << l) else {
                                throw SourceDNG.DecodeError.badHuffmanTable
                            }
                            let symbol = symbols[symbolIndex]
                            // Lossless JPEG difference categories are 0…16.
                            guard symbol <= 16 else {
                                throw SourceDNG.DecodeError.badHuffmanTable
                            }
                            entries.append((l, code, symbol))
                            symbolIndex += 1
                            code += 1
                        }
                        code <<= 1
                    }
                    while tables.count <= id { tables.append([]) }
                    tables[id] = entries
                }
            case 0xDA:
                guard body < segmentEnd else { throw truncated() }
                var p = body
                let ns = Int(data[p]); p += 1
                guard ns >= 1, ns <= 4 else { throw truncated() }
                guard segmentEnd - p >= 2 * ns + 3 else { throw truncated() }
                var selectors: [Int] = []
                for _ in 0..<ns {
                    p += 1                                     // component id
                    selectors.append(Int(data[p]) >> 4)        // Td in the high nibble
                    p += 1
                }
                predictors = Int(data[p])                      // Ss
                sosStart = segmentEnd
                // Re-order the table list so it is indexed by component, honouring the selector.
                tables = (0..<components).map { c in
                    let id = c < selectors.count ? selectors[c] : c
                    return id < tables.count ? tables[id] : []
                }
            default:
                break
            }
            if marker == 0xDA { break }
            i = segmentEnd
        }
        guard let sosStart else { throw Failure.noSOS }
        guard sawSOF else { throw Failure.noSOF3 }
        guard !tables.isEmpty else { throw SourceDNG.DecodeError.badHuffmanTable }
        guard predictors == 1 || predictors == 7 else {
            throw SourceDNG.DecodeError.unsupportedPredictor(predictors)
        }
        guard components == 1 || components == 2 else {
            throw SourceDNG.DecodeError.unsupportedComponents(components)
        }

        var reader = BitReader(bytes: data, index: sosStart, tileIndex: tileIndex)
        var out = [UInt16](repeating: 0, count: componentWidth * components * height)
        let mask: Int32 = (1 << Int32(precision)) - 1
        let half: Int32 = 1 << (Int32(precision) - 1)
        let xc = componentWidth

        for y in 0..<height {
            let row = y * components * xc
            for x in 0..<xc {
                for c in 0..<components {
                    let table = tables[c]
                    var category = 0
                    var code = 0
                    var found = false
                    search: for l in 1...16 {
                        code = (code << 1) | (try reader.bit())
                        for entry in table where entry.length == l && entry.code == code {
                            category = entry.symbol
                            found = true
                            break search
                        }
                    }
                    guard found, category <= precision else {
                        throw SourceDNG.DecodeError.badHuffmanTable
                    }
                    var d: Int32 = 0
                    if category == 16 && precision == 16 {
                        // 16-bit lossless JPEG convention: category 16 is -32768 by itself and
                        // carries no amplitude bits (the encoder writes it the same way). This only
                        // applies at precision 16; narrower precisions use normal amplitude bits.
                        d = -32768
                    } else if category > 0 {
                        let extra = Int32(try reader.read(category))
                        let threshold = Int32(1) << Int32(category - 1)
                        d = extra >= threshold ? extra : extra - (Int32(1) << Int32(category)) + 1
                    }
                    let here = row + x * components + c
                    let predicted: Int32
                    switch predictors {
                    case 1:
                        // Table H.2 selection 1 is Ra; first line uses left neighbour, first column
                        // uses the sample above (PSV2 = Rb), top-left uses 1<<(P-1).
                        if x > 0 {
                            predicted = Int32(out[here - components])
                        } else if y > 0 {
                            predicted = Int32(out[here - components * xc])
                        } else {
                            predicted = half
                        }
                    case 7:
                        // Table H.2 selection 7 is (Ra + Rb) >> 1 in the interior. Boundary
                        // rules: first line (y == 0, x > 0) predicts from PSV1 = Ra; first column
                        // (x == 0, y > 0) predicts from PSV2 = Rb; top-left uses 1<<(P-1).
                        if x == 0 && y == 0 {
                            predicted = half
                        } else if y == 0 {
                            predicted = Int32(out[here - components])
                        } else if x == 0 {
                            predicted = Int32(out[here - components * xc])
                        } else {
                            let ra = Int32(out[here - components])
                            let rb = Int32(out[here - components * xc])
                            predicted = (ra + rb) >> 1
                        }
                    default:
                        throw SourceDNG.DecodeError.unsupportedPredictor(predictors)
                    }
                    out[here] = UInt16(truncatingIfNeeded: (predicted + d) & mask)
                }
            }
        }
        return out
    }

    struct BitReader {
        let bytes: [UInt8]
        var index: Int
        var acc: UInt32 = 0
        var bits = 0
        let tileIndex: Int

        init(bytes: [UInt8], index: Int, tileIndex: Int = 0) {
            self.bytes = bytes
            self.index = index
            self.tileIndex = tileIndex
        }

        private func truncated() -> SourceDNG.DecodeError {
            .truncatedTile(tileIndex)
        }

        mutating func bit() throws -> Int {
            if bits == 0 {
                guard index < bytes.count else { throw truncated() }
                let byte = bytes[index]
                index += 1
                if byte == 0xFF {
                    // Only 0xFF 0x00 is JPEG byte stuffing. Any other byte after 0xFF is a marker
                    // (EOI/RST/SOS/...), meaning the entropy data ended before the tile was complete.
                    guard index < bytes.count else { throw truncated() }
                    guard bytes[index] == 0x00 else { throw truncated() }
                    index += 1
                }
                acc = UInt32(byte)
                bits = 8
            }
            bits -= 1
            return Int((acc >> UInt32(bits)) & 1)
        }

        mutating func read(_ n: Int) throws -> Int {
            guard n >= 0, n <= 16 else {
                throw SourceDNG.DecodeError.badHuffmanTable
            }
            var v = 0
            for _ in 0..<n { v = (v << 1) | (try bit()) }
            return v
        }
    }
}
