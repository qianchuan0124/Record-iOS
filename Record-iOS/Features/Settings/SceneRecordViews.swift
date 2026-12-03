import AVFoundation
import AVKit
import ImageIO
import SwiftUI
import UIKit

extension SceneRecordMediaKind {
    static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "avi"]

    static func resolved(_ declared: SceneRecordMediaKind, url: URL?) -> SceneRecordMediaKind {
        guard declared == .image, let url else { return declared }
        return videoExtensions.contains(url.pathExtension.lowercased()) ? .video : declared
    }
}

struct SceneMediaPreview: View {
    let url: URL?
    let kind: SceneRecordMediaKind
    var height: CGFloat = 220
    var width: CGFloat? = nil
    var interactive: Bool = true
    var showsBorder: Bool = true

    @State private var showViewer = false

    private var isVideo: Bool {
        SceneRecordMediaKind.resolved(kind, url: url) == .video
    }

    var body: some View {
        if interactive {
            Button {
                guard url != nil else { return }
                showViewer = true
            } label: {
                preview
            }
            .buttonStyle(.plain)
            .fullScreenCover(isPresented: $showViewer) {
                if let url {
                    SceneMediaViewer(url: url, kind: isVideo ? .video : .image)
                }
            }
        } else {
            preview
        }
    }

    private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Theme.subtle)
            if let url {
                SceneMediaThumbnail(
                    url: url,
                    kind: kind,
                    targetSize: CGSize(
                        width: width ?? max(1, UIScreen.main.bounds.width - 32),
                        height: height
                    )
                )
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 28))
                    .foregroundStyle(Theme.text3)
            }
            if isVideo, url != nil {
                Image(systemName: "play.fill")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .background(.black.opacity(0.48), in: Circle())
            }
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            if showsBorder {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Theme.text3.opacity(0.10), lineWidth: 0.8)
            }
        }
    }
}

private struct SceneMediaThumbnail: View {
    let url: URL
    let kind: SceneRecordMediaKind
    let targetSize: CGSize
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            } else {
                ProgressView()
            }
        }
        .task(id: url) {
            image = await SceneMediaThumbnail.makeThumbnail(
                url,
                kind: kind,
                targetSize: targetSize,
                displayScale: displayScale
            )
        }
    }

    static func makeThumbnail(
        _ url: URL,
        kind: SceneRecordMediaKind,
        targetSize: CGSize,
        displayScale: CGFloat
    ) async -> UIImage? {
        if kind == .image {
            return await Task.detached(priority: .userInitiated) {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                let maxPixelSize = thumbnailPixelSize(
                    source: source,
                    targetSize: targetSize,
                    displayScale: displayScale
                )
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                    kCGImageSourceCreateThumbnailWithTransform: true
                ]
                guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                    return nil
                }
                guard let cropped = croppedToAspect(cgImage, targetSize: targetSize) else {
                    return UIImage(cgImage: cgImage)
                }
                return UIImage(cgImage: cropped)
            }.value
        }

        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = CGSize(
            width: targetSize.width * displayScale,
            height: targetSize.height * displayScale
        )
        guard let (cgImage, _) = try? await generator.image(at: .zero) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    private nonisolated static func croppedToAspect(_ image: CGImage, targetSize: CGSize) -> CGImage? {
        guard targetSize.width > 0, targetSize.height > 0 else { return nil }
        let imageWidth = CGFloat(image.width)
        let imageHeight = CGFloat(image.height)
        let targetAspect = targetSize.width / targetSize.height
        let imageAspect = imageWidth / imageHeight
        let cropRect: CGRect
        if imageAspect > targetAspect {
            let width = imageHeight * targetAspect
            cropRect = CGRect(x: (imageWidth - width) / 2, y: 0, width: width, height: imageHeight)
        } else {
            let height = imageWidth / targetAspect
            cropRect = CGRect(x: 0, y: (imageHeight - height) / 2, width: imageWidth, height: height)
        }
        return image.cropping(to: cropRect.integral)
    }

    private nonisolated static func thumbnailPixelSize(
        source: CGImageSource,
        targetSize: CGSize,
        displayScale: CGFloat
    ) -> Int {
        let targetWidth = max(1, targetSize.width) * displayScale
        let targetHeight = max(1, targetSize.height) * displayScale
        let fallback = Int(max(targetWidth, targetHeight) * 2)
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let pixelWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let pixelHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              pixelWidth > 0,
              pixelHeight > 0 else {
            return max(480, min(fallback, 6000))
        }

        let imageAspect = pixelWidth / pixelHeight
        let targetAspect = targetWidth / targetHeight
        let longSide = imageAspect < targetAspect
            ? targetWidth / imageAspect
            : targetHeight * imageAspect
        return max(480, min(Int(longSide.rounded(.up)), 6000))
    }
}

struct SceneVideoPlayer: View {
    let url: URL
    @State private var player: AVPlayer
    @State private var isPlaying = false
    @State private var duration: Double = 0
    @State private var currentTime: Double = 0
    @State private var isSeeking = false
    @State private var timeObserver: Any?

    init(url: URL) {
        self.url = url
        _player = State(initialValue: AVPlayer(url: url))
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ScenePlayerLayerView(player: player)

            VStack(spacing: 0) {
                Spacer(minLength: 0)

                HStack(spacing: 10) {
                    Text(timeText(currentTime))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .monospacedDigit()

                    Slider(
                        value: Binding(
                            get: { currentTime },
                            set: { currentTime = $0 }
                        ),
                        in: 0...max(duration, 0.01),
                        onEditingChanged: { editing in
                            isSeeking = editing
                            if editing {
                                player.pause()
                                isPlaying = false
                            } else {
                                seek(to: currentTime)
                            }
                        }
                    )
                    .tint(.white)
                    .disabled(duration <= 0)
                    .onChange(of: currentTime) { _, value in
                        guard isSeeking else { return }
                        seek(to: value)
                    }

                    Text(timeText(duration))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.65))
                        .monospacedDigit()

                    Button {
                        if isPlaying {
                            player.pause()
                            isPlaying = false
                        } else {
                            player.play()
                            isPlaying = true
                        }
                    } label: {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 46, height: 46)
                            .background(.black.opacity(0.55), in: Circle())
                            .overlay {
                                Circle()
                                    .stroke(.white.opacity(0.35), lineWidth: 1)
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isPlaying ? "暂停" : "播放")
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
                .padding(.top, 28)
                .background(
                    LinearGradient(
                        colors: [.clear, .black.opacity(0.62)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
        }
        .background(Color.black)
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { _ in
            isPlaying = false
            currentTime = duration
        }
        .task {
            guard let item = player.currentItem,
                  let loaded = try? await item.asset.load(.duration) else { return }
            let seconds = CMTimeGetSeconds(loaded)
            guard seconds.isFinite, seconds > 0 else { return }
            duration = seconds
        }
        .onAppear {
            timeObserver = player.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 0.1, preferredTimescale: 600),
                queue: .main
            ) { time in
                guard !isSeeking else { return }
                let seconds = CMTimeGetSeconds(time)
                guard seconds.isFinite else { return }
                currentTime = min(max(0, seconds), duration)
            }
        }
        .onDisappear {
            if let timeObserver {
                player.removeTimeObserver(timeObserver)
                self.timeObserver = nil
            }
            player.pause()
        }
    }

    private func seek(to seconds: Double) {
        let target = CMTime(seconds: max(0, min(seconds, duration)), preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func timeText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct ScenePlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> ScenePlayerView {
        let view = ScenePlayerView()
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ uiView: ScenePlayerView, context: Context) {
        uiView.playerLayer.player = player
    }
}

private final class ScenePlayerView: UIView {
    override class var layerClass: AnyClass {
        AVPlayerLayer.self
    }

    var playerLayer: AVPlayerLayer {
        layer as! AVPlayerLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        playerLayer.videoGravity = .resizeAspect
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private struct SceneMediaViewer: View {
    @Environment(\.dismiss) private var dismiss
    let url: URL
    let kind: SceneRecordMediaKind

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if kind == .video {
                    SceneVideoPlayer(url: url)
                        .ignoresSafeArea()
                } else if let image = UIImage(contentsOfFile: url.path) {
                    ZoomableImage(image: image)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.Common.close) { dismiss() }
                        .foregroundStyle(.white)
                }
            }
            .toolbarBackground(.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
        }
    }
}

private struct ZoomableImage: View {
    let image: UIImage
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: geo.size.width, height: geo.size.height)
                .scaleEffect(scale)
                .offset(offset)
                .contentShape(Rectangle())
                .gesture(
                    SimultaneousGesture(
                        MagnificationGesture()
                            .onChanged { value in
                                scale = min(max(lastScale * value, 1), 5)
                                offset = clamped(offset, in: geo.size)
                            }
                            .onEnded { _ in
                                lastScale = scale
                                offset = clamped(offset, in: geo.size)
                                lastOffset = offset
                            },
                        DragGesture(minimumDistance: 12)
                            .onChanged { value in
                                guard scale > 1 else { return }
                                offset = clamped(
                                    CGSize(
                                        width: lastOffset.width + value.translation.width,
                                        height: lastOffset.height + value.translation.height
                                    ),
                                    in: geo.size
                                )
                            }
                            .onEnded { _ in
                                offset = clamped(offset, in: geo.size)
                                lastOffset = offset
                            }
                    )
                )
                .simultaneousGesture(
                    TapGesture(count: 2)
                        .onEnded {
                            let target = widthFitScale(in: geo.size)
                            let isWidthAligned = abs(scale - target) < 0.02 &&
                                abs(offset.width) < 1 &&
                                abs(offset.height) < 1
                            let nextScale = isWidthAligned ? 1 : target
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.84)) {
                                scale = nextScale
                                lastScale = nextScale
                                offset = .zero
                                lastOffset = .zero
                            }
                        }
                )
        }
    }

    private func widthFitScale(in size: CGSize) -> CGFloat {
        let fitted = fittedImageSize(in: size)
        guard fitted.width > 0 else { return 1 }
        return min(max(size.width / fitted.width, 1), 5)
    }

    private func fittedImageSize(in size: CGSize) -> CGSize {
        let imageSize = image.size
        guard imageSize.width > 0, imageSize.height > 0, size.width > 0, size.height > 0 else {
            return size
        }
        let imageAspect = imageSize.width / imageSize.height
        let viewAspect = size.width / size.height
        if imageAspect > viewAspect {
            return CGSize(width: size.width, height: size.width / imageAspect)
        }
        return CGSize(width: size.height * imageAspect, height: size.height)
    }

    private func clamped(_ value: CGSize, in size: CGSize) -> CGSize {
        guard scale > 1 else { return .zero }
        let fitted = fittedImageSize(in: size)
        let contentWidth = fitted.width * scale
        let contentHeight = fitted.height * scale
        let maxX = max(0, (contentWidth - size.width) / 2)
        let maxY = max(0, (contentHeight - size.height) / 2)
        return CGSize(
            width: min(max(value.width, -maxX), maxX),
            height: min(max(value.height, -maxY), maxY)
        )
    }
}

struct SceneRecordRow: View {
    let record: SceneRecognitionRecord
    let mediaURL: URL?

    var body: some View {
        HStack(spacing: 11) {
            SceneMediaPreview(
                url: mediaURL,
                kind: record.mediaKind,
                height: 54,
                width: 76,
                interactive: false
            )
            .frame(width: 76)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(record.source.title)
                        .font(AppFont.important)
                        .foregroundStyle(Theme.text)
                    if record.processedAt != nil {
                        Text(L10n.Scene.processed)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Theme.income)
                            .padding(.horizontal, 5)
                            .frame(height: 17)
                            .background(Theme.income.opacity(0.12), in: Capsule())
                    }
                }
                Text("\(record.bills.count) 笔 · \(record.createdAt.formatted(date: .numeric, time: .shortened))")
                    .font(AppFont.small)
                    .foregroundStyle(Theme.text3)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.text3)
        }
        .padding(10)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Theme.border, lineWidth: 1)
        }
    }
}
