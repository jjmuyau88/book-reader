import CoreGraphics
import Foundation

public enum PDFZoomAction: Equatable, Sendable {
    case zoomIn
    case zoomOut
    case fitToView
    case setScale(CGFloat)
}

public struct PDFZoomCommand: Equatable, Sendable {
    public let id: UInt64
    public let action: PDFZoomAction

    public init(id: UInt64, action: PDFZoomAction) {
        self.id = id
        self.action = action
    }
}

public enum PDFZoomMath {
    public static let minScale: CGFloat = 0.25
    public static let maxScale: CGFloat = 5.0
    public static let stops: [CGFloat] = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0, 4.0, 5.0]
    public static let presets: [CGFloat] = [0.75, 1.0, 1.25, 1.5, 2.0, 3.0]

    public static func clamp(_ scale: CGFloat) -> CGFloat {
        min(max(scale, minScale), maxScale)
    }

    public static func nextZoomInScale(from current: CGFloat) -> CGFloat {
        let epsilon: CGFloat = 0.02
        if let next = stops.first(where: { $0 > current + epsilon }) {
            return next
        }
        return maxScale
    }

    public static func nextZoomOutScale(from current: CGFloat) -> CGFloat {
        let epsilon: CGFloat = 0.02
        if let prev = stops.last(where: { $0 < current - epsilon }) {
            return prev
        }
        return minScale
    }

    public static func percentageString(for scale: CGFloat) -> String {
        "\(Int((clamp(scale) * 100).rounded()))%"
    }
}
