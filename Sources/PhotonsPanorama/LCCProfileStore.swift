import PhotonsLocalization
import Foundation
import CryptoKit
import Compression

/// A versioned single-file container: small JSON catalog header + binary property list,
/// losslessly compressed with LZFSE. SHA-256 covers both header and uncompressed payload.
/// Measured Float32 cells round-trip bit-for-bit. It contains no RAW files or source paths.
public enum LCCProfileCodec {
    private static let magic=Data("PHLCC002".utf8)
    private static let oldMagic=Data("PHLCC001".utf8)
    private static let maximumBytes=256*1024*1024
    public static func encode(_ profile:LCCLensProfile) throws -> Data {
        try profile.validate()
        let e=PropertyListEncoder();e.outputFormat = .binary
        let payload=try e.encode(transformed(profile,decode:false)), header=try JSONEncoder().encode(LCCProfileSummary(profile))
        guard payload.count<=maximumBytes,header.count<=65536 else { throw PanoramaFailure(L10n.tr("1a2fca964681")) }
        let compressed=try (payload as NSData).compressed(using:.lzfse) as Data
        var result=magic
        for size in [header.count,payload.count] { var n=UInt32(size).littleEndian;withUnsafeBytes(of:&n) { result.append(contentsOf:$0) } }
        result.append(contentsOf:SHA256.hash(data:header+payload));result.append(header);result.append(compressed)
        return result
    }
    /// Reversible per-channel Float32 bit-pattern deltas and byte-plane shuffle. This improves
    /// compression of smooth calibration grids without quantizing a single measured value.
    private static func transformed(_ original:LCCLensProfile,decode:Bool)->LCCLensProfile {
        func bytes(_ data:Data,channels:Int)->Data {
            guard channels>0,data.count%4==0 else {return data}
            let count=data.count/4;var output=Data(count:data.count),previous=[UInt32](repeating:0,count:channels)
            data.withUnsafeBytes { source in output.withUnsafeMutableBytes { target in
                let src=source.bindMemory(to:UInt8.self),dst=target.bindMemory(to:UInt8.self)
                for i in 0..<count {
                    let c=i%channels
                    if decode {
                        let z=UInt32(src[i]) | UInt32(src[count+i])<<8 | UInt32(src[2*count+i])<<16 | UInt32(src[3*count+i])<<24
                        let delta=(z>>1) ^ (0 &- (z&1)),value=previous[c] &+ delta;previous[c]=value
                        for b in 0..<4 {dst[i*4+b]=UInt8(truncatingIfNeeded:value>>UInt32(b*8))}
                    } else {
                        let value=UInt32(littleEndian:source.loadUnaligned(fromByteOffset:i*4,as:UInt32.self))
                        let delta=value &- previous[c];previous[c]=value
                        let z=(delta<<1) ^ UInt32(bitPattern:Int32(bitPattern:delta)>>31)
                        for b in 0..<4 {dst[b*count+i]=UInt8(truncatingIfNeeded:z>>UInt32(b*8))}
                    }
                }
            }}
            return output
        }
        func grid(_ original:LCCMeasurementGrid)->LCCMeasurementGrid {
            var g=original;g.values=bytes(g.values,channels:g.channels.count)
            if let e=g.standardError {g.standardError=bytes(e,channels:g.channels.count)};return g
        }
        var result=original
        for i in result.captures.indices {
            result.captures[i].grid=grid(result.captures[i].grid)
            if let g=result.captures[i].renderGrid {result.captures[i].renderGrid=grid(g)}
        }
        return result
    }
    private static func lengths(_ data:Data) throws -> (header:Int,payload:Int) {
        guard data.count>=48,(data.prefix(8)==magic || data.prefix(8)==oldMagic) else { throw PanoramaFailure(L10n.tr("2bf1caca5511")) }
        let h=data.withUnsafeBytes { Int(UInt32(littleEndian:$0.loadUnaligned(fromByteOffset:8,as:UInt32.self))) }
        let n=data.withUnsafeBytes { Int(UInt32(littleEndian:$0.loadUnaligned(fromByteOffset:12,as:UInt32.self))) }
        guard (1...65536).contains(h),(1...maximumBytes).contains(n) else { throw PanoramaFailure(L10n.tr("d11ed0770c8f")) }
        return (h,n)
    }
    public static func decode(_ data:Data) throws -> LCCLensProfile {
        let l=try lengths(data)
        guard data.count>48+l.header,data.count<=maximumBytes+65584 else { throw PanoramaFailure(L10n.tr("38a335e41104")) }
        let header=data.subdata(in:48..<48+l.header), compressed=data.subdata(in:48+l.header..<data.count)
        var payload=Data(count:l.payload)
        let count=payload.withUnsafeMutableBytes { dst in compressed.withUnsafeBytes { src in
            compression_decode_buffer(dst.bindMemory(to:UInt8.self).baseAddress!,l.payload,
                                      src.bindMemory(to:UInt8.self).baseAddress!,compressed.count,nil,COMPRESSION_LZFSE)
        }}
        guard count==l.payload,Data(SHA256.hash(data:header+payload))==data.subdata(in:16..<48) else {
            throw PanoramaFailure(L10n.tr("968cb9104ff5"))
        }
        var profile=try PropertyListDecoder().decode(LCCLensProfile.self,from:payload)
        if data.prefix(8)==magic {profile=transformed(profile,decode:true)}
        try profile.validate()
        guard try JSONDecoder().decode(LCCProfileSummary.self,from:header)==LCCProfileSummary(profile) else {
            throw PanoramaFailure(L10n.tr("8615cf543f0a"))
        }
        profile.resolveLegacyEndStops()
        profile.resolveLegacySensorGeometry()
        return profile
    }
    public static func summary(at url:URL) throws -> LCCProfileSummary {
        let handle=try FileHandle(forReadingFrom:url);defer { try? handle.close() }
        guard let prefix=try handle.read(upToCount:48) else { throw PanoramaFailure(L10n.tr("4fb3133ed0ee")) }
        let l=try lengths(prefix)
        guard let header=try handle.read(upToCount:l.header),header.count==l.header else { throw PanoramaFailure(L10n.tr("05bc388feca5")) }
        var summary=try JSONDecoder().decode(LCCProfileSummary.self,from:header)
        guard !summary.name.isEmpty,!summary.variants.isEmpty,summary.captureCount<=256 else { throw PanoramaFailure(L10n.tr("93604323ed6f")) }
        summary.resolveLegacySensorGeometry()
        return summary
    }
}

public struct LCCProfileCatalog {
    public var profiles: [LCCProfileSummary]
    public var issues: [String]
}
public struct LCCProfileStore {
    private static let writeLock = NSLock()
    // Exact, superseded factory revisions. User-edited copies keep their own calibration.
    // The size check avoids reading an entire calibration on each catalog refresh.
    private static let supersededSamples = [
        7_969_152: "508a7db927b11e66ce9ee8a3b918ecd4da77c418aa1dc363427d06ad7f63a1fe",
        7_518_981: "f17da6bd97b3d8ac3e963b20175b25801fd06cc801af2fa86c951d3377326c71",
        42_229_536: "496fb9c3a0d19bee994b26ae0d64d76c35e1ff22aae945af2c1f0778310a50c2",
        42_229_618: "d25fa4a33a1fc7fbd45849b29799362535b7abf80b3e1279411861dac509cd41",
        3_702_535: "b99a41830f51423cde2fff5409c83b1e42bd3a1e6c2b488c76f7593ce344de27"
    ]
    // The import command re-encodes a profile. Match its decoded contents so a different
    // plist/JSON key order cannot strand a tester on the original calibration.
    private static let originalIQ4Profiles = [
        "60xl-iq4-150mp": ("APO-Digitar 60XL 5440", "c562e4bfabd78e177aaa35389269980be15b523c571496efda797e97dc8af35c"),
        "43xl-iq4-150mp": ("APO-digitar 43XL 5440", "3e5953c43e3c7577e782a34546486cd12e6e621dd748783f8e84e5110ec58bb4"),
        "90n-iq4-150mp": ("APO-digitar 90N 5440", "0f1e23e47a08c9518d42ac7193706218f3a8b5da004e1e363f643388c49980f0")
    ]
    private static func isSuperseded(_ file: URL, sample: String) throws -> Bool {
        if let (name, digest) = originalIQ4Profiles[sample] {
            guard let summary = try? LCCProfileCodec.summary(at: file), summary.aperture == nil,
                  summary.name == name else { return false }
            let profile = try LCCProfileCodec.decode(Data(contentsOf: file, options: .mappedIfSafe))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return SHA256.hash(data: try encoder.encode(profile)).map { String(format: "%02x", $0) }.joined() == digest
        }
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              let digest = supersededSamples[size] else { return false }
        return SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined() == digest
    }

    private static let creationExampleName = "60xl-2i-cfv100c"
    public static var creationExampleURL: URL? {
        Bundle.module.url(forResource: creationExampleName, withExtension: "photonslcc", subdirectory: "Profiles")
    }

    private static let bundledSamples = [
        (LCCLensProfile.builtInID, "43xl-iiic-cfv100c"),
        (LCCEndStopCalibration.lens80ID, "80n-cfv100c"),
        (UUID(uuidString: "6F1A26C1-F461-44CA-A05D-CAD1CCA9DEDF")!, "43xl-2i-cfv100c"),
        (UUID(uuidString: "38E4F9D9-5984-485C-AD18-41A843094A10")!, creationExampleName),
        (UUID(uuidString: "5AB9D0D2-4FAE-4727-9BBC-956124FDAB49")!, "105-apo-sironar-digital-cfv100c"),
        (UUID(uuidString: "1324F825-CAE8-4D19-96C8-DF0DB88DD2AF")!, "120aa-cfv100c"),
        (UUID(uuidString: "DEE978A6-D990-42A4-885A-FFA3912DD06C")!, "120n-cfv100c"),
        (UUID(uuidString: "7CB9B641-FBFE-4E3D-8EBF-E07BEDD25B27")!, "43xl-iq4-150mp"),
        (UUID(uuidString: "D10D0052-3853-40F7-9F7A-46310D413C20")!, "60xl-iq4-150mp"),
        (UUID(uuidString: "DEE5AED3-96B7-4C16-BE2C-3967F2F9359C")!, "90n-iq4-150mp"),
        (UUID(uuidString: "02BFF9EE-13F3-44A7-A50E-B35D4671FBA1")!, "120n-iq4-150mp"),
    ]

    public let directory: URL
    public init(directory:URL? = nil) {
        self.directory=directory ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
            .appendingPathComponent("Photons/LensProfiles",isDirectory:true)
    }
    public func url(for id:UUID)->URL { directory.appendingPathComponent(id.uuidString.lowercased()+".photonslcc") }
    public func installBundledProfile() throws {
        Self.writeLock.lock(); defer { Self.writeLock.unlock() }
        for (id, name) in Self.bundledSamples {
            let target = url(for: id)
            let installed = FileManager.default.fileExists(atPath: target.path)
            if installed, try !Self.isSuperseded(target, sample: name) { continue }
            guard let source = Bundle.module.url(forResource: name, withExtension: "photonslcc", subdirectory: "Profiles") else {
                throw PanoramaFailure(L10n.tr("a76334bd19b7"))
            }
            let bytes = try Data(contentsOf: source)
            guard try LCCProfileCodec.decode(bytes).id == id else { throw PanoramaFailure(L10n.tr("5b744aed063f")) }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let staged = directory.appendingPathComponent(UUID().uuidString + ".tmp")
            defer { try? FileManager.default.removeItem(at: staged) }
            try bytes.write(to: staged)
            if installed {
                _ = try FileManager.default.replaceItemAt(target, withItemAt: staged)
                continue
            }
            do { try FileManager.default.moveItem(at: staged, to: target) }
            catch CocoaError.fileWriteFileExists { continue }
        }
    }
    public func catalog()->LCCProfileCatalog {
        guard FileManager.default.fileExists(atPath:directory.path) else { return .init(profiles:[],issues:[]) }
        do {
            let files=try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil)
                .filter { $0.pathExtension=="photonslcc" }
            var profiles:[LCCProfileSummary]=[],issues:[String]=[]
            for file in files {
                do {
                    let p=try LCCProfileCodec.summary(at:file)
                    guard file.lastPathComponent==url(for:p.id).lastPathComponent else { throw PanoramaFailure(L10n.tr("0c807b983a78")) }
                    profiles.append(p)
                } catch { issues.append("\(file.lastPathComponent)：\(error.localizedDescription)") }
            }
            profiles.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return .init(profiles:profiles,issues:issues)
        } catch { return .init(profiles:[],issues:[error.localizedDescription]) }
    }
    public func load(_ id:UUID) throws -> LCCLensProfile {
        let u=url(for:id)
        let size=try u.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
        guard size>0,size<=256*1024*1024+65584 else { throw PanoramaFailure(L10n.tr("8c7ee4e7adb6")) }
        let profile=try LCCProfileCodec.decode(Data(contentsOf:u))
        guard profile.id==id else { throw PanoramaFailure(L10n.tr("848d4385ac80")) }
        return profile
    }
    @discardableResult public func save(_ profile:LCCLensProfile) throws -> URL {
        Self.writeLock.lock(); defer { Self.writeLock.unlock() }
        return try write(profile)
    }
    /// Apply only the fields the editor changed to the latest version of the calibration.
    public func updateMetadata(of original: LCCLensProfile, name: String, aperture: Double?, notes: String) throws -> LCCLensProfile {
        Self.writeLock.lock(); defer { Self.writeLock.unlock() }
        var current = try load(original.id)
        if name != original.name { current.name = name }
        if aperture != original.aperture { current.aperture = aperture }
        if notes != original.notes { current.notes = notes }
        try write(current)
        return current
    }
    @discardableResult private func write(_ profile: LCCLensProfile) throws -> URL {
        let data = try LCCProfileCodec.encode(profile)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = url(for: profile.id)
        try data.write(to: target, options: .atomic)
        return target
    }
    /// Identity belongs to a calibration, not to its lens/back name or capture body.
    /// Keep an imported revision alongside the local one without changing archived references.
    @discardableResult public func importProfile(_ profile:LCCLensProfile,keepingBoth:Bool) throws -> LCCProfileSummary {
        try profile.validate()
        var imported=profile
        if keepingBoth && FileManager.default.fileExists(atPath:url(for:profile.id).path) {
            // Older bundled samples infer their capture body from the fixed ID.
            imported.cameraBody=LCCProfileSummary(profile).calibrationBody
            imported.id=UUID()
            let names=Set(catalog().profiles.map(\.name)),base=String(profile.name.prefix(180))
            var number=2
            while names.contains("\(base) · \(number)") {number += 1}
            imported.name="\(base) · \(number)"
        }
        try save(imported)
        return LCCProfileSummary(imported)
    }
}
