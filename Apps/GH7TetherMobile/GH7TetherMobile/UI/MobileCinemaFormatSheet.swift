import SwiftUI

struct MobileRecordingFormatPicker: View, Equatable {
    let state: MobileFormatPanelState
    let tablet: Bool
    let writable: Bool
    let availableHeight: CGFloat
    let send: (GH7WirelessCommand) -> Void
    let complete: () -> Void
    let haptic: () -> Void

    @State private var selection = CinemaRecordingSelection()

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.state == rhs.state && lhs.tablet == rhs.tablet &&
            lhs.writable == rhs.writable && lhs.availableHeight == rhs.availableHeight
    }

    private func chooseRate(_ raw: UInt32) { haptic(); send(.setRecordingFrameRateFilter(raw)) }
    private func chooseContainer(_ code: UInt16) { haptic(); send(.setRecordingFormat(code)) }
    private func chooseQuality(_ id: UInt16) { haptic(); send(.setRecordingQuality(id)); complete() }

    private struct CatalogScope: Equatable {
        let format: UInt16?
        let entries: [UInt16]
    }

    private var scope: CatalogScope {
        CatalogScope(format: state.catalog?.currentFormatCode,
                     entries: state.catalog?.entries.map(\.id) ?? [])
    }

    private var writesEnabled: Bool { writable && !state.switching }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 15)
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 16)
                .padding(.vertical, tablet ? 10 : 2)
            Divider().overlay(MobileRecordingStyle.line)
            if let catalog = state.catalog {
                let content = formatControls(catalog, selected: resolvedSelection(in: catalog))
                ViewThatFits(in: .vertical) {
                    content.fixedSize(horizontal: false, vertical: true)
                    ScrollView(.vertical) { content }
                        .scrollIndicators(.visible)
                }
                .frame(maxHeight: max(75, min(430, availableHeight - (tablet ? 110 : 72))), alignment: .top)
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    Text("等待机身录像规格")
                        .font(.system(size: 13, weight: .semibold))
                    Text("连接相机后，可从机身图标重新读取参数。")
                        .font(.system(size: 11))
                        .foregroundStyle(MobileRecordingStyle.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            Divider().overlay(MobileRecordingStyle.line)
            footer
                .padding(.horizontal, 16)
                .padding(.vertical, tablet ? 8 : 2)
        }
        .frame(maxWidth: .infinity)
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
        .onChange(of: scope, initial: true) { previous, current in
            if let catalog = state.catalog {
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
                .foregroundStyle(MobileRecordingStyle.cinemaBlue)
                Text(summary)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(MobileRecordingStyle.ink.opacity(0.85))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 8)
            if state.switching {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("切换中")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(MobileRecordingStyle.muted)
                }
                .fixedSize()
            }
            Button(action: complete) {
                Text("完成")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
            }
            .buttonStyle(MobileCinemaButtonStyle())
            .accessibilityLabel("完成，收起录像规格")
            .accessibilityIdentifier("recording-format-done")
        }
    }

    private var summary: String {
        guard let catalog = state.catalog else { return state.summary ?? "—" }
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
                    .foregroundStyle(MobileRecordingStyle.muted)
            } else {
                HStack(spacing: 3) {
                    ForEach(codes, id: \.self) { code in
                        let active = code == catalog.currentFormatCode
                        Button { chooseContainer(code) } label: {
                            Text(GH7RecordingFormatCatalog.shortLabel(for: code))
                                .font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 12)
                                .frame(height: 28)
                                .foregroundStyle(active ? MobileRecordingStyle.cinemaBlue : MobileRecordingStyle.ink.opacity(0.82))
                                .background(active ? MobileRecordingStyle.cinemaBlueSurface : .clear,
                                            in: RoundedRectangle(cornerRadius: 5))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 5)
                                        .strokeBorder(MobileRecordingStyle.cinemaBlue.opacity(active ? 0.48 : 0))
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(MobileCinemaButtonStyle())
                        .disabled(active || !writesEnabled)
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
                .padding(3)
                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(MobileRecordingStyle.line) }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var filterBanner: some View {
        if let filter = state.filter, filter.isFiltered {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Label("机身帧率筛选已锁定 \(filter.currentFrameRateRaw.map(GH7RecordingFormatEntry.rateLabel) ?? "—")",
                          systemImage: "line.3.horizontal.decrease.circle")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(MobileRecordingStyle.ink)
                    Spacer(minLength: 5)
                    Button { chooseRate(UInt32.max) } label: {
                        Text("显示全部帧率（不限）")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(MobileRecordingStyle.cinemaBlue)
                    }
                    .buttonStyle(MobileCinemaButtonStyle())
                    .disabled(!writesEnabled || !filter.allowedFrameRateRaws.contains(UInt32.max))
                    filterMenu(filter)
                }
                notice
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(MobileRecordingStyle.cinemaBlueSurface.opacity(0.55), in: RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(MobileRecordingStyle.cinemaBlue.opacity(0.22)) }
        } else if state.notice != nil {
            notice
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(MobileRecordingStyle.amber.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
        }
    }

    @ViewBuilder private var notice: some View {
        if let text = state.notice {
            Label(text, systemImage: "info.circle")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(MobileRecordingStyle.batteryAmber)
                .fixedSize(horizontal: false, vertical: true)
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
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(MobileRecordingStyle.muted)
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
                                        Circle().fill(MobileRecordingStyle.cinemaBlue).frame(width: 4, height: 4)
                                            .accessibilityHidden(true)
                                    }
                                }
                                Text(resolution.dimensionsLabel)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(MobileRecordingStyle.muted)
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
                if let filter = state.filter, !filter.isFiltered, !filter.allowedFrameRateRaws.isEmpty {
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
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(MobileRecordingStyle.muted)
            }
            if entries.isEmpty {
                Text("所选分辨率和帧率没有可用档位。")
                    .font(.system(size: 11))
                    .foregroundStyle(MobileRecordingStyle.muted)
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
                        .foregroundStyle(active ? MobileRecordingStyle.cinemaBlue : MobileRecordingStyle.ink)
                        .fixedSize()
                    if active {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(MobileRecordingStyle.cinemaBlue)
                    }
                }
                HStack(spacing: 4) {
                    if entry.hlg { tag("HLG", color: MobileRecordingStyle.batteryRed) }
                    if entry.vfr { tag("VFR", color: MobileRecordingStyle.muted) }
                    if entry.slowAndQuick { tag("S&Q", color: MobileRecordingStyle.muted) }
                    Text(entry.storageLabel)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(entry.sd ? MobileRecordingStyle.muted : MobileRecordingStyle.batteryAmber)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(MobileRecordingStyle.ink)
            .background(active ? MobileRecordingStyle.cinemaBlueSurface : .white.opacity(0.04),
                        in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(active ? MobileRecordingStyle.cinemaBlue.opacity(0.63) : MobileRecordingStyle.line)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(MobileCinemaButtonStyle())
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
            .foregroundStyle(MobileRecordingStyle.muted)
    }

    private func pill<Content: View>(active: Bool, action: @escaping () -> Void,
                                     @ViewBuilder label: () -> Content) -> some View {
        Button(action: action) {
            label()
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .foregroundStyle(active ? MobileRecordingStyle.cinemaBlue : MobileRecordingStyle.ink.opacity(0.82))
                .background(active ? MobileRecordingStyle.cinemaBlueSurface : .white.opacity(0.045),
                            in: RoundedRectangle(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(active ? MobileRecordingStyle.cinemaBlue.opacity(0.55) : MobileRecordingStyle.line)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(MobileCinemaButtonStyle())
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Image(systemName: "film.stack").foregroundStyle(MobileRecordingStyle.muted)
            Spacer(minLength: 0)
            Text(footerStatus)
                .font(.system(size: 11))
                .foregroundStyle(MobileRecordingStyle.muted)
        }
    }

    private var footerStatus: String {
        if state.switching { return "正在读取机身规格" }
        if state.recording { return "录像中，停录后可切换" }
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

private struct CinemaRecordingSelection {
    var resolution: GH7RecordingResolution?
    var rateRaw: UInt32?

    func resolutions(in catalog: GH7RecordingFormatCatalog) -> [GH7RecordingResolution] {
        var seen = Set<GH7RecordingResolution>()
        return catalog.entries.map(\.resolution).filter { seen.insert($0).inserted }.sorted { $0.area > $1.area }
    }

    func rates(in catalog: GH7RecordingFormatCatalog) -> [UInt32] {
        Set(catalog.entries.filter { $0.resolution == resolution }.map(\.rateRaw)).sorted {
            let lhs = $0 & 0x7fff_ffff
            let rhs = $1 & 0x7fff_ffff
            return lhs == rhs ? $0 > $1 : lhs < rhs
        }
    }

    func filtered(in catalog: GH7RecordingFormatCatalog) -> [GH7RecordingFormatEntry] {
        catalog.entries.filter { $0.resolution == resolution && $0.rateRaw == rateRaw }
    }

    mutating func sync(with catalog: GH7RecordingFormatCatalog, reset: Bool = false) {
        let choices = resolutions(in: catalog)
        if reset || !choices.contains(where: { $0 == resolution }) {
            resolution = catalog.current?.resolution ?? choices.first
        }
        let rates = rates(in: catalog)
        if reset || !rates.contains(where: { $0 == rateRaw }) {
            rateRaw = catalog.current.map(\.rateRaw).flatMap { rates.contains($0) ? $0 : nil } ?? rates.first
        }
    }
}

private enum MobileRecordingStyle {
    static let cinemaBlue = Color(red: 45.0 / 255, green: 127.0 / 255, blue: 249.0 / 255)
    static let cinemaBlueSurface = cinemaBlue.opacity(0.17)
    static let muted = Color.white.opacity(0.57)
    static let ink = Color.white.opacity(0.96)
    static let line = Color.white.opacity(0.14)
    static let batteryRed = Color(red: 1, green: 0.28, blue: 0.32)
    static let batteryAmber = Color(red: 1, green: 0.68, blue: 0.23)
    static let amber = batteryAmber
}
