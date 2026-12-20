import Foundation
import CryptoKit

// Repository encryption and per-build activation use independent keys.
let names = FilmStock.inventory
let fm = FileManager.default
func require(_ condition: Bool, _ message: String) throws {
    if !condition { throw NSError(domain: "FilmPack", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}

// Store one authenticated archive per stock. Adding a stock does not rewrite
// unrelated ciphertext or require storing the calibration key in the app.
func vault(_ action: String, directory: URL, source: URL) throws {
    let seal = action == "seal-inputs"
    let restore = action == "restore-inputs"
    let keyDir = fm.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Photons Studio/BuildKeys")
    let keyURL = keyDir.appendingPathComponent("FilmVault.key")
    if seal {
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: keyURL.path) {
            let existing = try fm.contentsOfDirectory(atPath: directory.path)
            try require(!existing.contains { $0.hasSuffix(".pfp") }, "Restore the existing FilmVault.key first")
            try fm.createDirectory(at: keyDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try SymmetricKey(size: .bits256).withUnsafeBytes {
                try Data($0).write(to: keyURL, options: .withoutOverwriting)
            }
        }
    }
    try require(fm.fileExists(atPath: keyURL.path), "Install the private FilmVault.key in the Studio BuildKeys directory")
    let bytes = try Data(contentsOf: keyURL)
    try require(bytes.count == 32, "Invalid FilmVault key length")
    let key = SymmetricKey(data: bytes)
    var recovered = [String: Data]()
    var additions = [URL: Data]()
    for stock in FilmStock.allCases {
        let archive = directory.appendingPathComponent(stock.rawValue + ".pfp")
        if seal && !fm.fileExists(atPath: archive.path) {
            let tables = try Dictionary(uniqueKeysWithValues: stock.tableNames.map { name in
                (name, try Data(contentsOf: source.appendingPathComponent(name)))
            })
            additions[archive] = try FilmResourcePack(tables: tables, key: key).serialized()
        }
        let data = try additions[archive] ?? Data(contentsOf: archive)
        let pack = try FilmResourcePack.read(data, expected: Set(stock.tableNames))
        try require(pack.validKey(bytes), "Incorrect FilmVault.key for \(stock.rawValue)")
        for name in stock.tableNames {
            let table = try pack.open(name, using: key)
            try require(table.starts(with: (name.hasSuffix(".mtf") ? "MTF1" : "FL01").utf8), "Invalid table \(name)")
            let url = source.appendingPathComponent(name)
            if !restore || fm.fileExists(atPath: url.path) {
                try require(try Data(contentsOf: url) == table, "Local input differs from archive: \(name)")
            }
            recovered[name] = table
        }
    }
    let revision = FilmResourcePack.contentRevision(recovered)
    try require(revision == FilmResourcePack.betaRevision, "Unexpected calibration digest \(revision)")
    // Authenticate the complete set before writing anything. Never overwrite local work.
    for (url, data) in additions {
        try data.write(to: url, options: .withoutOverwriting)
    }
    if restore {
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        for (name, table) in recovered {
            let url = source.appendingPathComponent(name)
            if !fm.fileExists(atPath: url.path) {
                try table.write(to: url, options: .withoutOverwriting)
            }
        }
    }
    print("Verified \(recovered.count) source tables, revision \(revision.prefix(12))")
}

func run() throws {
    let args = CommandLine.arguments
    if args.count == 4 && ["seal-inputs", "restore-inputs", "verify-inputs"].contains(args[1]) {
        return try vault(args[1], directory: URL(fileURLWithPath: args[2]), source: URL(fileURLWithPath: args[3]))
    }
    try require(args.count == 4 && ["beta", "verify"].contains(args[1]),
                "Usage: film-pack beta|verify APP ORIGINAL_FILM_DIRECTORY")
    let app = URL(fileURLWithPath: args[2], isDirectory: true).standardizedFileURL
    let source = URL(fileURLWithPath: args[3], isDirectory: true).standardizedFileURL
    try require(app.pathExtension == "app", "Expected a staged application")
    let mac = fm.fileExists(atPath: app.appendingPathComponent("Contents/Info.plist").path)
    let resources = mac ? app.appendingPathComponent("Contents/Resources") : app
    let target = resources.appendingPathComponent("Photons_PhotonsCore.bundle")
        .appendingPathComponent(mac ? "Contents/Resources/FilmData" : "FilmData")
    let actual = target.resolvingSymlinksInPath().path + "/"
    let inputs = source.resolvingSymlinksInPath().path + "/"
    try require(actual.hasPrefix(app.resolvingSymlinksInPath().path + "/") &&
                !actual.hasPrefix(inputs) && !inputs.hasPrefix(actual), "Refusing to modify the input directory")
    let packURL = target.appendingPathComponent(FilmResourcePack.fileName)
    let ticket = resources.appendingPathComponent(FilmResourcePack.ticketName)
    let tables = try Dictionary(uniqueKeysWithValues: names.map { name -> (String, Data) in
        let data = try Data(contentsOf: source.appendingPathComponent(name))
        try require(data.starts(with: (name.hasSuffix(".mtf") ? "MTF1" : "FL01").utf8), "Invalid table \(name)")
        return (name, data)
    })
    if args[1] == "beta" {
        try require(fm.fileExists(atPath: target.path), "Missing app FilmData directory")
        let key = SymmetricKey(size: .bits256)
        let pack = try FilmResourcePack(tables: tables, key: key)
        // Allow only the pinned Studio calibration for this build.
        try require(pack.revision == FilmResourcePack.betaRevision, "Calibration does not match this build")
        try pack.serialized().write(to: packURL, options: .atomic)
        try key.withUnsafeBytes { try Data($0).write(to: ticket, options: .atomic) }
        // Atomic replacement can retain the previous mode on incremental Xcode builds.
        for url in [packURL, ticket] {
            try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        }
        for name in names {
            let file = target.appendingPathComponent(name)
            if fm.fileExists(atPath: file.path) { try fm.removeItem(at: file) }
        }
    }
    let pack = try FilmResourcePack.read(Data(contentsOf: packURL), expected: names)
    let bytes = try Data(contentsOf: ticket)
    try require(pack.validKey(bytes) && pack.revision == FilmResourcePack.betaRevision, "Unexpected auto-activation pack")
    let key = SymmetricKey(data: bytes)
    for (name, table) in tables {
        try require(try pack.open(name, using: key) == table, "Round-trip failed for \(name)")
    }
    let files = try fm.subpathsOfDirectory(atPath: app.path)
    try require(!files.contains { ["film", "mtf"].contains(($0 as NSString).pathExtension.lowercased()) },
                "Unencrypted film tables found in app")
    print("Verified \(FilmStock.allCases.count) colour tables and \(names.count - FilmStock.allCases.count) MTF tables, revision \(pack.revision.prefix(12))")
}
do { try run() } catch {
    FileHandle.standardError.write(Data("Film packaging failed: \(error.localizedDescription)\n".utf8))
    exit(1)
}
