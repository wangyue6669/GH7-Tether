import GH7MacControlKit
import SwiftUI

struct RecordingFormatSheet: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let control: ControlDisplay
    let chooseContainer: (UInt16) -> Void
    let chooseQuality: (UInt16) -> Void
    let chooseRate: (UInt32) -> Void
    let dismiss: () -> Void
    let availableHeight: CGFloat

    @State private var selection: CinemaRecordingSelection

    init(control: ControlDisplay, chooseContainer: @escaping (UInt16) -> Void,
         chooseQuality: @escaping (UInt16) -> Void, chooseRate: @escaping (UInt32) -> Void,
         dismiss: @escaping () -> Void, initialSelection: CinemaRecordingSelection = .init(),
         availableHeight: CGFloat = 500) {
        self.control = control
        self.chooseContainer = chooseContainer
        self.chooseQuality = chooseQuality
        self.chooseRate = chooseRate
        self.dismiss = dismiss
        self.availableHeight = availableHeight
        _selection = State(initialValue: initialSelection)
    }

    private struct CatalogScope: Equatable {
        let format: UInt16?
        let entries: [UInt16]
    }

    private var scope: CatalogScope {
        CatalogScope(format: control.recordingCatalog?.currentFormatCode,
                     entries: control.recordingCatalog?.entries.map(\.id) ?? [])
    }

    private var formatMotion: Animation { reduceMotion ? CinemaMotion.fade : CinemaMotion.hud }
    private var statusTransition: AnyTransition {
        reduceMotion ? .opacity : .offset(y: -5).combined(with: .opacity)
    }

    private var writesEnabled: Bool { control.canChangeRecordingFormat && !control.switchingRecordingFormat }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 15)
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            Divider().overlay(CinemaColor.line)
            if let catalog = control.recordingCatalog {
                let content = formatControls(catalog, selected: resolvedSelection(in: catalog))
                ViewThatFits(in: .vertical) {
                    content.fixedSize(horizontal: false, vertical: true)
                    ScrollView(.vertical) { content }
                        .scrollIndicators(.visible)
                }
                .frame(maxHeight: max(112, min(392, availableHeight - 103)), alignment: .top)
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    Text("等待机身录像规格")
                        .font(.system(size: 13, weight: .semibold))
                    Text("连接相机后，可从机身图标重新读取参数。")
                        .font(.system(size: 11))
                        .foregroundStyle(CinemaColor.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            Divider().overlay(CinemaColor.line)
            footer
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
        .frame(width: 720)
        .background {
            shape.fill(.regularMaterial)
                .overlay {
                    shape.fill(
                        LinearGradient(colors: [
                            Color(red: 14 / 255, green: 18 / 255, blue: 25 / 255).opacity(0.96),
                            Color(red: 6 / 255, green: 8 / 255, blue: 12 / 255).opacity(0.98)
                        ], startPoint: .top, endPoint: .bottom)
                    )
                }
                .onTapGesture {}
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(.white.opacity(0.15)).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.7), radius: 24, y: 16)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recording-format-sheet")
        .animation(formatMotion, value: scope)
        .animation(formatMotion, value: selection)
        .animation(formatMotion, value: control.recordingCatalog?.currentQualityID)
        .animation(formatMotion, value: control.recordingFilter?.currentFrameRateRaw)
        .animation(formatMotion, value: control.switchingRecordingFormat)
        .animation(formatMotion, value: control.recordingFormatNotice)
        .onChange(of: scope, initial: true) { previous, current in
            if let catalog = control.recordingCatalog {
                selection.sync(with: catalog, reset: previous.format != current.format)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Image(systemName: "film")
                    Text("录像规格 · RECORDING FORMAT").tracking(0.8)
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(CinemaColor.cinemaBlue)
                Text(summary)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(CinemaColor.ink.opacity(0.85))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 8)
            if control.switchingRecordingFormat {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("切换中")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(CinemaColor.muted)
                }
                .fixedSize()
                .transition(statusTransition)
            }
            Button(action: dismiss) {
                Text("完成")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
            }
            .buttonStyle(CinemaButtonStyle())
            .help("收起录像规格（Esc）")
            .accessibilityIdentifier("recording-format-done")
        }
    }

    private var summary: String {
        guard let catalog = control.recordingCatalog else { return control.recordingFormat?.summary ?? "—" }
        let container = catalog.currentFormatCode.map { GH7RecordingFormatCatalog.shortLabel(for: $0) } ?? "—"
        guard let current = catalog.current else { return container }
        return [container, current.resolution.dimensionsLabel, current.frameRateLabel,
                current.codecLabel, bitrate(current.bitrateMbps)].joined(separator: " · ")
    }

    private func formatControls(_ catalog: GH7RecordingFormatCatalog, selected: CinemaRecordingSelection) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            containers(catalog)
            filterBanner
            resolutions(catalog, selected: selected)
            frameRates(catalog, selected: selected)
            codecs(catalog, selected: selected)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }

    private func containers(_ catalog: GH7RecordingFormatCatalog) -> some View {
        let known: [UInt16] = [3, 2, 6, 7]
        let codes = known.filter { catalog.availableFormatCodes.contains($0) }
            + catalog.availableFormatCodes.filter { !known.contains($0) }
        return HStack(spacing: 10) {
            sectionLabel("封装格式")
            if codes.isEmpty {
                Text("机身未提供可切换的封装格式")
                    .font(.system(size: 11))
                    .foregroundStyle(CinemaColor.muted)
            } else {
                HStack(spacing: 3) {
                    ForEach(codes, id: \.self) { code in
                        let active = code == catalog.currentFormatCode
                        Button { chooseContainer(code) } label: {
                            Text(GH7RecordingFormatCatalog.shortLabel(for: code))
                                .font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 12)
                                .frame(height: 28)
                                .foregroundStyle(active ? CinemaColor.cinemaBlue : CinemaColor.ink.opacity(0.82))
                                .background(active ? CinemaColor.cinemaBlueSurface : .clear,
                                            in: RoundedRectangle(cornerRadius: 5))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 5)
                                        .strokeBorder(CinemaColor.cinemaBlue.opacity(active ? 0.48 : 0))
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(CinemaButtonStyle(disabledOpacity: active ? 1 : 0.52))
                        .disabled(active || !writesEnabled)
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
                .padding(3)
                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(CinemaColor.line) }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var filterBanner: some View {
        if let filter = control.recordingFilter, filter.isFiltered {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Label("机身帧率筛选已锁定 \(filter.currentFrameRateRaw.map(GH7RecordingFormatEntry.rateLabel) ?? "—")",
                          systemImage: "line.3.horizontal.decrease.circle")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(CinemaColor.ink)
                    Spacer(minLength: 5)
                    Button { chooseRate(UInt32.max) } label: {
                        Text("显示全部帧率（不限）")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(CinemaColor.cinemaBlue)
                    }
                    .buttonStyle(CinemaButtonStyle())
                    .disabled(!writesEnabled || !filter.allowedFrameRateRaws.contains(UInt32.max))
                    filterMenu(filter)
                }
                notice
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(CinemaColor.cinemaBlueSurface.opacity(0.55), in: RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(CinemaColor.cinemaBlue.opacity(0.22)) }
        } else if control.recordingFormatNotice != nil {
            notice
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(CinemaColor.amber.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
        }
    }

    @ViewBuilder private var notice: some View {
        if let text = control.recordingFormatNotice {
            Label(text, systemImage: "info.circle")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(CinemaColor.batteryAmber)
                .fixedSize(horizontal: false, vertical: true)
                .transition(statusTransition)
        }
    }

    private func filterMenu(_ filter: GH7RecordingFilterState) -> some View {
        Menu {
            ForEach(filter.allowedFrameRateRaws, id: \.self) { raw in
                Button { chooseRate(raw) } label: {
                    let name = GH7RecordingFormatEntry.rateLabel(raw)
                    if raw == filter.currentFrameRateRaw { Label(name, systemImage: "checkmark") }
                    else { Text(name) }
                }
                .disabled(raw == filter.currentFrameRateRaw)
            }
        } label: {
            Label("帧率筛选", systemImage: "slider.horizontal.3")
                .font(.system(size: 11, weight: .medium))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(!writesEnabled || filter.allowedFrameRateRaws.isEmpty)
        .accessibilityLabel("机身帧率筛选")
    }

    private func resolutions(_ catalog: GH7RecordingFormatCatalog, selected: CinemaRecordingSelection) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                sectionLabel("分辨率 / 画幅")
                Spacer()
                if let resolution = selected.resolution {
                    Text(resolution.dimensionsLabel)
                        .font(.cinemaMono)
                        .foregroundStyle(CinemaColor.muted)
                }
            }
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(selected.resolutions(in: catalog), id: \.self) { resolution in
                        pill(active: selected.resolution == resolution) {
                            var next = selected
                            next.resolution = resolution
                            next.rateRaw = nil
                            next.sync(with: catalog)
                            selection = next
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 5) {
                                    Text(resolution.badge).font(.system(size: 12, weight: .semibold))
                                    Text(resolution.aspectBadge).font(.system(size: 10, design: .monospaced)).opacity(0.74)
                                    if resolution == catalog.current?.resolution {
                                        Circle().fill(CinemaColor.cinemaBlue).frame(width: 4, height: 4)
                                            .accessibilityHidden(true)
                                    }
                                }
                                Text(resolution.dimensionsLabel)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(CinemaColor.muted)
                            }
                            .fixedSize()
                        }
                        .accessibilityLabel("\(resolution.badge)，\(resolution.aspectBadge)，\(resolution.dimensionsLabel)")
                        .accessibilityValue(resolution == catalog.current?.resolution ? "机身当前分辨率" : "")
                    }
                }
            }
            .scrollIndicators(.hidden)
            .frame(height: 42)
        }
    }

    private func frameRates(_ catalog: GH7RecordingFormatCatalog, selected: CinemaRecordingSelection) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                sectionLabel("拍摄帧率")
                Spacer()
                if let filter = control.recordingFilter, !filter.isFiltered, !filter.allowedFrameRateRaws.isEmpty {
                    filterMenu(filter)
                }
            }
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(selected.rates(in: catalog), id: \.self) { raw in
                        pill(active: selected.rateRaw == raw) {
                            var next = selected
                            next.rateRaw = raw
                            selection = next
                        } label: {
                            Text(GH7RecordingFormatEntry.rateLabel(raw))
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .fixedSize()
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)
            .frame(height: 29)
        }
    }

    private func codecs(_ catalog: GH7RecordingFormatCatalog, selected: CinemaRecordingSelection) -> some View {
        let entries = selected.filtered(in: catalog)
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                sectionLabel("编码与码率")
                Spacer()
                Text("\(entries.count) 个匹配 · \(catalog.entries.count) 个机身档位")
                    .font(.cinemaMono)
                    .foregroundStyle(CinemaColor.muted)
            }
            if entries.isEmpty {
                Text("所选分辨率和帧率没有可用档位。")
                    .font(.system(size: 11))
                    .foregroundStyle(CinemaColor.muted)
                    .padding(.vertical, 8)
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 7), GridItem(.flexible())], spacing: 7) {
                    ForEach(entries) { entry in
                        codecCard(entry, catalog: catalog)
                    }
                }
            }
        }
    }

    private func codecCard(_ entry: GH7RecordingFormatEntry, catalog: GH7RecordingFormatCatalog) -> some View {
        let active = catalog.currentQualityID == entry.id
        return Button { chooseQuality(entry.id) } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(entry.codecLabel)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 3)
                    Text(bitrate(entry.bitrateMbps))
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(active ? CinemaColor.cinemaBlue : CinemaColor.ink)
                        .fixedSize()
                    if active {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(CinemaColor.cinemaBlue)
                    }
                }
                HStack(spacing: 4) {
                    if entry.hlg { tag("HLG", color: CinemaColor.batteryRed) }
                    if entry.vfr { tag("VFR", color: CinemaColor.muted) }
                    if entry.slowAndQuick { tag("S&Q", color: CinemaColor.muted) }
                    Text(entry.storageLabel)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(entry.sd ? CinemaColor.muted : CinemaColor.batteryAmber)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(CinemaColor.ink)
            .background(active ? CinemaColor.cinemaBlueSurface : .white.opacity(0.04),
                        in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(active ? CinemaColor.cinemaBlue.opacity(0.63) : CinemaColor.line)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(CinemaButtonStyle(disabledOpacity: active ? 1 : 0.55))
        .disabled(active || !writesEnabled || !catalog.allowedQualityIDs.contains(entry.id))
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("recording-quality-\(entry.id)")
    }

    private func tag(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .semibold, design: .monospaced))
            .foregroundStyle(color)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 3))
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.65)
            .foregroundStyle(CinemaColor.muted)
    }

    private func pill<Content: View>(active: Bool, action: @escaping () -> Void,
                                     @ViewBuilder label: () -> Content) -> some View {
        Button(action: action) {
            label()
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .foregroundStyle(active ? CinemaColor.cinemaBlue : CinemaColor.ink.opacity(0.82))
                .background(active ? CinemaColor.cinemaBlueSurface : .white.opacity(0.045),
                            in: RoundedRectangle(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(active ? CinemaColor.cinemaBlue.opacity(0.55) : CinemaColor.line)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(CinemaButtonStyle())
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Label("REM \(CinemaReadout.remaining(control.body.remainingRaw))", systemImage: "sdcard")
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(CinemaColor.ink)
            Spacer()
            Text(footerStatus)
                .contentTransition(.opacity)
                .font(.system(size: 11))
                .foregroundStyle(CinemaColor.muted)
        }
    }

    private var footerStatus: String {
        if control.switchingRecordingFormat { return "正在读取机身规格" }
        if control.recordingStart != nil { return "录像中，停录后可切换" }
        if control.menu || control.previewIsMenu == true { return "关闭机身菜单后可切换" }
        if control.cardBrowsePhase != .idle { return "返回监看后可切换" }
        if control.switchingQuality { return "图传切换中，稍后可操作" }
        if !writesEnabled { return "当前可查看机身规格" }
        return "点选编码卡片即可切换录像规格"
    }

    private func resolvedSelection(in catalog: GH7RecordingFormatCatalog) -> CinemaRecordingSelection {
        var resolved = selection
        resolved.sync(with: catalog)
        return resolved
    }

    private func bitrate(_ value: Int) -> String {
        guard value > 0 else { return "— Mbps" }
        let text = value.formatted(.number.locale(Locale(identifier: "en_US")))
        return "\(text) Mbps"
    }
}
