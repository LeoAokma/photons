import Foundation
import PhotonsPanorama

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for lens in ["43xl-2i", "43xl-iiic", "60xl-2i"] {
    let url = URL(fileURLWithPath:"Sources/PhotonsPanorama/Profiles/\(lens)-cfv100c.photonslcc")
    let profile = try LCCProfileStore().load(LCCProfileCodec.summary(at:url).id)
    for orientation in profile.orientations {
        let field = try LCCCorrectionField(profile:profile, orientation:orientation)
        let xmin = Int(floor(field.bounds.minX))-1, xmax = Int(ceil(field.bounds.maxX))+1
        let ymin = Int(floor(field.bounds.minY))-1, ymax = Int(ceil(field.bounds.maxY))+1
        let nx = (xmax-xmin)*2+1, ny = (ymax-ymin)*2+1
        var values = [Float](); values.reserveCapacity(nx*ny*3)
        for iy in 0..<ny { for ix in 0..<nx {
            let p = CGPoint(x:Double(xmin)+Double(ix)*0.5, y:Double(ymin)+Double(iy)*0.5)
            let g = field.gain(at:p) ?? SIMD3<Double>(repeating:.nan)
            values += [Float(log2(g.x)),Float(log2(g.y)),Float(log2(g.z))]
        }}
        let prefix = "\(lens)-\(orientation.rawValue)"
        try values.withUnsafeBytes { Data($0) }.write(to:output.appendingPathComponent(prefix+".f32"))
        try JSONEncoder().encode([xmin,ymin,nx,ny]).write(to:output.appendingPathComponent(prefix+".json"))
    }
}
