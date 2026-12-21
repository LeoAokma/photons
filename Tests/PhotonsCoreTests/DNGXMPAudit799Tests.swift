import XCTest
import Foundation
@testable import PhotonsCore

/// 799 — undo must restore a DNG byte for byte when the first write reused tag 700's slot.
final class DNGXMPAudit799Tests: XCTestCase {

    private func journal() -> DNGXMPJournal {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dngxmp-audit799-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return DNGXMPJournal(directory: dir)
    }

    private func le16(_ v: UInt16) -> [UInt8] {
        [UInt8(v & 0xff), UInt8((v >> 8) & 0xff)]
    }

    private func le32(_ v: UInt32) -> [UInt8] {
        [UInt8(v & 0xff), UInt8((v >> 8) & 0xff),
         UInt8((v >> 16) & 0xff), UInt8((v >> 24) & 0xff)]
    }

    /// Minimal little-endian TIFF/DNG with one padded tag-700 packet. Large padding makes the
    /// first write reuse the slot; tiny padding makes it take the append path.
    private func makeDNG(packetPadding: Int) throws -> (url: URL, bytes: Data) {
        let xml = "<?xpacket begin=\"\u{FEFF}\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>\n"
            + "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">\n"
            + "<rdf:Description rdf:about=\"\" xmlns:crs=\"http://ns.adobe.com/camera-raw-settings/1.0/\" crs:Exposure2012=\"+0.50\"/>\n"
            + "</rdf:RDF></x:xmpmeta>\n<?xpacket end=\"w\"?>\n"
        let packet = Data(xml.utf8) + Data(repeating: 0x20, count: packetPadding)
        let payloadOffset: UInt32 = 8 + 2 + 12 + 4

        var data = Data()
        data.append(contentsOf: [0x49, 0x49])          // II
        data.append(contentsOf: le16(42))
        data.append(contentsOf: le32(8))               // IFD0 at 8
        data.append(contentsOf: le16(1))               // one entry
        data.append(contentsOf: le16(700))             // XMP
        data.append(contentsOf: le16(1))               // BYTE
        data.append(contentsOf: le32(UInt32(packet.count)))
        data.append(contentsOf: le32(payloadOffset))
        data.append(contentsOf: le32(0))               // next IFD
        data.append(packet)

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("dngxmp-audit799-\(UUID().uuidString).dng")
        try data.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return (url, data)
    }

    func testUndoAfterFirstWriteSlotReuseRestoresOriginalBytes() throws {
        let (url, original) = try makeDNG(packetPadding: 4096)
        let j = journal()
        let document = #"{"schemaVersion":12,"light":{"exposure":0.75}}"#

        let outcome = try DNGXMP.writeDocument(document, to: url, journal: j)
        XCTAssertTrue(outcome.reusedSlot, "first write should reuse the padded tag-700 slot")
        XCTAssertEqual(outcome.appendedBytes, 0)
        XCTAssertEqual(try DNGXMP.documentString(at: url), document)
        XCTAssertNotEqual(try Data(contentsOf: url), original, "the write changed the slot payload")

        try DNGXMP.undo(at: url, journal: j)
        XCTAssertEqual(try Data(contentsOf: url), original,
                       "undo must restore the overwritten tag-700 payload byte for byte")
        XCTAssertNil(try DNGXMP.documentString(at: url))
    }

    func testUndoAfterAppendFirstWriteStillRestoresHeader() throws {
        let (url, original) = try makeDNG(packetPadding: 0)
        let j = journal()
        let document = #"{"schemaVersion":12,"light":{"exposure":0.75}}"#

        let outcome = try DNGXMP.writeDocument(document, to: url, journal: j)
        XCTAssertFalse(outcome.reusedSlot, "no padding: the first write must append")
        XCTAssertGreaterThan(outcome.appendedBytes, 0)
        try DNGXMP.undo(at: url, journal: j)
        XCTAssertNil(try DNGXMP.documentString(at: url))
        let restored = try TIFFFile(Data(contentsOf: url))
        XCTAssertEqual(Data(restored.headerBytes), Data(original.prefix(8)))
    }
}
