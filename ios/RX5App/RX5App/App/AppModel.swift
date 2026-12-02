import Combine
import Foundation
import NetworkExtension
import RX5Kit
import SwiftUI

/// Owns the connection to the recorder: `RX5Client` (commands), `FileTransferQueue` (every file
/// request, one at a time) and `Heartbeat`. Views never talk to URLSession themselves.
final class AppModel: ObservableObject {
    enum Phase: Equatable {
        case disconnected
        case joiningWiFi
        case connecting
        case connected
    }

    @Published private(set) var phase = Phase.disconnected
    @Published private(set) var failure: ConnectFailure?
    /// 3037 == 3: the recorder is in playback mode and busy.
    @Published private(set) var recorderBusy = false
    /// Heartbeat reported two failures in a row; reconnect attempts are running.
    @Published private(set) var isReconnecting = false
    /// A read of 3037 failed (shown as a banner, not swallowed).
    @Published private(set) var statusNote: String?
    @Published private(set) var firmware: String?

    let endpoint: RX5Endpoint
    let client: RX5Client
    let queue: FileTransferQueue
    let thumbnails: ThumbnailStore
    let downloads: DownloadCenter
    let library: LibraryModel
    let localVideos: LocalVideoStore

    private var heartbeat: Heartbeat?
    private var heartbeatTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var connectTask: Task<Void, Never>?

    /// 記錄器的 WiFi 是開放網路(沒有密碼),名稱以 SNJRX 開頭(Cheng 的是 SNJRX<12 位 hex>)。
    private static let recorderSSIDPrefix = "SNJRX"
    private static let reconnectBackoff: [Duration] = [.seconds(2), .seconds(4), .seconds(8), .seconds(15)]

    init() {
        let endpoint = RX5Endpoint()
        let client = RX5Client(endpoint: endpoint, markerStore: UserDefaultsWriteMarker())
        let queue = FileTransferQueue(endpoint: endpoint)
        let thumbnails = ThumbnailStore(queue: queue)
        self.endpoint = endpoint
        self.client = client
        self.queue = queue
        self.thumbnails = thumbnails
        self.downloads = DownloadCenter(queue: queue, thumbnails: thumbnails)
        self.library = LibraryModel(client: client, thumbnails: thumbnails)
        self.localVideos = LocalVideoStore()
        self.library.onRefresh = { [weak self] in await self?.refreshWorkMode() }
        self.downloads.onVideoSaved = { [weak self] in self?.localVideos.reload() }
    }

    var isWorking: Bool { phase == .joiningWiFi || phase == .connecting }

    // MARK: connecting

    /// One-tap path: ask iOS to join the open recorder network by SSID prefix, then run the handshake.
    func joinAndConnect() {
        guard !isWorking else { return }
        failure = nil
        phase = .joiningWiFi
        connectTask = Task {
            let configuration = NEHotspotConfiguration(ssidPrefix: Self.recorderSSIDPrefix)
            configuration.joinOnce = false
            do {
                try await NEHotspotConfigurationManager.shared.apply(configuration)
            } catch where ConnectFailure.hotspotCode(of: error) == .alreadyAssociated {
                // Already on this network: that is what we wanted.
            } catch {
                fail(ConnectFailure(hotspotError: error))
                return
            }
            await runHandshake(retryTransientErrors: true)
        }
    }

    /// Second path: the user already joined the recorder's WiFi in Settings.
    func connectDirectly() {
        guard !isWorking else { return }
        failure = nil
        connectTask = Task { await runHandshake(retryTransientErrors: false) }
    }

    /// Right after joining a network the route is not always ready, so a few transient failures are retried.
    /// A fingerprint mismatch is never retried.
    private func runHandshake(retryTransientErrors: Bool) async {
        phase = .connecting
        let attempts = retryTransientErrors ? 4 : 1
        for attempt in 1...attempts {
            do {
                let info = try await client.connect()
                didConnect(info)
                return
            } catch RX5Error.notRX5(let detail) {
                fail(ConnectFailure(connectError: RX5Error.notRX5(detail)))
                return
            } catch is CancellationError {
                return
            } catch {
                if attempt == attempts {
                    fail(ConnectFailure(connectError: error))
                    return
                }
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }

    private func fail(_ failure: ConnectFailure) {
        self.failure = failure
        phase = .disconnected
    }

    private func didConnect(_ info: ConnectionInfo) {
        firmware = info.fingerprint
        failure = nil
        phase = .connected
        startHeartbeat()
        // disconnect() paused thumbnails; lift that pause (no download can be running right after connecting).
        thumbnails.resume()
        Task { await refreshWorkMode() }
    }

    /// Back to the connect screen (user request, or the recorder turned out to be something else).
    func disconnect() {
        connectTask?.cancel()
        reconnectTask?.cancel()
        heartbeatTask?.cancel()
        heartbeat?.stop()
        heartbeat = nil
        downloads.cancel()
        thumbnails.pause()
        library.reset()
        isReconnecting = false
        recorderBusy = false
        statusNote = nil
        phase = .disconnected
    }

    // MARK: status

    /// 3037 once on connect and on every library refresh. Value 3 means playback mode (busy).
    func refreshWorkMode() async {
        do {
            let response = try await client.function(.workMode)
            recorderBusy = response.intValue == 3
            statusNote = nil
        } catch is CancellationError {
            return
        } catch {
            statusNote = "讀不到記錄器狀態:\(ErrorText.describe(error))"
        }
    }

    // MARK: heartbeat and reconnecting

    private func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeat?.stop()
        let heartbeat = Heartbeat(client: client)
        self.heartbeat = heartbeat
        heartbeat.start()
        heartbeatTask = Task {
            for await state in heartbeat.states {
                switch state {
                case .disconnected: beginReconnecting()
                case .connected: if isReconnecting { endReconnecting() }
                }
            }
        }
    }

    private func beginReconnecting() {
        guard phase == .connected, !isReconnecting else { return }
        isReconnecting = true
        reconnectTask = Task {
            var attempt = 0
            while !Task.isCancelled {
                let delay = Self.reconnectBackoff[min(attempt, Self.reconnectBackoff.count - 1)]
                try? await Task.sleep(for: delay)
                if Task.isCancelled { return }
                attempt += 1
                do {
                    let info = try await client.connect()
                    firmware = info.fingerprint
                    endReconnecting()
                    return
                } catch RX5Error.notRX5(let detail) {
                    // The network now answers as something else: stop talking to it.
                    disconnect()
                    failure = ConnectFailure(connectError: RX5Error.notRX5(detail))
                    return
                } catch is CancellationError {
                    return
                } catch {
                    continue // still unreachable; the banner stays and the next attempt backs off
                }
            }
        }
    }

    private func endReconnecting() {
        reconnectTask?.cancel()
        reconnectTask = nil
        isReconnecting = false
        Task { await refreshWorkMode() }
    }
}

extension AppModel {
    /// Why a recorder write (layout switch or recording setting) cannot start right now (nil = allowed).
    /// Shared by the live screen's mode bar and the settings page so both refuse in the same states.
    /// `RecorderStatus.isWriting` (one write at a time) is checked by the caller.
    func writeBlockReason(downloadsBusy: Bool) -> String? {
        if isReconnecting { return "重新連線中,連上後再修改。" }
        if recorderBusy { return "記錄器在回放模式,先不修改。" }
        if downloadsBusy { return "下載中,下載完再修改。" }
        return nil
    }
}
