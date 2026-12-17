import HanziKit
import SwiftUI
import UIKit

struct StudyKeyboard: UIViewRepresentable {
    var submit: (() -> Void)?
    var grade: ((Rating) -> Void)? = nil

    func makeUIView(context: Context) -> KeyView {
        KeyView()
    }

    func updateUIView(_ view: KeyView, context: Context) {
        view.submit = submit
        view.grade = grade
        if view.canBecomeFirstResponder != view.isFirstResponder {
            view.updateFocus()
        }
    }

    final class KeyView: UIView {
        var submit: (() -> Void)?
        var grade: ((Rating) -> Void)?
        private var focusTask: Task<Void, Never>?

        override var canBecomeFirstResponder: Bool { submit != nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                focusTask?.cancel()
            } else {
                updateFocus()
            }
        }

        func updateFocus() {
            focusTask?.cancel()
            if canBecomeFirstResponder {
                // SwiftUI can install or re-enable this view while a modal presentation is in flight.
                focusTask = Task { @MainActor [weak self] in
                    for _ in 0..<5 {
                        guard let self, !Task.isCancelled, window != nil, canBecomeFirstResponder else { return }
                        if isFirstResponder || becomeFirstResponder() { return }
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                }
            } else if isFirstResponder {
                resignFirstResponder()
            }
        }

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            for press in presses {
                guard let key = press.key,
                      key.modifierFlags.intersection([.command, .control, .alternate]).isEmpty else {
                    continue
                }
                if key.keyCode == .keyboardReturnOrEnter || key.keyCode == .keypadEnter {
                    submit?()
                    return
                }
                if let grade, let rating = rating(for: key) {
                    grade(rating)
                    return
                }
            }
            super.pressesBegan(presses, with: event)
        }

        override var keyCommands: [UIKeyCommand]? {
            guard submit != nil else { return nil }
            let enter = UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(activate))
            enter.wantsPriorityOverSystemBehavior = true
            guard grade != nil else { return [enter] }
            return [enter] + Rating.allCases.map {
                let command = UIKeyCommand(input: String($0.rawValue), modifierFlags: [], action: #selector(activateGrade))
                command.wantsPriorityOverSystemBehavior = true
                return command
            }
        }

        @objc private func activate() { submit?() }

        @objc private func activateGrade(_ command: UIKeyCommand) {
            if let input = command.input, let value = Int(input), let rating = Rating(rawValue: value) {
                grade?(rating)
            }
        }

        private func rating(for key: UIKey) -> Rating? {
            switch key.keyCode {
            case .keyboard1, .keypad1: .again
            case .keyboard2, .keypad2: .hard
            case .keyboard3, .keypad3: .good
            case .keyboard4, .keypad4: .easy
            default: nil
            }
        }
    }
}
