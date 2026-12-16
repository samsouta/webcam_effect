import CoreImage
import CoreVideo

struct SubjectMask {
    let image: CIImage
    let bounds: CGRect
    let points: [CGPoint]
    let coverage: Double

    init?(buffer: CVPixelBuffer, videoBounds: CGRect, selecting point: CGPoint? = nil) {
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard width > 0, height > 0, CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent8
        else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let bytes = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let label: UInt8?
        if let point {
            let x = min(width - 1, max(0, Int(point.x * CGFloat(width))))
            let y = min(height - 1, max(0, Int((1 - point.y) * CGFloat(height))))
            let selected = bytes[y * rowBytes + x]
            guard selected != 0 else { return nil }
            label = selected
            var mask = Data(count: width * height)
            mask.withUnsafeMutableBytes { (result: UnsafeMutableRawBufferPointer) in
                let destination = result.bindMemory(to: UInt8.self)
                for y in 0..<height {
                    for x in 0..<width {
                        destination[y * width + x] = bytes[y * rowBytes + x] == selected ? 255 : 0
                    }
                }
            }
            let raw = CIImage(bitmapData: mask, bytesPerRow: width, size: CGSize(width: width, height: height),
                              format: .L8, colorSpace: nil)
            image = FrameCompositor.softenedMask(raw, to: videoBounds)
        } else {
            label = nil
            image = FrameCompositor.softenedMask(CIImage(cvPixelBuffer: buffer, options: [.colorSpace: NSNull()]),
                                                 to: videoBounds)
        }

        var points: [CGPoint] = []
        var count = 0
        var leastX = CGFloat(1), leastY = CGFloat(1), mostX = CGFloat(0), mostY = CGFloat(0)
        let stride = label == nil ? 4 : 2
        for y in Swift.stride(from: 0, to: height, by: stride) {
            for x in Swift.stride(from: 0, to: width, by: stride) {
                count += 1
                let sample = bytes[y * rowBytes + x]
                guard label.map({ sample == $0 }) ?? (sample > 122) else { continue }
                let point = CGPoint(x: (CGFloat(x) + 0.5) / CGFloat(width),
                                    y: 1 - (CGFloat(y) + 0.5) / CGFloat(height))
                leastX = min(leastX, point.x)
                leastY = min(leastY, point.y)
                mostX = max(mostX, point.x)
                mostY = max(mostY, point.y)
                points.append(CGPoint(x: point.x * videoBounds.width, y: point.y * videoBounds.height))
            }
        }
        coverage = Double(points.count) / Double(max(1, count))
        bounds = points.isEmpty ? .zero : CGRect(x: leastX, y: leastY, width: mostX - leastX, height: mostY - leastY)
        self.points = points
    }

    func isUsable(for target: EffectSubject) -> Bool {
        switch target {
        case .person: coverage >= 0.025 && bounds.width > 0.035 && bounds.height > 0.10
        case .object: coverage >= 0.0007 && bounds.width > 0.015 && bounds.height > 0.015
        }
    }
}
