import SwiftUI

/// Chooses how many points to keep while the result shows on the canvas.
struct SimplifyBar: View {
    let model: StudioModel

    var body: some View {
        if let job = model.simplifying {
            VStack(spacing: 8) {
                HStack {
                    Text("Simplify Points").font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("\(job.before) → \(job.after) points").font(.subheadline).monospacedDigit().foregroundStyle(Theme.dim)
                        .accessibilityLabel("\(job.before) points become \(job.after)")
                }
                HStack(spacing: 10) {
                    Text("Exact").font(.caption).foregroundStyle(Theme.dim)
                    Slider(value: Binding { job.amount } set: { model.setSimplify($0) }).accessibilityLabel("How much to simplify")
                    Text("Fewer points").font(.caption).foregroundStyle(Theme.dim)
                }
                HStack(spacing: 6) {
                    if job.others > 0 {
                        Toggle("All \(job.others + 1) drawings on this layer", isOn: Binding { job.isEverywhere } set: { model.simplifying?.isEverywhere = $0 })
                            .font(.subheadline).fixedSize()
                    }
                    Spacer(minLength: 12)
                    Button("Cancel") { model.cancelSimplify() }.keyboardShortcut(.escape, modifiers: []).padding(.horizontal, 12).frame(height: 40)
                    Button("Apply") { model.finishSimplify(everywhere: true) }.keyboardShortcut(.return, modifiers: [])
                        .fontWeight(.semibold).foregroundStyle(Theme.onAccent)
                        .padding(.horizontal, 16).frame(height: 40)
                        .background(Theme.accent, in: RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(PressStyle())
            }
            .padding(12)
            .frame(width: 460)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
            .shadow(color: .black.opacity(0.4), radius: 14, y: 5)
        }
    }
}

/// Copy, cut and paste from a keyboard, wherever the bars happen to be.
struct CopyKeys: View {
    let model: StudioModel
    var body: some View {
        // While words are being typed, these keys belong to the words.
        if model.textEdit == nil {
            ZStack {
                Button("Copy") { model.copySelection() }.keyboardShortcut("c")
                Button("Cut") { model.cutSelection() }.keyboardShortcut("x")
                Button("Paste") { model.paste() }.keyboardShortcut("v")
            }
            .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}
