import CoreImage
import Foundation
#if os(iOS)
import ImageIO
import PhotonsLocalization
import UniformTypeIdentifiers
#endif

extension RAWDecoder {
    /// Only the macOS IIQ fallback changes the input to Apple's development pipeline.
    public static func developmentFilter(for url: URL) throws -> CIRAWFilter? {
        let native = CIRAWFilter(imageURL: url)
        #if os(macOS)
        if IIQBayer.accepts(url) {
            if let native, native.nativeSize.width > 0, native.nativeSize.height > 0,
               let output = native.outputImage {
                guard let geometry = IIQGeometry.read(url) else { return native }
                let rotation = sourceOrientation(of: url)
                let expected = rotation.uprightSize(width: geometry.width, height: geometry.height)
                if native.orientation.rawValue == rotation.rawValue,
                   output.extent.size == CGSize(width: expected.width, height: expected.height) { return native }
                // A preview-sized or sideways native output cannot serve as the full RAW.
            }
            let data = try IIQImageCache.shared.withImageURL(for: url) {
                try Data(contentsOf: $0, options: .alwaysMapped)
            }
            // A running render owns its mapping even after a library switch unlinks the file.
            guard let filter = CIRAWFilter(imageData: data, identifierHint: "com.adobe.raw-image"),
                  filter.nativeSize.width > 0, filter.nativeSize.height > 0 else { throw IIQBayer.failure("iiq.bayer", url) }
            return filter
        }
        #elseif os(iOS)
        if IIQGeometry.accepts(url) {
            // Some unsupported IIQs expose only a TIFF/JPEG preview. iPad has
            // no macOS Bayer helper. Only a full native RAW can enter the graph.
            let unsupported = NSError(domain: "Photons.IIQ", code: 2,
                userInfo: [NSLocalizedDescriptionKey: L10n.tr("iiq.nativeUnavailable", url.lastPathComponent)])
            guard let native, !native.supportedDecoderVersions.isEmpty,
                  native.nativeSize.width.isFinite, native.nativeSize.height.isFinite,
                  native.nativeSize.width > 0, native.nativeSize.height > 0 else { throw unsupported }
            if let geometry = IIQGeometry.read(url) {
                guard native.nativeSize == CGSize(width: geometry.width, height: geometry.height),
                      let rotation = CGImagePropertyOrientation(rawValue: UInt32(sourceOrientation(of: url).rawValue))
                else { throw unsupported }
                // Tell Core Image the sensor orientation before requesting pixels.
                // Applying another transform to outputImage would rotate it twice.
                native.orientation = rotation
                guard native.orientation == rotation else { throw unsupported }
            } else {
                // Older Phase One layouts may be known only to the system decoder.
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let identifier = CGImageSourceGetType(source),
                      UTType(identifier as String)?.conforms(to: .rawImage) == true else { throw unsupported }
            }
            let orientation = ImageOrientation(exifOrDefault: Int(native.orientation.rawValue))
            let size = native.nativeSize
            let expected = orientation.exchangesDimensions ? CGSize(width: size.height, height: size.width) : size
            guard native.outputImage?.extent.size == expected else { throw unsupported }
            return native
        }
        #endif
        return native
    }
}

#if os(macOS)
import CryptoKit
import Darwin

extension IIQBayer {
    /// Separate directory locks for image conversions and gray plates also coordinate helper workers.
    static func withDirectoryLock<T>(_ directory: URL, _ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fd = open(directory.path, O_RDONLY)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            if errno != EINTR { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        }
        return try body()
    }
}

public final class IIQImageCache: @unchecked Sendable {
    public static let shared: IIQImageCache = {
        let fm = FileManager.default
        let base = Bundle.main.executableURL?.lastPathComponent == "xctest"
            ? fm.temporaryDirectory.appendingPathComponent("photons-iiq-tests-\(ProcessInfo.processInfo.processIdentifier)")
            : fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return IIQImageCache(root: base.appendingPathComponent("Photons/IIQ/images-v1", isDirectory: true))
    }()
    let root: URL
    private let state = NSLock()
    private var library: URL?
    private var members = Set<URL>()
    init(root: URL) { self.root = root }

    private func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The catalog has opened successfully. Reopening the same library (including after relaunch)
    /// keeps its folder. Only this dedicated namespace contains disposable conversion files.
    public func activate(library url: URL) {
        let library = url.standardizedFileURL
        state.lock()
        if self.library == library { state.unlock(); return }
        self.library = library
        members.removeAll()
        state.unlock()
        do {
            try IIQBayer.withDirectoryLock(root) {
                let fm = FileManager.default
                let keep = digest(library.path)
                for item in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                    where item.lastPathComponent != keep {
                    try fm.removeItem(at: item)
                }
                let active = root.appendingPathComponent(keep)
                try fm.createDirectory(at: active, withIntermediateDirectories: true)
                // A terminated converter may have left its staging directory in the active library.
                for item in try fm.contentsOfDirectory(at: active, includingPropertiesForKeys: nil)
                    where item.pathExtension != "dng" {
                    try fm.removeItem(at: item)
                }
            }
        } catch { NSLog("IIQ cache switch: %@", error.localizedDescription) }
    }

    /// An already queued job from the previous catalog can finish, but cannot fill the new cache.
    public func register(_ source: URL, library url: URL) {
        state.lock(); defer { state.unlock() }
        if library == url.standardizedFileURL { members.insert(source.standardizedFileURL) }
    }

    public func withImageURL<T>(for source: URL, _ body: (URL) throws -> T) throws -> T {
        try IIQBayer.withDirectoryLock(root) {
            let fm = FileManager.default
            let library = state.withLock { members.contains(source.standardizedFileURL) ? self.library : nil }
            if let library {
                let folder = root.appendingPathComponent(digest(library.path))
                if fm.fileExists(atPath: folder.path) {
                    let attr = try fm.attributesOfItem(atPath: source.path)
                    let identity = "\(source.standardizedFileURL.path)|\(attr[.systemFileNumber] ?? "")|\(attr[.size] ?? "")|\((attr[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
                    let dng = folder.appendingPathComponent(digest(identity) + ".dng")
                    if fm.fileExists(atPath: dng.path) {
                        // Older conversions may have lost the IIQ rotation. Replace only
                        // stale entries, leaving any mapping held by a live render intact.
                        if let value = RAWDecoder.imageIOOrientation(of: source), ImageOrientation(exif: value) != nil,
                           RAWDecoder.imageIOOrientation(of: dng) != value {
                            try fm.removeItem(at: dng)
                            try IIQBayer.convert(source, to: dng)
                        }
                    } else {
                        try IIQBayer.convert(source, to: dng)
                    }
                    return try body(dng)
                }
            }

            // Standalone exports and retired jobs have no owning library.
            let dng = root.appendingPathComponent("standalone.dng")
            if fm.fileExists(atPath: dng.path) { try fm.removeItem(at: dng) }
            defer { try? fm.removeItem(at: dng) }
            try IIQBayer.convert(source, to: dng)
            return try body(dng)
        }
    }
}
#endif
