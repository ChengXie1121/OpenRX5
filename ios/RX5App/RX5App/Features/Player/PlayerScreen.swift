import AVFoundation
import AVKit
import SwiftUI

/// Plays a downloaded MP4 and offers the two things you do with it: save to Photos, delete the local copy.
struct PlayerScreen: View {
    let video: LocalVideo

    @EnvironmentObject private var localVideos: LocalVideoStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Created on first appearance, not in init: a NavigationLink may build this view many times
    /// without ever showing it, and each AVPlayer opens the file.
    @State private var player: AVPlayer?
    @StateObject private var saver = PhotoSaveTask()
    @State private var problem: String?
    @State private var confirmingDelete = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: RX.Radius.hero, style: .continuous)
        ScrollView {
            VStack(alignment: .leading, spacing: RX.Space.s16) {
                Group {
                    if let player {
                        VideoPlayer(player: player)
                    } else {
                        RX.videoBlack
                    }
                }
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .background(RX.videoBlack)
                .clipShape(shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 1))

                VStack(alignment: .leading, spacing: 2) {
                    Text(subtitle)
                        .rxFont(RX.meta)
                        .foregroundStyle(RX.textSecondary)
                    ScreenTitle(video.start.map(Format.clockSeconds) ?? video.baseName, token: RX.detailTitle)
                        .accessibilityLabel(video.title)
                }

                GlassCard {
                    LocalMediaReader(video: video) { info in
                        readouts(info)
                    }
                }

                Button {
                    saver.save(video)
                } label: {
                    SaveToPhotosLabel(isSaving: saver.isSaving)
                }
                .buttonStyle(PrimaryButtonStyle(showsActive: saver.isSaving))
                .disabled(saver.isSaving)

                if let result = saver.result {
                    PhotoSaveResultView(result: result)
                }
                if let problem {
                    GlassNotice(text: problem, tone: .danger)
                        .transition(.opacity)
                }

                VStack(spacing: RX.Space.s8) {
                    Button(role: .destructive, action: askDelete) {
                        Text("刪除手機裡的這份")
                    }
                    .buttonStyle(GlassButtonStyle(destructive: true))
                    Text("記錄器上的原始檔不會被刪。")
                        .rxFont(RX.caption)
                        .foregroundStyle(RX.textSecondary)
                }
                .padding(.top, RX.Space.s16)
            }
            .padding(.horizontal, RX.Space.gutter)
            .padding(.bottom, RX.Space.s16)
            .animation(RX.Motion.anim(RX.Motion.iconSwap, reduce: reduceMotion), value: saver.result)
        }
        .tabBarClearance()
        .glassBackdrop(localVideo: video)
        .hidesSystemBars()
        .backButtonHeader("返回")
        .confirmationDialog("刪除這個本機影片?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("刪除本機檔", role: .destructive, action: deleteLocalCopy)
            Button("保留", role: .cancel) {}
        } message: {
            Text("只刪除手機裡的複本,記錄器上的原始檔不受影響。已經存到「照片」的不會被刪。")
        }
        .onAppear(perform: startPlayback)
        .onDisappear { player?.pause() }
        .announcesPhotoSave(saver.result)
        .onChange(of: problem) { text in
            if let text { Announce.say(text) }
        }
    }

    private var subtitle: String {
        let day = video.start.map(Format.shortDay)
        let lens = video.lens.map { "\($0.label)鏡頭" }
        return [day, lens].compactMap { $0 }.joined(separator: "・")
    }

    private func readouts(_ info: LocalMediaInfo?) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: RX.Space.s12))
            : AnyLayout(HStackLayout(alignment: .top, spacing: RX.Space.s16))
        return layout {
            InfoReadout(label: "開始", value: video.start.map(Format.clockSeconds) ?? "—")
            InfoReadout(label: "長度", value: info?.duration.map(Format.videoLength) ?? "—")
            InfoReadout(label: "大小", value: Format.bytes(video.size))
        }
    }

    private func startPlayback() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            problem = "無法設定音訊播放:\(error.localizedDescription)"
        }
        if player == nil { player = AVPlayer(url: video.url) }
        player?.play()
    }

    private func askDelete() {
        confirmingDelete = true
    }

    private func deleteLocalCopy() {
        player?.pause()
        if let error = localVideos.delete(video) {
            problem = error
        } else {
            dismiss()
        }
    }
}
