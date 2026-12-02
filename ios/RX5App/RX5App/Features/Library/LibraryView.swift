import RX5Kit
import SwiftUI

struct RecordingRoute: Hashable {
    let id: String
}

/// Plays the local MP4 of a recording; `baseName` is the `LocalVideo.id`.
struct PlayerRoute: Hashable {
    let baseName: String
}

struct LibraryView: View {
    @EnvironmentObject private var library: LibraryModel
    /// Value routes only (RecordingRoute, PlayerRoute), so pushes always live in `path`.
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            LibraryContent(path: $path)
                .tabBarClearance()
                .glassBackdrop(thumbnailOf: backdropFile)
                .hidesSystemBars()
                .statusBanners()
                .navigationDestination(for: RecordingRoute.self) { RecordingDetailView(groupID: $0.id) }
                .navigationDestination(for: PlayerRoute.self) { LocalVideoDestination(id: $0.baseName) }
        }
        .task {
            if library.phase == .idle { await library.refresh() }
        }
    }

    /// The hero's picture is the page background.
    private var backdropFile: RecordingFile? {
        let split = LibrarySplit(library.visibleGroups)
        return (split.hero ?? split.rest.first).flatMap(library.thumbnailFile(for:))
    }
}

/// The newest finished segment becomes the hero card; everything else goes to the grid, in
/// `visibleGroups` order (never re-sorted here).
private struct LibrarySplit {
    let hero: RecordingGroup?
    let rest: [RecordingGroup]

    init(_ visible: [RecordingGroup]) {
        let hero = visible.filter { !$0.isRecording }.max { $0.sequence < $1.sequence }
        self.hero = hero
        self.rest = hero.map { hero in visible.filter { $0.id != hero.id } } ?? visible
    }
}

private struct LibraryContent: View {
    @Binding var path: NavigationPath

    @EnvironmentObject private var library: LibraryModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: RX.Space.s14) {
                HStack(spacing: RX.Space.s8) {
                    ScreenTitle("影片")
                    Spacer(minLength: RX.Space.s8)
                    FilterMenu()
                }
                if library.phase == .loaded, library.hasActiveFilter {
                    ActiveFilters()
                }
                content
            }
            .padding(.horizontal, RX.Space.gutter)
            .padding(.top, RX.Space.s8)
            .padding(.bottom, RX.Space.s16)
        }
        .refreshable {
            if library.phase != .loading { await library.refresh() }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch library.phase {
        case .idle, .loading:
            LoadingSkeleton()
        case .failed(let message):
            StateView(icon: .symbol("exclamationmark.triangle", tint: RX.dangerText),
                      title: "讀不到影片清單", message: message,
                      actionTitle: "重新讀取", action: retry)
        case .loaded:
            RecordingGrid(path: $path)
        }
    }

    private func retry() {
        Task { await library.refresh() }
    }
}

private struct LoadingSkeleton: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: RX.Space.s12),
                            count: dynamicTypeSize.isAccessibilitySize ? 1 : 2)
        VStack(spacing: RX.Space.s14) {
            SkeletonBlock(cornerRadius: RX.Radius.hero, aspectRatio: 16.0 / 10.0)
            LazyVGrid(columns: columns, spacing: RX.Space.s12) {
                ForEach(0..<4, id: \.self) { _ in SkeletonBlock(aspectRatio: 4.0 / 3.0) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("讀取影片清單中")
    }
}

/// Groups of one recorder day, in `visibleGroups` order.
private struct DaySection: Identifiable {
    let day: Date
    var groups: [RecordingGroup]
    var id: String { groups.first?.id ?? "\(day)" }
}

private struct RecordingGrid: View {
    @Binding var path: NavigationPath

    @EnvironmentObject private var library: LibraryModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let visible = library.visibleGroups
        let split = LibrarySplit(visible)
        let columns = Array(repeating: GridItem(.flexible(), spacing: RX.Space.s12, alignment: .top),
                            count: dynamicTypeSize.isAccessibilitySize ? 1 : 2)
        VStack(alignment: .leading, spacing: RX.Space.s14) {
            if let error = library.refreshError {
                GlassNotice(text: "重新整理失敗:\(error)。下拉再試一次。")
            }
            if library.groups.isEmpty {
                StateView(icon: .symbol("film.stack"), title: "記錄器裡還沒有影片", message: "錄一段之後,下拉重新整理。")
            } else if visible.isEmpty {
                StateView(icon: .symbol("line.3.horizontal.decrease.circle"), title: "沒有符合的影片",
                          message: "換個條件,或清除篩選看全部影片。",
                          actionTitle: "清除篩選", action: library.clearFilters)
            } else {
                if let hero = split.hero {
                    Button {
                        open(hero)
                    } label: {
                        LibraryHeroCard(group: hero)
                    }
                    .buttonStyle(CardButtonStyle())
                }
                ForEach(Self.sections(of: split.rest)) { section in
                    SectionLabel(Self.title(of: section.day), token: RX.groupLabel, trailing: "\(section.groups.count) 組")
                    LazyVGrid(columns: columns, spacing: RX.Space.s12) {
                        ForEach(section.groups) { group in
                            Button {
                                open(group)
                            } label: {
                                RecordingTile(group: group)
                            }
                            .buttonStyle(CardButtonStyle())
                        }
                    }
                }
                Text("共 \(visible.count) 組 · \(library.newestFirst ? "新到舊" : "舊到新")")
                    .rxFont(RX.caption)
                    .foregroundStyle(RX.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, RX.Space.s8)
            }
        }
    }

    private func open(_ group: RecordingGroup) {
        path.append(RecordingRoute(id: group.id))
    }

    /// A new section starts whenever the start-of-day changes. If the recorder's clock was changed,
    /// the same day can appear twice; that is expected.
    private static func sections(of groups: [RecordingGroup]) -> [DaySection] {
        let calendar = Calendar.current
        var result: [DaySection] = []
        for group in groups {
            let day = calendar.startOfDay(for: group.startDate)
            if let last = result.last, last.day == day {
                result[result.count - 1].groups.append(group)
            } else {
                result.append(DaySection(day: day, groups: [group]))
            }
        }
        return result
    }

    private static func title(of day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "今天" }
        if Calendar.current.isDateInYesterday(day) { return "昨天" }
        return Format.day(day)
    }
}

/// The round 篩選與排序 button: lens, day, locked only, sort order, clear.
private struct FilterMenu: View {
    @EnvironmentObject private var library: LibraryModel

    var body: some View {
        Menu {
            Picker("鏡頭", selection: $library.lensFilter) {
                ForEach(LensFilter.allCases) { Text(Self.lensLabel($0)).tag($0) }
            }
            Picker("日期", selection: $library.dayFilter) {
                Text("全部日期").tag(Date?.none)
                ForEach(library.availableDays, id: \.self) { day in
                    Text(Format.day(day)).tag(Date?.some(day))
                }
            }
            .pickerStyle(.menu)
            Toggle(isOn: $library.lockedOnly) {
                Label("只看鎖定", systemImage: "lock")
            }
            Picker("排序", selection: $library.newestFirst) {
                Label("新到舊", systemImage: "arrow.down").tag(true)
                Label("舊到新", systemImage: "arrow.up").tag(false)
            }
            if library.hasActiveFilter {
                Button(action: library.clearFilters) {
                    Label("清除篩選", systemImage: "xmark")
                }
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .glassIconLabel()
                .overlay(alignment: .topTrailing) {
                    if library.hasActiveFilter {
                        Circle()
                            .fill(RX.accent)
                            .frame(width: 9, height: 9)
                            .offset(x: -4, y: 4)
                    }
                }
        }
        .accessibilityLabel("篩選與排序")
        .accessibilityValue(summary)
    }

    static func lensLabel(_ filter: LensFilter) -> String {
        switch filter {
        case .all: return "全部鏡頭"
        case .front: return "前鏡頭"
        case .rear: return "後鏡頭"
        }
    }

    private var summary: String {
        var parts: [String] = []
        if library.lensFilter != .all { parts.append(Self.lensLabel(library.lensFilter)) }
        if let day = library.dayFilter { parts.append(Format.day(day)) }
        if library.lockedOnly { parts.append("只看鎖定") }
        parts.append(library.newestFirst ? "新到舊" : "舊到新")
        return parts.joined(separator: ",")
    }
}

/// Chips for the filters in effect, so a filtered list never looks like missing videos.
private struct ActiveFilters: View {
    @EnvironmentObject private var library: LibraryModel

    var body: some View {
        VStack(alignment: .leading, spacing: RX.Space.s6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: RX.Space.s8) {
                    if library.lensFilter != .all {
                        chip(FilterMenu.lensLabel(library.lensFilter))
                    }
                    if let day = library.dayFilter {
                        chip(Format.day(day))
                    }
                    if library.lockedOnly {
                        chip("只看鎖定")
                    }
                    Button(action: library.clearFilters) {
                        Label("清除", systemImage: "xmark")
                            .rxFont(RX.chip)
                            .foregroundStyle(RX.accent)
                            .padding(.horizontal, RX.Space.s12)
                            .frame(minHeight: 32)
                            .glass(.control, in: Capsule(), interactive: true)
                            .frame(minHeight: RX.minTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(CardButtonStyle())
                    .accessibilityLabel("清除篩選")
                }
            }
            if library.lockedOnly {
                Text("鎖定標示僅供參考。")
                    .rxFont(RX.caption)
                    .foregroundStyle(RX.textSecondary)
            }
        }
    }

    private func chip(_ text: String) -> some View {
        Text(text)
            .rxFont(RX.chip)
            .foregroundStyle(RX.onAccent)
            .lineLimit(1)
            .padding(.horizontal, RX.Space.s12)
            .frame(minHeight: 32)
            .background(Capsule().fill(RX.accent))
            .accessibilityLabel("篩選:\(text)")
    }
}

#Preview("Loading skeleton") {
    ScrollView {
        LoadingSkeleton().padding(18)
    }
    .glassBackdrop(nil)
}
