import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit
import Vision

/// Where a receipt image came from, which decides how much cleaning it needs.
nonisolated enum Capture: Sendable {
    /// From the document camera, which already found the edges and cropped.
    case scan(UIImage)
    /// A photo that may show the table around the receipt.
    case photo(UIImage)
    /// Already digital, such as a PDF page; kept as is.
    case digital(UIImage)
}

/// Makes a receipt look like a clean digital copy: cropped to the paper, flat, white, and crisp.
nonisolated enum ReceiptCleaner {
    private static let context = CIContext()

    static func clean(_ capture: Capture) -> UIImage {
        switch capture {
        case .digital(let image): return image
        case .scan(let image): return process(image, findEdges: false)
        case .photo(let image): return process(image, findEdges: true)
        }
    }

    private static func process(_ image: UIImage, findEdges: Bool) -> UIImage {
        guard let cgImage = image.cgImage else { return image }
        var output = CIImage(cgImage: cgImage).oriented(CGImagePropertyOrientation(image.imageOrientation))
        if findEdges { output = cropped(output) }
        output = whitened(output)
        guard let result = context.createCGImage(output, from: output.extent) else { return image }
        return UIImage(cgImage: result)
    }

    /// Finds the receipt's four corners and flattens it, so a tilted photo reads like a scan.
    private static func cropped(_ image: CIImage) -> CIImage {
        // Bright edges mean the image is already just the receipt, such as a screenshot.
        let e = image.extent, strip: CGFloat = 0.04
        let edges = [
            CGRect(x: e.minX, y: e.minY, width: e.width, height: e.height * strip),
            CGRect(x: e.minX, y: e.maxY - e.height * strip, width: e.width, height: e.height * strip),
            CGRect(x: e.minX, y: e.minY, width: e.width * strip, height: e.height),
            CGRect(x: e.maxX - e.width * strip, y: e.minY, width: e.width * strip, height: e.height),
        ]
        if edges.allSatisfy({ averageColor(of: image, in: $0).min()! > 0.8 }) { return image }
        guard let paper = corners(of: image) else { return image }
        let size = image.extent.size
        let center = CGPoint(x: (paper.topLeft.x + paper.bottomRight.x) / 2, y: (paper.topLeft.y + paper.bottomRight.y) / 2)
        // Pull each corner slightly inward so no sliver of the table survives along the edges.
        func point(_ p: CGPoint) -> CGPoint {
            let inset = CGPoint(x: p.x + (center.x - p.x) * 0.02, y: p.y + (center.y - p.y) * 0.02)
            return CGPoint(x: image.extent.minX + inset.x * size.width, y: image.extent.minY + inset.y * size.height)
        }
        let filter = CIFilter.perspectiveCorrection()
        filter.inputImage = image
        filter.topLeft = point(paper.topLeft)
        filter.topRight = point(paper.topRight)
        filter.bottomLeft = point(paper.bottomLeft)
        filter.bottomRight = point(paper.bottomRight)
        return filter.outputImage ?? image
    }

    /// The paper's corners, from the document detector or, failing that, the most receipt-like rectangle.
    private static func corners(of image: CIImage) -> VNRectangleObservation? {
        let document = VNDetectDocumentSegmentationRequest()
        let rectangle = VNDetectRectanglesRequest()
        rectangle.minimumAspectRatio = 0.1
        rectangle.maximumAspectRatio = 1
        rectangle.minimumSize = 0.2
        rectangle.quadratureTolerance = 30
        rectangle.minimumConfidence = 0.6
        try? VNImageRequestHandler(ciImage: image).perform([document, rectangle])
        let found = (document.results ?? []).filter { $0.confidence > 0.5 } + (rectangle.results ?? [])
        // Ignore small finds, such as a logo, and finds that are the whole frame, which crop nothing.
        // Paper is brighter than the photo as a whole. The document detector can return the dark table beside a receipt,
        // and does so for the same photo on its second and later runs.
        func brightness(_ rect: CGRect) -> CGFloat { averageColor(of: image, in: rect).reduce(0, +) / 3 }
        let overall = brightness(image.extent)
        return found.first { paper in
            let area = abs((paper.topRight.x - paper.bottomLeft.x) * (paper.topRight.y - paper.bottomLeft.y))
            let box = VNImageRectForNormalizedRect(paper.boundingBox, Int(image.extent.width), Int(image.extent.height))
                .offsetBy(dx: image.extent.minX, dy: image.extent.minY)
            return area > 0.08 && area < 0.97 && brightness(box.insetBy(dx: box.width * 0.2, dy: box.height * 0.2)) > overall
        }
    }

    /// Low warmth, bright, high contrast: the paper turns neutral white and the ink dark, like a screenshot.
    private static func whitened(_ image: CIImage) -> CIImage {
        // Scale each color so the paper's own tint becomes white. This removes warm indoor light.
        let paper = averageColor(of: image, in: image.extent.insetBy(dx: image.extent.width * 0.1, dy: image.extent.height * 0.1))
        func gain(_ channel: CGFloat) -> CGFloat { min(max(0.96 / max(channel, 0.01), 1), 2.5) }
        let balance = CIFilter.colorMatrix()
        balance.inputImage = image
        balance.rVector = CIVector(x: gain(paper[0]), y: 0, z: 0, w: 0)
        balance.gVector = CIVector(x: 0, y: gain(paper[1]), z: 0, w: 0)
        balance.bVector = CIVector(x: 0, y: 0, z: gain(paper[2]), w: 0)

        let cooler = CIFilter.temperatureAndTint()
        cooler.inputImage = balance.outputImage
        cooler.neutral = CIVector(x: 6500, y: 0)
        cooler.targetNeutral = CIVector(x: 7000, y: 0)

        let controls = CIFilter.colorControls()
        controls.inputImage = cooler.outputImage
        controls.brightness = 0.04
        controls.contrast = 1.3
        controls.saturation = 0.5

        return (controls.outputImage ?? image).cropped(to: image.extent)
    }

    /// Red, green, and blue from 0 to 1, averaged over `rect`.
    private static func averageColor(of image: CIImage, in rect: CGRect) -> [CGFloat] {
        let average = CIFilter.areaAverage()
        average.inputImage = image
        average.extent = rect
        var pixel = [UInt8](repeating: 0, count: 4)
        if let output = average.outputImage {
            context.render(output, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        }
        return pixel.prefix(3).map { CGFloat($0) / 255 }
    }
}

nonisolated extension CGImagePropertyOrientation {
    init(_ orientation: UIImage.Orientation) {
        switch orientation {
        case .up: self = .up
        case .upMirrored: self = .upMirrored
        case .down: self = .down
        case .downMirrored: self = .downMirrored
        case .left: self = .left
        case .leftMirrored: self = .leftMirrored
        case .right: self = .right
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}
