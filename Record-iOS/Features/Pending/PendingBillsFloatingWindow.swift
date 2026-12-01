import SwiftUI

struct PendingBillsFloatingWindow: View {
    let items: [PendingBill]
    let onClose: () -> Void

    @State private var baseFrame: CGRect?
    @GestureState private var dragTranslation: CGSize = .zero
    @GestureState private var resizeTranslation: CGSize = .zero

    @AppStorage("pending.window.x") private var savedX = 0.0
    @AppStorage("pending.window.y") private var savedY = 0.0
    @AppStorage("pending.window.width") private var savedWidth = 0.0
    @AppStorage("pending.window.height") private var savedHeight = 0.0

    var body: some View {
        GeometryReader { geo in
            let available = CGSize(
                width: max(300, geo.size.width - 20),
                height: max(360, geo.size.height - 24)
            )
            let defaultFrame = CGRect(
                x: (geo.size.width - min(available.width, 560)) / 2,
                y: (geo.size.height - min(max(available.height * 0.82, 360), 720)) / 2,
                width: min(available.width, 560),
                height: min(max(available.height * 0.82, 360), 720)
            )
            let base = clampFrame(baseFrame ?? storedFrame ?? defaultFrame, geo: geo)
            let display = displayFrame(base: base, geo: geo)
            let displayOffset = CGSize(
                width: display.midX - geo.size.width / 2,
                height: display.midY - geo.size.height / 2
            )

            ZStack {
                VStack(spacing: 0) {
                    dragBar(geo: geo, base: base)
                    PendingBillsReviewView(items: items) {
                        saveFrame(base)
                        onClose()
                    }
                }
                .frame(width: display.width, height: display.height)
                .background(Theme.background)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(Theme.text3.opacity(0.16), lineWidth: 0.8)
                }
                .overlay(alignment: .bottomTrailing) {
                    resizeHandle(geo: geo, base: base)
                }
                .compositingGroup()
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
                .offset(x: displayOffset.width, y: displayOffset.height)
                .transaction { transaction in
                    transaction.animation = nil
                }
            }
        }
    }

    private var storedFrame: CGRect? {
        guard savedWidth > 0, savedHeight > 0 else { return nil }
        return CGRect(x: savedX, y: savedY, width: savedWidth, height: savedHeight)
    }

    private func displayFrame(base: CGRect, geo: GeometryProxy) -> CGRect {
        if dragTranslation != .zero {
            return clampFrame(
                CGRect(
                    x: base.minX + dragTranslation.width,
                    y: base.minY + dragTranslation.height,
                    width: base.width,
                    height: base.height
                ),
                geo: geo
            )
        }
        if resizeTranslation != .zero {
            return clampFrame(
                CGRect(
                    x: base.minX,
                    y: base.minY,
                    width: base.width + resizeTranslation.width,
                    height: base.height + resizeTranslation.height
                ),
                geo: geo
            )
        }
        return base
    }

    private func dragBar(geo: GeometryProxy, base: CGRect) -> some View {
        Capsule()
            .fill(Theme.text3.opacity(0.38))
            .frame(width: 38, height: 5)
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .background(Theme.surface)
            .contentShape(Rectangle())
            .gesture(dragGesture(geo: geo, base: base))
    }

    private func resizeHandle(geo: GeometryProxy, base: CGRect) -> some View {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(Theme.text3)
            .frame(width: 32, height: 32)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
            .gesture(resizeGesture(geo: geo, base: base))
            .padding(7)
    }

    private func dragGesture(geo: GeometryProxy, base: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($dragTranslation) { value, state, _ in
                state = value.translation
            }
            .onEnded { value in
                baseFrame = clampFrame(
                    CGRect(
                        x: base.minX + value.translation.width,
                        y: base.minY + value.translation.height,
                        width: base.width,
                        height: base.height
                    ),
                    geo: geo
                )
                if let baseFrame { saveFrame(baseFrame) }
            }
    }

    private func resizeGesture(geo: GeometryProxy, base: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($resizeTranslation) { value, state, _ in
                state = value.translation
            }
            .onEnded { value in
                baseFrame = clampFrame(
                    CGRect(
                        x: base.minX,
                        y: base.minY,
                        width: base.width + value.translation.width,
                        height: base.height + value.translation.height
                    ),
                    geo: geo
                )
                if let baseFrame { saveFrame(baseFrame) }
            }
    }

    private func clampFrame(_ frame: CGRect, geo: GeometryProxy) -> CGRect {
        let x = min(max(frame.minX, 8), max(8, geo.size.width - 300 - 8))
        let y = min(max(frame.minY, 8), max(8, geo.size.height - 360 - 8))
        let maxWidth = max(300, geo.size.width - x - 8)
        let maxHeight = max(360, geo.size.height - y - 24)
        return CGRect(
            x: x,
            y: y,
            width: min(max(frame.width, 300), maxWidth),
            height: min(max(frame.height, 360), maxHeight)
        )
    }

    private func saveFrame(_ frame: CGRect) {
        savedX = frame.minX
        savedY = frame.minY
        savedWidth = frame.width
        savedHeight = frame.height
    }
}
