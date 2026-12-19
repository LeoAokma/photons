#if os(macOS)
import CoreImage
import Foundation
import PhotonsLocalization

/// Mac-only adapter. The helper writes an uncompressed single-plane CFA in IFD0.
public enum IIQBayer {
    public static func accepts(_ url: URL) -> Bool {
        url.pathExtension.caseInsensitiveCompare("iiq") == .orderedSame
    }

    static func failure(_ key: String, _ url: URL) -> NSError {
        NSError(domain: "Photons.IIQ", code: 1,
                userInfo: [NSLocalizedDescriptionKey: L10n.tr(key, url.lastPathComponent)])
    }

    private static func helper(for source: URL) throws -> URL {
        let bundle = Bundle.main
        var candidates = [URL]()
        if let resources = bundle.resourceURL {
            candidates.append(resources.appendingPathComponent("bin/dnglab"))
        }
        if let executable = bundle.executableURL {
            candidates.append(executable.deletingLastPathComponent().appendingPathComponent("dnglab"))
        }
        // Standalone acceptance tools have no app resources. Packaged applications and
        // workers always use their signed bundle, including when launched from a shell.
        if bundle.executableURL?.lastPathComponent == "xctest" || !bundle.bundleURL.pathComponents.contains(where: { $0.hasSuffix(".app") }),
           let path = ProcessInfo.processInfo.environment["PHOTONS_IIQ_HELPER"] {
            candidates.append(URL(fileURLWithPath: path))
        }
        guard let url = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) })
        else { throw failure("iiq.helper", source) }
        return url
    }

    static let plateDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("Photons-IIQ-LCC-v1", isDirectory: true)

    private static func clearPlateDirectory() throws {
        let fm = FileManager.default
        for file in try fm.contentsOfDirectory(at: plateDirectory, includingPropertiesForKeys: nil) {
            try fm.removeItem(at: file)
        }
    }

    public static func discardAbandonedPlate() {
        guard FileManager.default.fileExists(atPath: plateDirectory.path) else { return }
        do { try withDirectoryLock(plateDirectory) { try clearPlateDirectory() } }
        catch { NSLog("IIQ gray-plate cleanup: %@", error.localizedDescription) }
    }

    /// All LCC windows share one slot. The lease covers reading and measuring the plate.
    public static func withTemporaryPlate<T>(_ source: URL, _ body: (URL) throws -> T) throws -> T {
        try withDirectoryLock(plateDirectory) {
            try clearPlateDirectory()
            let dng = plateDirectory.appendingPathComponent("plate.dng")
            try convert(source, to: dng)
            defer { try? FileManager.default.removeItem(at: dng) }
            return try body(dng)
        }
    }

    /// Both the input copy and unpublished output live in a private directory. Inherited
    /// sandbox helpers can read this copy even for security-scoped external originals.
    static func convert(_ source: URL, to destination: URL) throws {
        let fm = FileManager.default
        let work = destination.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let input = work.appendingPathComponent("input.iiq")
        let output = work.appendingPathComponent("bayer.dng")
        let process = Process()
        process.executableURL = try helper(for: source)
        try fm.copyItem(at: source, to: input)
        process.arguments = ["convert", "-c", "uncompressed", "--embed-raw", "false",
                             "--dng-thumbnail", "false", "--dng-preview", "false", input.path, output.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let data = try? Data(contentsOf: output, options: .alwaysMapped),
              let tiff = try? TIFFFile(data), tiff.littleEndian else { throw failure("iiq.convert", source) }
        let entries = tiff.allEntries()
        func inline(_ tag: UInt16, type: UInt16, count: UInt32, bytes: [UInt8]) -> Bool {
            entries.contains { $0.tag == tag && $0.type == type && $0.count == count && $0.raw.starts(with: bytes) }
        }
        guard inline(262, type: 3, count: 1, bytes: [35, 128]), // PhotometricInterpretation = CFA
              inline(259, type: 3, count: 1, bytes: [1, 0]),
              inline(258, type: 3, count: 1, bytes: [16, 0]),
              inline(277, type: 3, count: 1, bytes: [1, 0]),
              inline(33421, type: 3, count: 2, bytes: [2, 0, 2, 0]),
              entries.contains(where: { $0.tag == 33422 && $0.type == 1 && $0.count == 4 && $0.raw.sorted() == [0,1,1,2] })
        else { throw failure("iiq.bayer", source) }
        // IQ4 stores the camera rotation outside the standard TIFF tag. ImageIO reads
        // it from the IIQ, but dnglab 0.8.0 can write Orientation=1 for the same CFA.
        if let value = RAWDecoder.imageIOOrientation(of: input), let orientation = ImageOrientation(exif: value) {
            try writeOrientation(orientation, to: output, tiff: tiff)
        }
        try fm.moveItem(at: output, to: destination)
    }

    /// Only touch the inline SHORT in the unpublished helper output. The Bayer planes
    /// stay in sensor order for both Core Image and the camera-space LCC reader.
    static func writeOrientation(_ orientation: ImageOrientation, to output: URL, tiff: TIFFFile) throws {
        guard tiff.littleEndian, let index = tiff.allEntries().firstIndex(where: {
            $0.tag == 274 && $0.type == 3 && $0.count == 1
        }) else { throw failure("iiq.bayer", output) }
        let offset = Int(tiff.ifd0) + 2 + index * 12 + 8
        guard tiff.u16(offset) != UInt16(orientation.rawValue) else { return }
        let file = try FileHandle(forWritingTo: output)
        defer { try? file.close() }
        try file.seek(toOffset: UInt64(offset))
        try file.write(contentsOf: Data([UInt8(orientation.rawValue), 0]))
    }
}
#endif
