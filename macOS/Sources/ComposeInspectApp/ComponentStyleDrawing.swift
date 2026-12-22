import ComposeInspectCore
import SwiftUI

enum ComponentStyleDrawing {
    // Layers run outside in. A later content clip cannot change an already painted background.
    static func outlineShapes(style: ComponentStyle?, bounds: CGRect) -> [ComponentStyle.Shape] {
        var shapes: [ComponentStyle.Shape] = []
        for layer in style?.layers ?? [] where layer.bounds == bounds && layer.unsupported == nil {
            guard layer.kind == "clip" || layer.kind == "background" else { continue }
            if let shape = layer.shape, ["rounded", "cut", "path"].contains(shape.kind),
               !shapes.contains(shape) {
                shapes.append(shape)
            }
            if layer.kind == "background" { break }
        }
        return shapes
    }

    static func cornerSummary(for node: InspectorNode) -> String? {
        guard let style = node.style, style.density > 0 else { return nil }
        let shapes = outlineShapes(style: style, bounds: node.selectionBounds)
        guard let shape = shapes.first(where: { $0.kind == "rounded" }) else { return nil }
        let pixels = [shape.topLeft, shape.topRight, shape.bottomLeft, shape.bottomRight]
        guard pixels.contains(where: { $0 > 0 }) else { return nil }
        let values = pixels.map { ($0 / style.density).formatted(.number.precision(.fractionLength(0...2))) }
        if values.allSatisfy({ $0 == values[0] }) { return values[0] + " dp" }
        return "左上 \(values[0]) · 右上 \(values[1]) dp\n左下 \(values[2]) · 右下 \(values[3]) dp"
    }

    static func outline(in rect: CGRect, shapes: [ComponentStyle.Shape], scale: CGFloat) -> Path {
        var result: Path?
        for shape in shapes {
            let layer = path(in: rect, shape: shape, scale: scale)
            if let previous = result {
                result = previous.intersection(layer)
            } else {
                // Scroll clips may extend past the viewport to accommodate shadows.
                result = rect.contains(layer.boundingRect) ? layer : Path(rect).intersection(layer)
            }
        }
        return result ?? Path(rect)
    }

    static func outline(for node: InspectorNode, in rect: CGRect, scale: CGFloat) -> Path {
        outline(in: rect, shapes: outlineShapes(style: node.style, bounds: node.selectionBounds), scale: scale)
    }

    static func path(in rect: CGRect, shape: ComponentStyle.Shape?, scale: CGFloat) -> Path {
        guard let shape else { return Path(rect) }
        if shape.kind == "path", let commands = shape.commands {
            var path = Path()
            for command in commands {
                let values = command.coordinates
                func point(_ index: Int) -> CGPoint {
                    CGPoint(x: rect.minX + values[index] * rect.width, y: rect.minY + values[index + 1] * rect.height)
                }
                switch (command.verb, values.count) {
                case ("Move", 2): path.move(to: point(0))
                case ("Line", 2): path.addLine(to: point(0))
                case ("Quadratic", 4): path.addQuadCurve(to: point(2), control: point(0))
                case ("Cubic", 6): path.addCurve(to: point(4), control1: point(0), control2: point(2))
                case ("Close", 0): path.closeSubpath()
                default: return Path(rect)
                }
            }
            return shape.evenOdd == true ? path.normalized(eoFill: true) : path
        }
        if shape.kind == "cut" {
            let tl = shape.topLeft * scale, tr = shape.topRight * scale
            let bl = shape.bottomLeft * scale, br = shape.bottomRight * scale
            return Path { path in
                path.move(to: CGPoint(x: rect.minX + tl, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + tr))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - br))
                path.addLine(to: CGPoint(x: rect.maxX - br, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.minX + bl, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - bl))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + tl))
                path.closeSubpath()
            }
        }
        guard shape.kind == "rounded" else { return Path(rect) }
        return UnevenRoundedRectangle(topLeadingRadius: shape.topLeft * scale,
            bottomLeadingRadius: shape.bottomLeft * scale, bottomTrailingRadius: shape.bottomRight * scale,
            topTrailingRadius: shape.topRight * scale, style: .circular).path(in: rect)
    }
}
