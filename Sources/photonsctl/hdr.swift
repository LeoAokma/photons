import Foundation
import PhotonsCore
import PhotonsHDRMerge

// MARK: - photonsctl hdr merge

func cmdHDR(_ a: Args) throws {
    guard let sub = a.positional.first else {
        die("hdr needs a subcommand: merge")
    }
    guard sub == "merge" else {
        die("hdr needs a subcommand: merge")
    }
    let deghostRaw = a.value("--deghost") ?? "none"
    guard let deghost = HDRMergeDeghost(rawValue: deghostRaw) else {
        die("--deghost must be none, low, medium or high")
    }
    guard a.positional.count >= 2 else {
        die("hdr merge <out.dng> <input> [<input> ...]")
    }
    let outURL = URL(fileURLWithPath: (a.positional[1] as NSString).expandingTildeInPath)
    guard outURL.pathExtension.lowercased() == "dng" else {
        die("hdr merge output must end in .dng")
    }
    let inputPaths = Array(a.positional.dropFirst(2))
    guard inputPaths.count >= 2 else {
        die("hdr merge needs at least 2 inputs")
    }
    guard inputPaths.count <= 32 else {
        die("hdr merge supports at most 32 inputs")
    }
    let inputURLs = inputPaths.map {
        URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath)
    }
    let fm = FileManager.default
    for input in inputURLs {
        guard fm.fileExists(atPath: input.path) else {
            die("no such input: \(input.path)")
        }
        guard input.pathExtension.lowercased() == "dng" else {
            die("hdr merge input must end in .dng: \(input.path)")
        }
        if input.standardizedFileURL == outURL.standardizedFileURL {
            die("output must not overwrite an input: \(input.path)")
        }
    }

    var options = HDRMergeEngineOptions()
    options.deghost = deghost
    options.align = !a.has("--no-align")

    let result = try HDRMergePipeline.merge(
        inputURLs,
        outputDirectory: outURL.deletingLastPathComponent(),
        options: options,
        progress: { line in
            note("hdr       \(line)")
        })

    let finalURL: URL
    if result.output.standardizedFileURL == outURL.standardizedFileURL {
        finalURL = result.output
    } else {
        do {
            if fm.fileExists(atPath: outURL.path) {
                _ = try fm.replaceItemAt(outURL, withItemAt: result.output)
            } else {
                try fm.moveItem(at: result.output, to: outURL)
            }
            finalURL = outURL
        } catch {
            die("无法写入 \(outURL.path)（检查目录权限）")
        }
    }

    note("output      \(finalURL.path)")
    note("canvas      \(result.width) x \(result.height)")
    note("frames      \(result.frameCount)")
    note("reference   \(result.reference.lastPathComponent)")
    note("metadata    \(result.metadataFrom.lastPathComponent)")
    note("deghost     \(deghost.rawValue)")
    note("align       \(options.align ? "on" : "off")")
    let evs = result.exposureEV.map { String(format: "%.2f", $0) }.joined(separator: ", ")
    note("ev          \(evs)")
    note("dng         \(finalURL.path)")
}
