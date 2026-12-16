import Metal

/// 626/633 — `rgba16Float` readback straight into `[Float16]`: no intermediate `[UInt8]`, no
/// per-element `Float16(bitPattern:)` pass, and no zero-fill of the destination before the
/// driver overwrites every byte. The texture's bytes *are* the half-float bits.
enum HalfFloatReadback {
    static func read(_ texture: MTLTexture) throws -> [Float16] {
        guard texture.pixelFormat == .rgba16Float else {
            throw RenderError.executeFailed(
                "readback: unsupported decode for pixel format \(texture.pixelFormat.rawValue)")
        }
        let w = texture.width, h = texture.height
        let count = w * h * 4
        let bytesPerRow = w * 4 * MemoryLayout<Float16>.size
        if texture.storageMode != .private {
            return Array<Float16>(unsafeUninitializedCapacity: count) { buffer, initializedCount in
                texture.getBytes(buffer.baseAddress!,
                                 bytesPerRow: bytesPerRow,
                                 from: MTLRegionMake2D(0, 0, w, h),
                                 mipmapLevel: 0)
                initializedCount = count
            }
        }
        let alignedRow = (bytesPerRow + 255) & ~255
        guard let queue = texture.device.makeCommandQueue(),
              let staging = texture.device.makeBuffer(length: alignedRow * h,
                                                      options: .storageModeShared),
              let cb = queue.makeCommandBuffer(),
              let blit = cb.makeBlitCommandEncoder() else {
            throw RenderError.commandBufferFailed
        }
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0,
                  sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: staging, destinationOffset: 0,
                  destinationBytesPerRow: alignedRow,
                  destinationBytesPerImage: alignedRow * h)
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        if let err = cb.error { throw RenderError.executeFailed(err.localizedDescription) }
        let source = staging.contents().assumingMemoryBound(to: UInt8.self)
        return Array<Float16>(unsafeUninitializedCapacity: count) { buffer, initializedCount in
            let destination = UnsafeMutableRawPointer(buffer.baseAddress!)
                .assumingMemoryBound(to: UInt8.self)
            for row in 0..<h {
                memcpy(destination + row * bytesPerRow, source + row * alignedRow, bytesPerRow)
            }
            initializedCount = count
        }
    }
}
