import SwiftUI

/// Modern dark-glass turn-by-turn banner (primary maneuver + upcoming "Next" pill) shown at the top
/// of the iPhone map during active navigation.
struct NavTopTurnBanner: View {
    var turn: RouteTurn?
    var nextTurn: RouteTurn?
    var distanceMeters: Double
    var fallbackDestination: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Theme.teal.opacity(0.20))
                        .frame(width: 54, height: 54)
                    Image(systemName: Self.turnSymbol(turn?.direction ?? "straight"))
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(Theme.teal)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(NavModel.distanceText(max(0, distanceMeters)))
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .monospacedDigit()
                    Text(primaryInstruction)
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color(red: 0.08, green: 0.11, blue: 0.15).opacity(0.92))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Theme.teal.opacity(0.35), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.28), radius: 14, y: 6)

            if let next = nextTurn, !next.street.isEmpty || next.direction != "straight" {
                HStack(spacing: 8) {
                    Text(L("Tiếp theo", "Then"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.68))
                    Image(systemName: Self.turnSymbol(next.direction))
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Theme.teal)
                    Text(next.street.isEmpty ? Self.turnPhrase(next.direction) : next.street)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color(red: 0.10, green: 0.13, blue: 0.18).opacity(0.88))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
            }
        }
    }

    private var primaryInstruction: String {
        guard let turn else {
            return fallbackDestination.isEmpty ? L("Tiếp tục theo lộ trình", "Follow the route") : fallbackDestination
        }
        let phrase = Self.turnPhrase(turn.direction)
        if turn.direction == "arrive" {
            return turn.street.isEmpty ? phrase : L("Đến \(turn.street)", "Arrive at \(turn.street)")
        }
        if turn.street.isEmpty { return phrase }
        return L("\(phrase) vào \(turn.street)", "\(phrase) onto \(turn.street)")
    }

    static func turnSymbol(_ dir: String) -> String {
        switch dir {
        case "left": return "arrow.turn.up.left"
        case "sharp_left": return "arrow.uturn.left"
        case "right": return "arrow.turn.up.right"
        case "sharp_right": return "arrow.uturn.right"
        case "uturn": return "arrow.uturn.down"
        case "arrive": return "flag.checkered"
        default: return "arrow.up"
        }
    }

    static func turnPhrase(_ dir: String) -> String {
        switch dir {
        case "left": return L("Rẽ trái", "Turn left")
        case "sharp_left": return L("Ngoặt trái", "Sharp left")
        case "right": return L("Rẽ phải", "Turn right")
        case "sharp_right": return L("Ngoặt phải", "Sharp right")
        case "uturn": return L("Quay đầu", "Make a U-turn")
        case "arrive": return L("Đến nơi", "Arrive")
        default: return L("Đi thẳng", "Continue straight")
        }
    }
}

/// Left-side live HUD during iPhone navigation: speedometer, circular speed limit sign,
/// and upcoming road alert pill (traffic light, speed camera, school, market, hospital, area).
struct NavLeftHudColumn: View {
    var speedKmh: Int
    var speedLimit: Int
    var alert: UpcomingRoadAlert?

    private var isOverSpeed: Bool {
        speedLimit > 0 && speedKmh > speedLimit + 5
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                // Live speedometer box
                VStack(spacing: -2) {
                    Text("\(speedKmh)")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(isOverSpeed ? Color.white : Color.primary)
                    Text("km/h")
                        .font(.system(size: 9, weight: .semibold, design: .rounded))
                        .foregroundStyle(isOverSpeed ? Color.white.opacity(0.85) : Color.secondary)
                }
                .frame(width: 54, height: 54)
                .background(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .fill(isOverSpeed ? Color.red : Color(.systemBackground).opacity(0.92))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .strokeBorder(isOverSpeed ? Color.white.opacity(0.4) : Color.primary.opacity(0.12), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.18), radius: 8, y: 3)

                // Red-ring speed limit badge
                if speedLimit > 0 {
                    ZStack {
                        Circle()
                            .fill(isOverSpeed ? Color(red: 1.0, green: 0.90, blue: 0.55) : Color.white)
                            .frame(width: 50, height: 50)
                        Circle()
                            .strokeBorder(Color(red: 0.88, green: 0.16, blue: 0.16), lineWidth: 4.5)
                            .frame(width: 50, height: 50)
                        Text("\(speedLimit)")
                            .font(.system(size: 19, weight: .heavy, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(Color.black)
                    }
                    .shadow(color: .black.opacity(0.20), radius: 8, y: 3)
                }
            }

            if let alert {
                HStack(alignment: .top, spacing: 8) {
                    alertIcon(alert.kind)
                        .frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(alert.title)
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(NavModel.distanceText(Double(alert.distanceMeters)))
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(alertTint(alert.kind))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: 185, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(.systemBackground).opacity(0.94))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(alertTint(alert.kind).opacity(0.45), lineWidth: 1.2)
                )
                .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.82), value: alert)
    }

    @ViewBuilder
    private func alertIcon(_ kind: UpcomingRoadAlert.Kind) -> some View {
        switch kind {
        case .speedCamera:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.red)
                .frame(width: 28, height: 28)
                .background(Color.yellow.opacity(0.28), in: Circle())
        case .trafficLight:
            VStack(spacing: 2) {
                Circle().fill(.red).frame(width: 5, height: 5)
                Circle().fill(.yellow).frame(width: 5, height: 5)
                Circle().fill(.green).frame(width: 5, height: 5)
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
            .background(Color(white: 0.14), in: Capsule())
        case .school:
            Image(systemName: "graduationcap.fill")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.orange)
                .frame(width: 28, height: 28)
                .background(Color.orange.opacity(0.16), in: Circle())
        case .hospital:
            Image(systemName: "cross.case.fill")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.red)
                .frame(width: 28, height: 28)
                .background(Color.red.opacity(0.15), in: Circle())
        case .market:
            Image(systemName: "bag.fill")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.purple)
                .frame(width: 28, height: 28)
                .background(Color.purple.opacity(0.15), in: Circle())
        case .residential:
            Image(systemName: "house.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.teal)
                .frame(width: 28, height: 28)
                .background(Theme.teal.opacity(0.16), in: Circle())
        }
    }

    private func alertTint(_ kind: UpcomingRoadAlert.Kind) -> Color {
        switch kind {
        case .speedCamera: return .red
        case .trafficLight: return .orange
        case .school: return .orange
        case .hospital: return .red
        case .market: return .purple
        case .residential: return Theme.teal
        }
    }
}
