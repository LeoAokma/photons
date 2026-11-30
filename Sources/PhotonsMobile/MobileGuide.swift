#if os(iOS)
import PhotonsWorkspaceUI

enum MobileGuideSteps {
    static let quickStart: [TourStep] = [
        .init("quickstart.welcome",target: "workspace.toolbar"),
        .init("quickstart.import",target: "workspace.import"),
        .init("quickstart.browse",target: "workspace.grid"),
        .init("quickstart.stitch",target: "workspace.grid"),
        .init("workspace.export",fallback: "workspace.toolbar"),
        .init("quickstart.help",target: "workspace.help"),
        .init("settings.ipad.entry",target: "workspace.settings")
    ]
    static let panoramaControlTargets: Set<String> = ["panorama.camera","panorama.positions","panorama.coordinates","panorama.guidance","panorama.perspective","panorama.alignment","panorama.solve","panorama.lcc"]
    static func panorama(shift: Bool) -> [TourStep] {
        var steps: [TourStep] = [.init("panorama.preview"),.init("panorama.histogram",fallback: "panorama.preview"),.init("panorama.hdr"),.init("panorama.controls")]
        steps += (shift ? ["camera","positions","coordinates","guidance"] : ["perspective"])
            .map { .init("panorama.\($0)",fallback: "panorama.controls") }
        steps += [.init("panorama.alignment",fallback: "panorama.controls"),.init("panorama.solve",fallback: "panorama.controls"),
                  .init(shift ? "panorama.lcc" : "panorama.perspectiveLCC",target: "panorama.lcc",fallback: "panorama.controls"),
                  .init("panorama.tone",fallback: "panorama.preview"),.init("panorama.export")]
        return steps
    }
    static func workspace(grid: Bool) -> [TourStep] {
        var steps: [TourStep] = [.init(grid ? "workspace.grid" : "workspace.canvas")]
        if !grid {
            steps += [.init("workspace.zoom",fallback: "workspace.canvas"),.init("workspace.navigation",fallback: "workspace.canvas")]
        }
        steps += ["library","gridMode","singleMode","help","import","hdr","panorama","tools","inspector","export","settings"]
            .map { .init("workspace.\($0)",fallback: "workspace.toolbar") }
        return steps
    }
}
#endif
