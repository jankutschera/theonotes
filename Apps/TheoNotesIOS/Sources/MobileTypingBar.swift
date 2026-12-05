// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import SwiftUI
import UIKit

/// The characters tags, wiki links and searches are built from, with their spoken names.
enum MobileTypingKeys {
    static let characters: [(text: String, name: String)] = [
        ("#", "Number Sign"), ("[", "Left Bracket"), ("]", "Right Bracket"), ("/", "Slash"),
    ]
}

/// Takes the formatting bar's place while a tag or wiki link is being typed.
struct MobileTypingBar: View {
    let editor: MobileEditor
    let dismissKeyboard: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            key("Cursor Left", "typing-left", { editor.moveCaret(by: -1) }) { MobileBarIcon(name: "arrow.left", active: false) }
            key("Cursor Right", "typing-right", { editor.moveCaret(by: 1) }) { MobileBarIcon(name: "arrow.right", active: false) }
            ForEach(MobileTypingKeys.characters, id: \.text) { entry in
                key(entry.name, "typing-" + entry.text, { editor.command(.insertText, args: ["text": .string(entry.text)]) }) {
                    Text(entry.text).font(.title3.monospaced()).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                }
            }
            // The formatting bar's identifier: it is the same key, whichever bar is up.
            key("Dismiss Keyboard", "toolbar-dismiss-keyboard", dismissKeyboard) { MobileBarIcon(name: "keyboard.chevron.compact.down", active: false) }
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private func key(_ name: String, _ identifier: String, _ action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        Button(action: action, label: label).accessibilityLabel(name).accessibilityIdentifier(identifier)
    }
}

/// The same keys above the keyboard of the note search field, which SwiftUI gives no accessory.
@MainActor
enum MobileSearchKeys {
    static func attach(to field: UITextField) {
        guard field.inputAccessoryView?.accessibilityIdentifier != "search-keys" else { return }
        // Plain equal-width buttons: a UIToolbar folds the last keys into an overflow menu on a phone.
        func key(_ name: String, _ identifier: String, title: String? = nil, image: String? = nil, _ action: @escaping (UITextField) -> Void) -> UIButton {
            var look = UIButton.Configuration.plain()
            look.title = title; look.image = image.flatMap { UIImage(systemName: $0) }
            let button = UIButton(configuration: look, primaryAction: UIAction { [weak field] _ in if let field { action(field) } })
            button.accessibilityLabel = name; button.accessibilityIdentifier = identifier
            return button
        }
        let keys = UIStackView(arrangedSubviews: [
            key("Cursor Left", "search-left", image: "arrow.left") { move($0, by: -1) },
            key("Cursor Right", "search-right", image: "arrow.right") { move($0, by: 1) },
        ] + MobileTypingKeys.characters.map { entry in
            key(entry.name, "search-" + entry.text, title: entry.text) { $0.insertText(entry.text) }
        })
        keys.distribution = .fillEqually
        keys.translatesAutoresizingMaskIntoConstraints = false
        let bar = UIInputView(frame: CGRect(x: 0, y: 0, width: 320, height: 44), inputViewStyle: .keyboard)
        bar.accessibilityIdentifier = "search-keys"
        bar.addSubview(keys)
        NSLayoutConstraint.activate([
            keys.leadingAnchor.constraint(equalTo: bar.safeAreaLayoutGuide.leadingAnchor, constant: 4),
            keys.trailingAnchor.constraint(equalTo: bar.safeAreaLayoutGuide.trailingAnchor, constant: -4),
            keys.topAnchor.constraint(equalTo: bar.topAnchor),
            keys.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
        ])
        field.inputAccessoryView = bar
        field.reloadInputViews()
    }

    static func move(_ field: UITextField, by step: Int) {
        guard let range = field.selectedTextRange else { return }
        let edge = step < 0 ? range.start : range.end
        guard let target = range.isEmpty ? field.position(from: edge, offset: step) : edge else { return }
        field.selectedTextRange = field.textRange(from: target, to: target)
    }
}
