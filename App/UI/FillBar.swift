import SwiftUI

/// Choices for the fill tool, next to the canvas while it is in hand.
struct FillBar: View {
    @Bindable var model: StudioModel

    var body: some View {
        if model.tool == .fill && !model.isVector && !model.isPlaying && model.busy == nil {
            HStack(spacing: 10) {
                if !model.isMasking {
                    Picker("Fill where", selection: $model.fillScope) { ForEach(StudioModel.FillScope.allCases) { Text($0.title).tag($0) } }
                        .pickerStyle(.segmented).frame(width: 340)
                }
                Menu {
                    Picker("Close gaps", selection: $model.fillGap) { ForEach(StudioModel.GapSize.allCases) { Text($0.title).tag($0) } }
                } label: {
                    HStack(spacing: 5) {
                        Text("Close gaps:").foregroundStyle(Theme.dim)
                        Text(model.fillGap.title).foregroundStyle(Theme.text)
                        Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(Theme.dim)
                    }
                    .fixedSize().frame(height: 40).contentShape(Rectangle())
                }
                .accessibilityLabel("Close gaps, \(model.fillGap.title)")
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
}
