import SwiftUI

/// Choices for the fill tool, next to the canvas while it is in hand.
struct FillBar: View {
    @Bindable var model: StudioModel

    var body: some View {
        if model.tool == .fill && !model.isVector && !model.isPlaying && model.busy == nil {
            HStack(spacing: 14) {
                if !model.isMasking {
                    choice("Fill", model.fillScope.title) {
                        Picker("Fill", selection: $model.fillScope) { ForEach(StudioModel.FillScope.allCases) { Text($0.title).tag($0) } }
                    }
                }
                choice("Close gaps", model.fillGap.title) {
                    Picker("Close gaps", selection: $model.fillGap) { ForEach(StudioModel.GapSize.allCases) { Text($0.title).tag($0) } }
                }
                if !model.isMasking && model.activeLayer?.colors == nil {
                    Toggle("Under lines", isOn: $model.fillsUnder).fixedSize()
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 12).frame(height: 52)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
            .shadow(color: .black.opacity(0.4), radius: 14, y: 5)
        }
    }

    private func choice<C: View>(_ name: String, _ now: String, @ViewBuilder _ options: () -> C) -> some View {
        Menu(content: options) {
            HStack(spacing: 5) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.caption2).foregroundStyle(Theme.dim)
                    Text(now).foregroundStyle(Theme.text)
                }
                Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(Theme.dim)
            }
            .fixedSize().frame(height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("\(name), \(now)")
    }
}
