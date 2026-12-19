import SwiftUI

enum Motion: CaseIterable {
    case gradePress, cardExit, cardArrival, flip, progress, summary

    struct Resolved: Equatable {
        enum Effect: Equatable {
            case crossfade
            case scale(CGFloat)
            case slide(CGSize)
            case rotation
            case width
        }

        let animation: Animation
        let effect: Effect

        var transition: AnyTransition {
            let offset: CGSize
            if case let .slide(distance) = effect { offset = distance } else { offset = .zero }
            return AnyTransition(SlideFade(offset: offset)).animation(animation)
        }
    }

    func resolve(reduceMotion: Bool) -> Resolved {
        if reduceMotion { return Resolved(animation: .easeInOut(duration: 0.15), effect: .crossfade) }
        return switch self {
        case .gradePress:
            Resolved(animation: .easeOut(duration: 0.10), effect: .scale(0.96))
        case .cardExit:
            Resolved(animation: .easeIn(duration: 0.18), effect: .slide(CGSize(width: -24, height: 0)))
        case .cardArrival:
            Resolved(animation: .smooth(duration: 0.35), effect: .slide(CGSize(width: 24, height: 0)))
        case .flip:
            Resolved(animation: .smooth(duration: 0.35), effect: .rotation)
        case .progress:
            Resolved(animation: .easeInOut(duration: 0.25), effect: .width)
        case .summary:
            Resolved(animation: .easeOut(duration: 0.30), effect: .slide(CGSize(width: 0, height: 12)))
        }
    }
}

private struct SlideFade: Transition {
    let offset: CGSize

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .offset(phase.isIdentity ? .zero : offset)
            .opacity(phase.isIdentity ? 1 : 0)
            .allowsHitTesting(phase != .didDisappear)
            .accessibilityHidden(phase == .didDisappear)
    }
}
