import Foundation

extension DigitalBack {
    /// Legacy profiles stored the already-oriented nominal dimensions in millimetres.
    fileprivate func replacingNominal(width oldWidth: Double, height oldHeight: Double) -> CGSize? {
        switch (oldWidth, oldHeight) {
        case (54, 40): return CGSize(width: width, height: height)
        case (40, 54): return CGSize(width: height, height: width)
        default: return nil
        }
    }
}

extension LCCLensProfile {
    mutating func resolveLegacySensorGeometry() {
        guard sensorGeometryVersion == nil, let back = DigitalBack.identify(camera) else { return }
        sensorGeometryVersion = 1
        for i in captures.indices {
            var capture = captures[i]
            guard let size = back.replacingNominal(width: capture.sensorWidth, height: capture.sensorHeight) else { continue }
            let xScale = size.width / capture.sensorWidth, yScale = size.height / capture.sensorHeight
            func scaled(_ original: LCCMeasurementGrid) -> LCCMeasurementGrid {
                var grid = original
                grid.x = original.x.map { $0 * xScale }
                grid.y = original.y.map { $0 * yScale }
                return grid
            }
            capture.grid = scaled(capture.grid)
            capture.renderGrid = capture.renderGrid.map(scaled)
            capture.sensorWidth = size.width
            capture.sensorHeight = size.height
            captures[i] = capture
            // The edge-selection signature includes the original millimetre coordinates.
            measuredOverlapSelections = nil
        }
    }
}

extension LCCProfileSummary {
    mutating func resolveLegacySensorGeometry() {
        guard sensorGeometryVersion == nil, let back = DigitalBack.identify(camera) else { return }
        sensorGeometryVersion = 1
        for i in variants.indices {
            if let size = back.replacingNominal(width: variants[i].sensorWidth, height: variants[i].sensorHeight) {
                variants[i].sensorWidth = size.width
                variants[i].sensorHeight = size.height
            }
        }
    }
}

extension PanoramaManifest {
    mutating func resolveLegacySensorGeometry() {
        // Unlike calibration files, panorama frames recorded which preset supplied the size.
        let presetNames = ["Manual: 54 × 40 (use actual back dimensions)", "手动：54 × 40（按实际后背尺寸）"]
        for i in frames.indices {
            guard let old = frames[i].sensor, presetNames.contains(old.source),
                  let back = DigitalBack.identify(frames[i].camera),
                  let size = back.replacingNominal(width: old.width, height: old.height) else { continue }
            frames[i].sensor = SensorSize(width: size.width, height: size.height, source: back.title)
            if let footprint = frames[i].nativeFootprintMM {
                // Native composites used a single pitch derived from the long edge.
                let pitchRatio = back.width / max(old.width, old.height)
                frames[i].nativeFootprintMM = CGSize(width: footprint.width * pitchRatio, height: footprint.height * pitchRatio)
            }
        }
    }
}
