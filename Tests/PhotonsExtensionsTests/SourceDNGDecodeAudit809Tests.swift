import XCTest
@testable import PhotonsExtensions

/// 809 — production `SOF3.decode` regression tests for F135 (Ss=7 predictor), F136 (category 16
/// at 16-bit precision) and F137 (bounded parsing / entropy reader).
final class SourceDNGDecodeAudit809Tests: XCTestCase {

    // MARK: - F135: Ss=7 predictor

    func testPredictor7MatchesOriginalSamplesIncludingBoundaries() throws {
        let w = 8, h = 4
        var tile = [UInt16](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                tile[y * w + x] = UInt16(1000 + x * 300 + y * 50 + ((x * y) % 5) * 137)
            }
        }
        let bytes = encodeSOF3(samples: tile, width: w, height: h,
                               components: 1, predictors: 7)
        let decoded = try SOF3.decode(bytes, expectWidth: w, expectHeight: h)
        XCTAssertEqual(decoded, tile, "Ss=7 单分量逐值不等（首行/首列/内部都应命中 T.81 表 H.2）")

        let w2 = 8, h2 = 3
        var tile2 = [UInt16](repeating: 0, count: w2 * h2)
        for y in 0..<h2 {
            for x in 0..<(w2 / 2) {
                for c in 0..<2 {
                    tile2[y * w2 + x * 2 + c] = UInt16(500 + c * 4000 + x * 170 + y * 37)
                }
            }
        }
        let bytes2 = encodeSOF3(samples: tile2, width: w2, height: h2,
                                components: 2, predictors: 7)
        let decoded2 = try SOF3.decode(bytes2, expectWidth: w2, expectHeight: h2)
        XCTAssertEqual(decoded2, tile2, "Ss=7 双分量列交织逐值不等")
    }

    // MARK: - F136: category 16 on the production path

    func testCategory16BoundaryThroughProductionDecoder() throws {
        // 16-bit: predicted=32768, value=0 -> difference -32768, category 16 with no amplitude bits.
        let w = 8, h = 4
        var single = [UInt16](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w where !(x == 0 && y == 0) {
                single[y * w + x] = UInt16(1000 + x * 17 + y * 29)
            }
        }
        let singleTables = RawLosslessJPEG.buildTables([single], width: w, height: h, components: 1)
        let singleBytes = single.withUnsafeBufferPointer {
            RawLosslessJPEG.encode($0, width: w, height: h, components: 1,
                                   tables: singleTables, precision: 16)
        }
        let singleDecoded = try SOF3.decode(singleBytes, expectWidth: w, expectHeight: h)
        XCTAssertEqual(singleDecoded, single, "单分量 category 16 生产路径解码错位")

        let w2 = 8, h2 = 4
        var two = [UInt16](repeating: 0, count: w2 * h2)
        for y in 0..<h2 {
            for x in 0..<(w2 / 2) {
                for c in 0..<2 where !(x == 0 && y == 0) {
                    two[y * w2 + x * 2 + c] = UInt16(c == 0 ? 0 : 1800)
                }
            }
        }
        let twoTables = RawLosslessJPEG.buildTables([two], width: w2, height: h2, components: 2)
        let twoBytes = two.withUnsafeBufferPointer {
            RawLosslessJPEG.encode($0, width: w2, height: h2, components: 2,
                                   tables: twoTables, precision: 16)
        }
        let twoDecoded = try SOF3.decode(twoBytes, expectWidth: w2, expectHeight: h2)
        XCTAssertEqual(twoDecoded, two, "双分量 category 16 生产路径解码错位")
    }

    // MARK: - F137: truncated / malformed streams throw instead of trapping

    func testTruncatedEntropyThrowsInsteadOfTrapping() throws {
        let w = 8, h = 8
        var tile = [UInt16](repeating: 0, count: w * h)
        for i in tile.indices { tile[i] = UInt16((i * 37) & 0x3FFF) }
        let tables = RawLosslessJPEG.buildTables([tile], width: w, height: h, components: 1)
        let bytes = tile.withUnsafeBufferPointer {
            RawLosslessJPEG.encode($0, width: w, height: h, components: 1, tables: tables)
        }
        let start = try XCTUnwrap(entropyStart(of: bytes))
        let truncated = Array(bytes.prefix(start + 1))        // SOS header + 1 entropy byte, no EOI
        XCTAssertThrowsError(try SOF3.decode(truncated, expectWidth: w, expectHeight: h)) { error in
            guard case SourceDNG.DecodeError.truncatedTile = error else {
                return XCTFail("截断熵流应抛 truncatedTile，实际 \(error)")
            }
        }
    }

    func testEntropyMarkerIsNotTreatedAsStuffing() throws {
        let w = 8, h = 8
        var tile = [UInt16](repeating: 0, count: w * h)
        for i in tile.indices { tile[i] = UInt16((i * 53) & 0x3FFF) }
        let tables = RawLosslessJPEG.buildTables([tile], width: w, height: h, components: 1)
        let bytes = tile.withUnsafeBufferPointer {
            RawLosslessJPEG.encode($0, width: w, height: h, components: 1, tables: tables)
        }
        let start = try XCTUnwrap(entropyStart(of: bytes))
        let markerTerminated = Array(bytes.prefix(start + 1)) + [0xFF, 0xD9]
        XCTAssertThrowsError(try SOF3.decode(markerTerminated, expectWidth: w, expectHeight: h)) { error in
            guard case SourceDNG.DecodeError.truncatedTile = error else {
                return XCTFail("熵流遇 EOI marker 应抛 truncatedTile，实际 \(error)")
            }
        }
    }

    func testShortDHTSegmentThrowsBadHuffmanTable() {
        // SOI + DHT whose L=10 payload (8 bytes) is shorter than the 17-byte table header.
        let data: [UInt8] = [0xFF, 0xD8, 0xFF, 0xC4, 0x00, 0x0A,
                             0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        XCTAssertThrowsError(try SOF3.decode(data, expectWidth: 4, expectHeight: 4)) { error in
            guard case SourceDNG.DecodeError.badHuffmanTable = error else {
                return XCTFail("短 DHT 应抛 badHuffmanTable，实际 \(error)")
            }
        }
    }

    func testDHTCountsAndSymbolsMustStayInsideSegment() {
        // One DC table, 16 counts: count[0]=1, but the segment ends before the symbol byte.
        var data: [UInt8] = [0xFF, 0xD8, 0xFF, 0xC4, 0x00, 0x13, 0x00]
        data += [1] + [UInt8](repeating: 0, count: 15)
        XCTAssertEqual(data.count, 2 + 2 + 19)
        XCTAssertThrowsError(try SOF3.decode(data, expectWidth: 4, expectHeight: 4)) { error in
            guard case SourceDNG.DecodeError.badHuffmanTable = error else {
                return XCTFail("DHT 符号超出段长应抛 badHuffmanTable，实际 \(error)")
            }
        }
    }

    func testShortSOFSegmentThrowsTruncatedTile() {
        // SOF3 declares L=11 but the file stops before the component spec and body completes.
        let beyondFile: [UInt8] = [0xFF, 0xD8, 0xFF, 0xC3, 0x00, 0x0B,
                                   0x10, 0x00, 0x04, 0x00, 0x04]
        XCTAssertThrowsError(try SOF3.decode(beyondFile, expectWidth: 4, expectHeight: 4)) { error in
            guard case SourceDNG.DecodeError.truncatedTile = error else {
                return XCTFail("短 SOF（段长越界）应抛 truncatedTile，实际 \(error)")
            }
        }

        // SOF3 fits the file but L=8 < 8 + 3*Nf (Nf=1 needs 11).
        let tooShortForComponents: [UInt8] = [0xFF, 0xD8, 0xFF, 0xC3, 0x00, 0x08,
                                              0x10, 0x00, 0x04, 0x00, 0x04, 0x01,
                                              0x00, 0x11]
        XCTAssertThrowsError(try SOF3.decode(tooShortForComponents,
                                            expectWidth: 4, expectHeight: 4)) { error in
            guard case SourceDNG.DecodeError.truncatedTile = error else {
                return XCTFail("短 SOF（Lf < 8+3Nf）应抛 truncatedTile，实际 \(error)")
            }
        }
    }

    // MARK: - Test-only Ss=7 encoder and helpers

    private func entropyStart(of stream: [UInt8]) -> Int? {
        var i = 2
        while i + 3 < stream.count {
            guard stream[i] == 0xFF else { return nil }
            let marker = stream[i + 1]
            if marker == 0xD9 { return nil }
            let length = Int(stream[i + 2]) << 8 | Int(stream[i + 3])
            if marker == 0xDA { return i + 2 + length }
            i += 2 + length
        }
        return nil
    }

    private func makeTable() -> RawLosslessJPEG.HuffmanTable {
        RawLosslessJPEG.canonicalTable(fromHistogram: [Int](repeating: 1, count: 17))
    }

    private func dhtSegment(_ table: RawLosslessJPEG.HuffmanTable, id: Int) -> [UInt8] {
        var counts = [UInt8](repeating: 0, count: 16)
        var symbols: [UInt8] = []
        for l in 1...16 {
            for category in 0...16 where Int(table.length[category]) == l {
                counts[l - 1] += 1
                symbols.append(UInt8(category))
            }
        }
        let length = UInt16(2 + 1 + 16 + symbols.count)
        return [0xFF, 0xC4, UInt8(length >> 8), UInt8(length & 0xFF), UInt8(id)]
            + counts + symbols
    }

    private struct BitPacker {
        var bytes: [UInt8] = []
        private var acc: UInt32 = 0
        private var bits = 0

        mutating func write(_ code: UInt32, _ n: Int) {
            guard n > 0 else { return }
            acc = (acc << UInt32(n)) | code
            bits += n
            while bits >= 8 {
                bits -= 8
                let byte = UInt8((acc >> UInt32(bits)) & 0xFF)
                bytes.append(byte)
                if byte == 0xFF { bytes.append(0x00) }
            }
        }

        mutating func finish() -> [UInt8] {
            if bits > 0 {
                let byte = UInt8((acc << UInt32(8 - bits)) & 0xFF)
                bytes.append(byte)
                if byte == 0xFF { bytes.append(0x00) }
                bits = 0
            }
            acc = 0
            return bytes
        }
    }

    private func encodeSOF3(samples: [UInt16], width: Int, height: Int,
                            components: Int, predictors: Int,
                            precision: Int = 16) -> [UInt8] {
        let xc = width / components
        let table = makeTable()
        var writer = BitPacker()
        writer.bytes += [0xFF, 0xD8]

        writer.bytes += [0xFF, 0xC3]
        let soflen = UInt16(8 + 3 * components)
        writer.bytes += [UInt8(soflen >> 8), UInt8(soflen & 0xFF), UInt8(precision),
                         UInt8((height >> 8) & 0xFF), UInt8(height & 0xFF),
                         UInt8((xc >> 8) & 0xFF), UInt8(xc & 0xFF),
                         UInt8(components)]
        for c in 0..<components { writer.bytes += [UInt8(c), 0x11, 0x00] }
        for c in 0..<components { writer.bytes += dhtSegment(table, id: c) }

        writer.bytes += [0xFF, 0xDA]
        let soslen = UInt16(6 + 2 * components)
        writer.bytes += [UInt8(soslen >> 8), UInt8(soslen & 0xFF), UInt8(components)]
        for c in 0..<components { writer.bytes += [UInt8(c), UInt8(c << 4)] }
        writer.bytes += [UInt8(predictors), 0, 0]

        let mask: Int32 = (1 << Int32(precision)) - 1
        let half: Int32 = 1 << (Int32(precision) - 1)
        for y in 0..<height {
            for x in 0..<xc {
                for c in 0..<components {
                    let value = Int32(samples[y * width + x * components + c])
                    let predicted: Int32
                    if x == 0 && y == 0 {
                        predicted = half
                    } else if y == 0 {
                        predicted = Int32(samples[y * width + (x - 1) * components + c])
                    } else if x == 0 {
                        predicted = Int32(samples[(y - 1) * width + c])
                    } else if predictors == 7 {
                        let ra = Int32(samples[y * width + (x - 1) * components + c])
                        let rb = Int32(samples[(y - 1) * width + x * components + c])
                        predicted = (ra + rb) >> 1
                    } else {
                        predicted = Int32(samples[y * width + (x - 1) * components + c])
                    }
                    var d = (value - predicted) & mask
                    if d >= half { d -= (1 << Int32(precision)) }
                    if d == 0 {
                        writer.write(table.code[0], Int(table.length[0]))
                        continue
                    }
                    let magnitude: Int32 = d > 0 ? d : -d
                    let category = Int(Int32.bitWidth - magnitude.leadingZeroBitCount)
                    writer.write(table.code[category], Int(table.length[category]))
                    if category == 16 && precision == 16 { continue }
                    let extra = d > 0 ? d : d + (1 << Int32(category)) - 1
                    writer.write(UInt32(extra) & ((UInt32(1) << UInt32(category)) - 1), category)
                }
            }
        }
        writer.bytes += writer.finish()
        writer.bytes += [0xFF, 0xD9]
        return writer.bytes
    }
}
