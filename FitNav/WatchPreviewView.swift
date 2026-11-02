import SwiftUI

/// Draws the packed watch data the same way the watch does (north-up, start in the middle),
/// so the route can be checked on the phone before sending.
struct WatchPreviewView: View {
    let route: WatchRoute
    @State private var metersAcross: Double = 600

    var body: some View {
        VStack(spacing: 16) {
            Text("Bản đồ trên đồng hồ").font(.headline)
            Canvas { context, size in
                draw(in: &context, size: size)
            }
            .frame(width: 260, height: 260)
            .background(Color.black)
            .clipShape(Circle())
            .overlay(Circle().stroke(Color.gray.opacity(0.5), lineWidth: 6))

            HStack {
                Text("Gần").font(.caption)
                Slider(value: $metersAcross, in: 200...3000)
                Text("Xa").font(.caption)
            }
            .padding(.horizontal, 32)

            Text("\(route.route.count) điểm lộ trình · \(route.turns.count) chỗ rẽ · \(route.roads.count) đoạn đường")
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

        for road in route.roads where !road.major {
            context.stroke(path(road.points), with: .color(Color(white: 0.35)), lineWidth: 2)
        }
        for road in route.roads where road.major {
            context.stroke(path(road.points), with: .color(Color(white: 0.55)), lineWidth: 4)
        }
        let routePath = path(route.route)
        context.stroke(routePath, with: .color(Color(red: 0.05, green: 0.28, blue: 0.63)),
                       style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round))
        context.stroke(routePath, with: .color(Color(red: 0.16, green: 0.6, blue: 1.0)),
                       style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))

        for turn in route.turns where turn.at < route.route.count && turn.direction != "arrive" {
            let c = point(route.route[turn.at])
            context.fill(Path(ellipseIn: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)), with: .color(.white))
        }
        if let last = route.route.last {
            let c = point(last)
            context.stroke(Path(ellipseIn: CGRect(x: c.x - 8, y: c.y - 8, width: 16, height: 16)),
                           with: .color(.green), lineWidth: 4)
        }
        context.fill(Path(ellipseIn: CGRect(x: center.x - 7, y: center.y - 7, width: 14, height: 14)),
                     with: .color(.white))
        context.fill(Path(ellipseIn: CGRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10)),
                     with: .color(Color(red: 0.16, green: 0.6, blue: 1.0)))
    }
}
