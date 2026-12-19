import SwiftUI

/// A word whose details are open: where it sits and what the panel shows. The word publishes it as a
/// preference, and the nearest `wordDetailsHost()` draws the panel.
struct WordDetailsRequest {
    /// One per presenting word, so two occurrences of the same word open their own panel.
    let id: UUID
    let anchor: Anchor<CGRect>
    let subject: WordDetailsSubject
    let library: WordDetailsModel.Library?
    let autoplay: WordDetailsAutoplay
    let close: () -> Void
}

struct WordDetailsRequestKey: PreferenceKey {
    static var defaultValue: WordDetailsRequest? { nil }

    static func reduce(value: inout WordDetailsRequest?, nextValue: () -> WordDetailsRequest?) {
        value = value ?? nextValue()
    }
}

/// The height the open details need to show without scrolling, at the width they are drawn.
struct WordDetailsHeightKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// The look, placement and motion of the details panel, in one place.
enum WordDetailsPanel {
    static let gap: CGFloat = 8
    static let edgeInset: CGFloat = 16
    static let maximumHeight: CGFloat = 420
    static let cornerRadius: CGFloat = 14
    static let slide: CGFloat = 4
    static let show = Animation.easeOut(duration: 0.12)
    static let hide = Animation.easeIn(duration: 0.08)
}

/// Draws the details panel of a word inside this view: under the word, or above it when the room below
/// is smaller than the panel and smaller than the room above. The page keeps its brightness, and a tap
/// outside the panel closes it without reaching what is under it.
private struct WordDetailsHost: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlayPreferenceValue(WordDetailsRequestKey.self) { request in
                WordDetailsLayer(request: request, reduceMotion: reduceMotion)
            }
            // The panel is drawn here, so a host further up does not draw it again.
            .transformPreference(WordDetailsRequestKey.self) { $0 = nil }
    }
}

private struct WordDetailsLayer: View {
    let request: WordDetailsRequest?
    let reduceMotion: Bool

    @State private var panelHeight: CGFloat?

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                if let request {
                    Color.clear
                        .contentShape(.rect)
                        .onTapGesture(perform: request.close)
                        .accessibilityHidden(true)
                    panel(request, in: proxy)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .animation(reduceMotion ? nil : request == nil ? WordDetailsPanel.hide : WordDetailsPanel.show,
                   value: request?.id)
        .onChange(of: request?.id) { panelHeight = nil }
    }

    private func panel(_ request: WordDetailsRequest, in proxy: GeometryProxy) -> some View {
        let bounds = CGRect(origin: .zero, size: proxy.size)
            .insetBy(dx: WordDetailsPanel.edgeInset, dy: WordDetailsPanel.edgeInset)
        let word = proxy[request.anchor]
        let below = bounds.maxY - (word.maxY + WordDetailsPanel.gap)
        let above = (word.minY - WordDetailsPanel.gap) - bounds.minY
        let needed = min(panelHeight ?? WordDetailsPanel.maximumHeight, WordDetailsPanel.maximumHeight)
        let opensAbove = below < needed && below < above
        let room = max(0, min(WordDetailsPanel.maximumHeight, opensAbove ? above : below))
        let shape = RoundedRectangle(cornerRadius: WordDetailsPanel.cornerRadius)
        return WordDetailsPopover(subject: request.subject, library: request.library, autoplay: request.autoplay, close: request.close)
            .id(request.id)
            .background(Theme.surface, in: shape)
            .overlay(shape.strokeBorder(Theme.line, lineWidth: 1))
            .accessibilityAction(.escape, request.close)
            // The side is chosen from the height the panel needs, not the room it was given.
            .onPreferenceChange(WordDetailsHeightKey.self) { panelHeight = $0 > 0 ? $0 : nil }
            .transformPreference(WordDetailsHeightKey.self) { $0 = 0 }
            .frame(width: max(0, bounds.width))
            .frame(height: room, alignment: opensAbove ? .bottom : .top)
            .offset(x: bounds.minX, y: opensAbove ? word.minY - WordDetailsPanel.gap - room : word.maxY + WordDetailsPanel.gap)
            .transition(reduceMotion ? .identity : .opacity.combined(
                with: .offset(y: opensAbove ? WordDetailsPanel.slide : -WordDetailsPanel.slide)
            ))
    }
}

extension View {
    /// Makes this view the place where the details panels of the words inside it are drawn.
    func wordDetailsHost() -> some View {
        modifier(WordDetailsHost())
    }
}
