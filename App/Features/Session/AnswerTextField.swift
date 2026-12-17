import SwiftUI
import UIKit

struct AnswerTextField: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let returnKeyType: UIReturnKeyType
    let accessibilityLabel: String
    let accessibilityIdentifier: String
    @FocusState.Binding var focus: CardFrontView.Field?
    let field: CardFrontView.Field
    let responders: Responders
    let onReturn: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    func makeUIView(context: Context) -> UITextField {
        let view = UITextField()
        view.placeholder = placeholder
        view.returnKeyType = returnKeyType
        view.accessibilityLabel = accessibilityLabel
        view.accessibilityIdentifier = accessibilityIdentifier
        view.keyboardType = .asciiCapable
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.spellCheckingType = .no
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.textContentType = nil
        view.inlinePredictionType = .no
        view.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 17))
        view.adjustsFontForContentSizeCategory = true
        view.textColor = UIColor(Theme.primaryText)
        view.delegate = context.coordinator
        view.addTarget(context.coordinator, action: #selector(Coordinator.textChanged(_:)), for: .editingChanged)
        switch field {
        case .pinyin: responders.pinyin = view
        case .meaning: responders.meaning = view
        }
        return view
    }

    func updateUIView(_ view: UITextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.input = self
        if view.text != text { view.text = text }
        view.isEnabled = isEnabled
        coordinator.updateFocus(view)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextField, context: Context) -> CGSize? {
        guard let width = proposal.width else { return nil }
        return CGSize(width: width, height: max(Theme.Size.field, uiView.intrinsicContentSize.height))
    }

    func makeCoordinator() -> Coordinator { Coordinator(input: self) }

    @MainActor
    final class Responders {
        fileprivate weak var pinyin: UITextField?
        fileprivate weak var meaning: UITextField?

        fileprivate var hasFirstResponder: Bool {
            pinyin?.isFirstResponder == true || meaning?.isFirstResponder == true
        }

        func focusMeaning() { meaning?.becomeFirstResponder() }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var input: AnswerTextField

        init(input: AnswerTextField) { self.input = input }

        func updateFocus(_ textField: UITextField) {
            guard textField.isFirstResponder != (input.focus == input.field) else { return }
            Task { @MainActor [weak self, weak textField] in
                guard let self, let textField, textField.window != nil else { return }
                if input.focus == input.field {
                    textField.becomeFirstResponder()
                } else if input.focus == nil, textField.isFirstResponder {
                    textField.resignFirstResponder()
                }
            }
        }

        @objc func textChanged(_ textField: UITextField) {
            input.text = textField.text ?? ""
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            input.onReturn()
            return false
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            input.focus = input.field
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            // UIKit can finish a handoff before SwiftUI refreshes this coordinator's focus binding.
            Task { @MainActor [weak self, weak textField] in
                guard let self, textField?.window != nil, !input.responders.hasFirstResponder,
                      input.focus == input.field else { return }
                input.focus = nil
            }
        }
    }
}
