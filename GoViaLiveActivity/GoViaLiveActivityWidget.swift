import ActivityKit
import SwiftUI
import WidgetKit

@main
struct GoViaLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        GoViaNavLiveActivity()
    }
}

struct GoViaNavLiveActivity: Widget {
    private static let teal = Color(red: 0x16 / 255, green: 0xB3 / 255, blue: 0x9A / 255)
    private static let cyan = Color(red: 0x38 / 255, green: 0xD9 / 255, blue: 0xFF / 255)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: GoViaNavAttributes.self) { context in
            // Lock Screen / Banner Live Activity
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Self.teal.opacity(0.22))
                        .frame(width: 50, height: 50)
                    Image(systemName: Self.symbol(for: context.state.direction))
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(Self.cyan)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(context.state.distanceToTurn)
                            .font(.system(.title3, design: .rounded).weight(.bold))
                            .foregroundStyle(.white)
                        Text(context.state.etaText)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Self.teal)
                    }
                    Text(context.state.streetName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                    Text(context.state.remainingText)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.65))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if context.state.speedLimit > 0 {
                    ZStack {
                        Circle()
                            .fill(.white)
                            .frame(width: 36, height: 36)
                        Circle()
                            .stroke(Color.red, lineWidth: 3.5)
                            .frame(width: 36, height: 36)
                        Text("\(context.state.speedLimit)")
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundStyle(.black)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .activityBackgroundTint(Color(red: 0.06, green: 0.09, blue: 0.12))
            .activitySystemActionForegroundColor(Self.teal)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Self.teal.opacity(0.22))
                            .frame(width: 42, height: 42)
                        Image(systemName: Self.symbol(for: context.state.direction))
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(Self.cyan)
                    }
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(context.state.etaText)
                            .font(.system(.headline, design: .rounded).weight(.bold))
                            .foregroundStyle(Self.teal)
                        if context.state.speedLimit > 0 {
                            Text("\(context.state.speedLimit) km/h")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.red)
                        }
                    }
                    .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.state.distanceToTurn)
                            .font(.system(.title3, design: .rounded).weight(.bold))
                            .foregroundStyle(.white)
                        Text(context.state.streetName)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Image(systemName: "location.north.fill")
                            .font(.caption2)
                            .foregroundStyle(Self.teal)
                        Text(context.state.remainingText)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.78))
                        Spacer()
                        Text("GoVia")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Self.teal)
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 2)
                }
            } compactLeading: {
                Image(systemName: Self.symbol(for: context.state.direction))
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Self.cyan)
            } compactTrailing: {
                Text(context.state.distanceToTurn)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(Self.teal)
            } minimal: {
                Image(systemName: Self.symbol(for: context.state.direction))
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Self.cyan)
            }
            .keylineTint(Self.teal)
        }
    }

    private static func symbol(for dir: String) -> String {
        switch dir {
        case "left", "sharp_left":   return "arrow.turn.up.left"
        case "right", "sharp_right": return "arrow.turn.up.right"
        case "uturn":                return "arrow.uturn.left"
        case "arrive":               return "flag.checkered"
        default:                     return "arrow.up"
        }
    }
}
