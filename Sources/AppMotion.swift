import SwiftUI

/// Shared motion vocabulary. Every custom effect is opt-out and works on iOS 16.4.
enum MotionProfile: String {
    case spring, calm, off

    var tap: Animation? {
        switch self {
        case .spring: return .interactiveSpring(response: 0.32, dampingFraction: 0.59, blendDuration: 0.12)
        case .calm: return .easeOut(duration: 0.16)
        case .off: return nil
        }
    }

    var panel: Animation? {
        switch self {
        case .spring: return .interactiveSpring(response: 0.46, dampingFraction: 0.79, blendDuration: 0.16)
        case .calm: return .easeInOut(duration: 0.24)
        case .off: return nil
        }
    }

    var arrival: Animation? {
        switch self {
        case .spring: return .spring(response: 0.66, dampingFraction: 0.78)
        case .calm: return .easeOut(duration: 0.32)
        case .off: return nil
        }
    }

    func entrance(from edge: Edge = .bottom) -> AnyTransition {
        switch self {
        case .spring:
            return .offset(x: edge == .leading ? -12 : edge == .trailing ? 12 : 0,
                           y: edge == .top ? -12 : edge == .bottom ? 12 : 0)
                .combined(with: .scale(scale: 0.97))
                .combined(with: .opacity)
        case .calm: return .opacity
        case .off: return .identity
        }
    }
}

private struct AppMotionKey: EnvironmentKey {
    static let defaultValue: MotionProfile = .spring
}

extension EnvironmentValues {
    var appMotion: MotionProfile {
        get { self[AppMotionKey.self] }
        set { self[AppMotionKey.self] = newValue }
    }
}

/// A quick elastic release, with a tiny squish on prominent circular controls.
/// The hit target remains the original layout size; no gestures replace Button.
struct ElasticPressStyle: ButtonStyle {
    @Environment(\.appMotion) private var motion
    @Environment(\.isEnabled) private var enabled
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && enabled
        let scaleX: CGFloat = pressed && motion == .spring ? (prominent ? 0.95 : 0.975) : 1
        let scaleY: CGFloat = pressed && motion == .spring ? (prominent ? 0.89 : 0.965) : 1
        return configuration.label
            .scaleEffect(x: scaleX, y: scaleY)
            .opacity(pressed && motion != .off ? 0.85 : 1)
            .animation(motion.tap, value: pressed)
    }
}
