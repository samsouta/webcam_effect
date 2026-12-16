import CoreGraphics
import Foundation
import ImageIO

struct AnimationFrames {
    private let frames: [CGImage]
    private let framesPerSecond: Double

    init(at directory: URL, count: Int, framesPerSecond: Double, thumbnailSize: Int) throws {
        self.framesPerSecond = framesPerSecond
        frames = try (1...count).map { index in
            let file = directory.appendingPathComponent(String(format: "frame_%03d.png", index))
            return try Self.load(file, thumbnailSize: thumbnailSize)
        }
    }

    var duration: Double { Double(frames.count) / framesPerSecond }

    func frame(at time: Double) -> CGImage {
        let frame = min(Double(frames.count - 1), max(0, time * framesPerSecond))
        return frames[Int(frame)]
    }

    static func load(_ url: URL, thumbnailSize: Int) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: thumbnailSize
              ] as CFDictionary) else {
            throw EffectResourcesError.missingAsset(url.lastPathComponent)
        }
        return image
    }
}

struct ItachiArtwork {
    static let bundled = Result { try ItachiArtwork() }
    let crows: AnimationFrames
    let blood: AnimationFrames
    let iris: CGImage

    private init() throws {
        guard let resources = Bundle.module.resourceURL else { throw EffectResourcesError.missingArt }
        let crowDirectory = resources.appendingPathComponent("itachi_crow_vanish_60_frames")
            .appendingPathComponent("frames")
        crows = try AnimationFrames(at: crowDirectory, count: 60, framesPerSecond: 24, thumbnailSize: 540)
        let bloodDirectory = resources.appendingPathComponent("blood_animation_24_frames")
        blood = try AnimationFrames(at: bloodDirectory, count: 24, framesPerSecond: 24, thumbnailSize: 192)
        iris = try AnimationFrames.load(resources.appendingPathComponent("sharingan-eye.png"), thumbnailSize: 128)
    }
}
