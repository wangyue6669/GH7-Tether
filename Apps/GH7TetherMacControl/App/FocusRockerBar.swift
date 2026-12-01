import GH7MacControlKit
import SwiftUI

struct FocusRockerBar: View {
    let workflow: GH7WorkflowSnapshot?
    let editable: Bool
    let value: UInt16?
    let autofocusEnabled: Bool
    let dispatch: (GH7ControlAction) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var manualExpanded = false
    let magnified: Bool
    let loupe: Bool
    let toggleLoupe: () -> Void

    var body: some View {
        VStack(spacing: 9) {
            GH7WorkflowFocusControls(state: workflow, editable: editable) { dispatch(.workflow($0)) }
            HStack(spacing: 9) {
                key("", "AF-ON", command: .afOneshot).disabled(!autofocusEnabled)
                Text("触摸对焦").font(.cinemaLabel).foregroundStyle(CinemaColor.muted)
                Button {
                    withAnimation(reduceMotion ? CinemaMotion.fade : CinemaMotion.panel) { manualExpanded.toggle() }
                } label: {
                    Label("MF 手动步进", systemImage: manualExpanded ? "chevron.up" : "chevron.down")
                        .font(.cinemaLabel).padding(.horizontal, 11).frame(height: 42)
                        .background(.white.opacity(0.065), in: Capsule())
                }
                .buttonStyle(CinemaButtonStyle())
                CinemaIconButton(icon: "magnifyingglass", title: "本地 2.5× 放大镜",
                                 active: loupe, action: toggleLoupe)
                    .disabled(magnified)
            }
            if manualExpanded || workflow?.value(.focusMode) == 3 || workflow?.value(.afMF) == 1 {
                HStack(spacing: 9) {
                    key("«", "近", command: .focus(.nearFast))
                    key("‹", "微近", command: .focus(.nearSlow))
                    meter.padding(.horizontal, 8)
                    key("›", "微远", command: .focus(.farSlow))
                    key("»", "远", command: .focus(.farFast))
                    key("", "STOP", command: .stopFocus)
                }
                .disabled(!autofocusEnabled)
            }
        }
        .padding(13)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("对焦栏")
    }

    private func key(_ icon: String, _ title: String, command: GH7ControlAction) -> some View {
        Button { dispatch(command) } label: {
            HStack(spacing: 5) {
                if icon == "‹" || icon == "«" { Text(icon).font(.system(size: 17, weight: .medium)) }
                Text(title).font(.system(size: 11, weight: .medium))
                if icon == "›" || icon == "»" { Text(icon).font(.system(size: 17, weight: .medium)) }
            }
            .padding(.horizontal, 11).frame(height: 42)
            .background(.white.opacity(0.065), in: Capsule())
            .overlay { Capsule().strokeBorder(CinemaColor.line) }
        }
        .buttonStyle(CinemaButtonStyle())
        .accessibilityLabel(title)
    }

    private var meter: some View {
        VStack(spacing: 5) {
            HStack(spacing: 5) {
                Text("MF BAR").font(.cinemaLabel).tracking(1).foregroundStyle(CinemaColor.muted)
                Text(value.map(String.init) ?? "—").font(.cinemaMono).foregroundStyle(CinemaColor.amber)
                    .cinemaNumeric(value)
            }
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(0..<25) { index in
                    Rectangle().fill(index == 12 ? CinemaColor.amber : CinemaColor.muted.opacity(0.55))
                        .frame(width: 1, height: index == 12 ? 12 : (index.isMultiple(of: 4) ? 9 : 5))
                }
            }
            .accessibilityHidden(true)
        }
        .accessibilityLabel("MFBar \(value.map(String.init) ?? "未知")")
    }
}
