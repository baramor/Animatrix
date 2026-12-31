import SwiftUI
import UIKit

/// Where words are typed and styled. It sits above the canvas, clear of the keyboard.
struct TextCard: View {
    let model: StudioModel
    @State private var showsFonts = false

    static let fonts: [(name: String, font: String)] = [
        ("Avenir Bold", "AvenirNext-Bold"), ("Avenir", "AvenirNext-Medium"), ("Helvetica", "HelveticaNeue"), ("Futura", "Futura-Medium"),
        ("Georgia", "Georgia-Bold"), ("Didot", "Didot-Bold"), ("Rockwell", "Rockwell-Bold"), ("Typewriter", "AmericanTypewriter-Bold"),
        ("Marker", "MarkerFelt-Wide"), ("Chalkboard", "ChalkboardSE-Bold"), ("Chalkduster", "Chalkduster"), ("Noteworthy", "Noteworthy-Bold"),
        ("Snell Script", "SnellRoundhand-Bold"), ("Copperplate", "Copperplate-Bold"), ("Impact", "Impact"), ("Menlo", "Menlo-Bold")]

    static func title(_ font: String) -> String { fonts.first { $0.font == font }?.name ?? UIFont(name: font, size: 12)?.familyName ?? font }

    var body: some View {
        if let id = model.textEdit, let s = model.editedText, let t = s.text {
            HStack(alignment: .top, spacing: 12) {
                WordsField(string: t.string, selectsAll: model.isNewText) { new in model.editText { $0.string = new } }
                    .id(id)
                    .frame(minWidth: 180, maxWidth: .infinity).frame(height: 128)
                    .background(Theme.backdrop, in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        fontMenu(t)
                        ColorPicker("Text color", selection: Binding { Color(s.fill?.color ?? RGBA(r: 0, g: 0, b: 0)) } set: { c in
                            let new = RGBA(c)
                            model.editSelected("Text Color", live: true) { $0.fill?.color = new }
                        }).labelsHidden()
                    }
                    Picker("Line up", selection: Binding { t.align } set: { a in model.editText { $0.align = a } }) {
                        Image(systemName: "text.alignleft").accessibilityLabel("Line up left").tag(VText.Align.left)
                        Image(systemName: "text.aligncenter").accessibilityLabel("Center").tag(VText.Align.center)
                        Image(systemName: "text.alignright").accessibilityLabel("Line up right").tag(VText.Align.right)
                    }
                    .pickerStyle(.segmented)
                    LabeledSlider(title: "Text size", value: Binding { t.size } set: { v in model.editText { $0.size = v } }, range: 8...800, curved: true) { "\(Int($0.rounded()))" }
                }
                .frame(width: 236)
                Button("Done") { model.finishText() }
                    .fontWeight(.semibold).foregroundStyle(Theme.onAccent)
                    .padding(.horizontal, 16).frame(height: 40)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 9))
                    .buttonStyle(PressStyle())
                    .accessibilityLabel("Finish text")
            }
            .font(.subheadline)
            .padding(12)
            .frame(maxWidth: 660)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
            .shadow(color: .black.opacity(0.4), radius: 14, y: 5)
            .padding(.horizontal, 12).padding(.top, 12)
            .sheet(isPresented: $showsFonts) { FontPicker { model.setFont($0) } }
        }
    }

    private func fontMenu(_ t: VText) -> some View { FontMenu(model: model, font: t.font) { showsFonts = true } }
}

/// A handful of good fonts, and the way to all the others.
struct FontMenu: View {
    let model: StudioModel
    let font: String
    let more: () -> Void

    var body: some View {
        Menu {
            Button("All Fonts…", systemImage: "textformat", action: more)
            ForEach(TextCard.fonts.filter { UIFont(name: $0.font, size: 12) != nil }, id: \.font) { f in
                Button { model.setFont(f.font) } label: { if f.font == font { Label(f.name, systemImage: "checkmark") } else { Text(f.name) } }
            }
        } label: {
            HStack {
                Text(TextCard.title(font)).font(.custom(font, size: 16)).lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down").font(.caption)
            }
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 36)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
        }
        .accessibilityLabel("Font, \(TextCard.title(font))")
    }
}

struct FontPicker: UIViewControllerRepresentable {
    let pick: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIFontPickerViewController {
        let c = UIFontPickerViewController.Configuration()
        c.includeFaces = true
        let v = UIFontPickerViewController(configuration: c)
        v.delegate = context.coordinator
        return v
    }
    func updateUIViewController(_ v: UIFontPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIFontPickerViewControllerDelegate {
        private let owner: FontPicker
        init(_ owner: FontPicker) { self.owner = owner }
        func fontPickerViewControllerDidPickFont(_ v: UIFontPickerViewController) {
            if let d = v.selectedFontDescriptor { owner.pick(d.postscriptName) }
            owner.dismiss()
        }
        func fontPickerViewControllerDidCancel(_ v: UIFontPickerViewController) { owner.dismiss() }
    }
}

/// Several lines of typing. New text starts selected, so the first key replaces it.
private struct WordsField: UIViewRepresentable {
    let string: String
    let selectsAll: Bool
    let change: (String) -> Void

    func makeUIView(context: Context) -> UITextView {
        let v = UITextView()
        v.text = string
        v.font = .systemFont(ofSize: 19, weight: .medium)
        v.textColor = UIColor(Theme.text)
        v.tintColor = UIColor(Theme.accent)
        v.backgroundColor = .clear
        v.keyboardAppearance = .dark
        v.textContainerInset = UIEdgeInsets(top: 9, left: 6, bottom: 9, right: 6)
        v.accessibilityLabel = "Words"
        v.delegate = context.coordinator
        DispatchQueue.main.async {
            v.becomeFirstResponder()
            if selectsAll { v.selectedRange = NSRange(location: 0, length: (v.text as NSString).length) }
        }
        return v
    }
    func updateUIView(_ v: UITextView, context: Context) {
        context.coordinator.change = change
        if v.text != string && v.markedTextRange == nil { v.text = string }
    }
    func makeCoordinator() -> Coordinator { Coordinator(change) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var change: (String) -> Void
        init(_ change: @escaping (String) -> Void) { self.change = change }
        func textViewDidChange(_ v: UITextView) { change(v.text) }
    }
}
