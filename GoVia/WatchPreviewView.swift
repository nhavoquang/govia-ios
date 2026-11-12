import SwiftUI

/// Draws the packed watch data the same way the watch does (north-up, start in the middle),
/// so the route can be checked on the phone before sending.
struct WatchPreviewView: View {
    let route: WatchRoute
    @State private var metersAcross: Double = 600

    var body: some View {
        VStack(spacing: 16) {
            Text(L("Bản đồ trên đồng hồ", "Map on the watch")).font(.headline)
            Canvas { context, size in
                draw(in: &context, size: size)
            }
            .frame(width: 260, height: 260)
            .background(Color.black)
            .clipShape(Circle())
            .overlay(Circle().stroke(Color.gray.opacity(0.5), lineWidth: 6))

            HStack {
                Text(L("Gần", "Near")).font(.caption)
                Slider(value: $metersAcross, in: 200...3000)
                Text(L("Xa", "Far")).font(.caption)
            }
            .padding(.horizontal, 32)

            Text(L("\(route.route.count) điểm lộ trình · \(route.turns.count) chỗ rẽ · \(route.roads.count) đoạn đường", "\(route.route.count) route points · \(route.turns.count) turns · \(route.roads.count) road pieces"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let scale = size.width / metersAcross
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        func point(_ p: [Int]) -> CGPoint {
            CGPoint(x: center.x + CGFloat(p[0]) * scale, y: center.y - CGFloat(p[1]) * scale)
        }
        func path(_ pts: [[Int]]) -> Path {
            var path = Path()
            guard let first = pts.first else { return path }
            path.move(to: point(first))
            for p in pts.dropFirst() { path.addLine(to: point(p)) }
            return path
        }

        // Same look as the watch: water, roads by class, route with casing, labels.
        let water = Color(red: 0.055, green: 0.165, blue: 0.247)
        for ring in route.water {
            var p = path(ring)
            p.closeSubpath()
            context.fill(p, with: .color(water))
        }
        let roadStyle: [(Color, CGFloat)] = [
            (Color(red: 0.165, green: 0.192, blue: 0.22), 2),
            (Color(red: 0.227, green: 0.267, blue: 0.302), 3),
            (Color(red: 0.337, green: 0.388, blue: 0.431), 5),
            (Color(red: 0.478, green: 0.533, blue: 0.58), 7),
        ]
        for cls in 0...3 {
            for road in route.roads where road.cls == cls {
                context.stroke(path(road.points), with: .color(roadStyle[cls].0),
                               style: StrokeStyle(lineWidth: roadStyle[cls].1, lineCap: .round, lineJoin: .round))
            }
        }
        let teal = Color(red: 0.086, green: 0.702, blue: 0.604)
        let routePath = path(route.route)
        context.stroke(routePath, with: .color(Color(red: 0.043, green: 0.431, blue: 0.549)),
                       style: StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round))
        context.stroke(routePath, with: .color(teal),
                       style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))

        for turn in route.turns where turn.at < route.route.count && turn.direction != "arrive" {
            let c = point(route.route[turn.at])
            context.fill(Path(ellipseIn: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)), with: .color(.white))
        }
        for label in route.names.prefix(8) {
            guard label.path.count >= 2 else { continue }
            let a = point(label.path[0]), b = point(label.path[label.path.count - 1])
            var angle = atan2(b.y - a.y, b.x - a.x)
            if angle > .pi / 2 { angle -= .pi } else if angle < -.pi / 2 { angle += .pi }
            let mid = point(label.path[label.path.count / 2])
            var ctx = context
            ctx.translateBy(x: mid.x, y: mid.y)
            ctx.rotate(by: .radians(Double(angle)))
            ctx.draw(Text(label.name).font(.system(size: 8)).foregroundColor(Color(white: 0.8)), at: .zero)
        }
        if let last = route.route.last {
            let c = point(last)
            context.fill(Path(ellipseIn: CGRect(x: c.x - 8, y: c.y - 8, width: 16, height: 16)), with: .color(.white))
            context.fill(Path(ellipseIn: CGRect(x: c.x - 5, y: c.y - 5, width: 10, height: 10)), with: .color(teal))
        }
        context.fill(Path(ellipseIn: CGRect(x: center.x - 7, y: center.y - 7, width: 14, height: 14)),
                     with: .color(.white))
        context.fill(Path(ellipseIn: CGRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10)),
                     with: .color(teal))
    }
}
