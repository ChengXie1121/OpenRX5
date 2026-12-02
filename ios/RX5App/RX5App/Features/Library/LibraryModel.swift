import Combine
import Foundation
import RX5Kit

enum LensFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case front = "前"
    case rear = "後"
    var id: String { rawValue }
}

/// The recorder's file list (3015), grouped into front/rear pairs, with sort and filters.
final class LibraryModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var groups: [RecordingGroup] = []
    /// Set when a refresh fails while an older list is still shown.
    @Published private(set) var refreshError: String?

    @Published var newestFirst = true
    @Published var lensFilter = LensFilter.all
    /// Start of the chosen day; nil means every day.
    @Published var dayFilter: Date?
    @Published var lockedOnly = false

    /// Called after each successful or failed list read (the app re-reads 3037 there).
    var onRefresh: (() async -> Void)?

    private let client: RX5Client
    private let thumbnails: ThumbnailStore
    private let calendar = Calendar(identifier: .gregorian)

    init(client: RX5Client, thumbnails: ThumbnailStore) {
        self.client = client
        self.thumbnails = thumbnails
    }

    // MARK: loading

    func refresh() async {
        if groups.isEmpty { phase = .loading }
        thumbnails.forgetFailures()
        do {
            let files = try await client.listRecordings()
            groups = RecordingGroup.group(files)
            phase = .loaded
            refreshError = nil
            if let day = dayFilter, !availableDays.contains(day) { dayFilter = nil }
        } catch is CancellationError {
            // Pull to refresh was interrupted; keep what is shown.
            if groups.isEmpty { phase = .idle }
        } catch {
            let message = ErrorText.describe(error)
            if groups.isEmpty { phase = .failed(message) } else { refreshError = message }
        }
        await onRefresh?()
    }

    func reset() {
        phase = .idle
        groups = []
        refreshError = nil
    }

    func group(id: String) -> RecordingGroup? {
        groups.first { $0.id == id }
    }

    // MARK: view data

    var availableDays: [Date] {
        Set(groups.map { calendar.startOfDay(for: $0.startDate) }).sorted(by: >)
    }

    var visibleGroups: [RecordingGroup] {
        let filtered = groups.filter { group in
            switch lensFilter {
            case .all: break
            case .front: if group.front == nil { return false }
            case .rear: if group.rear == nil { return false }
            }
            if let day = dayFilter, calendar.startOfDay(for: group.startDate) != day { return false }
            if lockedOnly, !group.isLocked { return false }
            return true
        }
        // `group(_:)` returns oldest first by the recorder's running number, which stays right
        // even when the recorder's clock was reset and file names say 2021.
        return newestFirst ? filtered.reversed() : filtered
    }

    var hasActiveFilter: Bool { lensFilter != .all || dayFilter != nil || lockedOnly }

    func clearFilters() {
        lensFilter = .all
        dayFilter = nil
        lockedOnly = false
    }

    /// The file whose first frame stands for the group: front, or rear if there is no front
    /// (rear first when only rear is selected).
    func thumbnailFile(for group: RecordingGroup) -> RecordingFile? {
        lensFilter == .rear ? (group.rear ?? group.front) : (group.front ?? group.rear)
    }
}
