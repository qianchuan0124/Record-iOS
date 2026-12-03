import SwiftUI

struct PendingBillsFloatingButton: View {
    let count: Int
    let isAnalyzing: Bool
    let containerSize: CGSize
    let onOpen: () -> Void

    @AppStorage("pending.button.x") private var savedX = -1.0
    @AppStorage("pending.button.y") private var savedY = -1.0
    @AppStorage("pending.button.collapsed") private var savedCollapsed = false
    @AppStorage("pending.button.edge") private var savedEdge = "right"

    @State private var visualCenter: CGPoint?
    @State private var dragStartCenter: CGPoint?

    private let collapsedWidth: CGFloat = 44
    private let expandedWidth: CGFloat = 128
    private let buttonHeight: CGFloat = 44
    private let edgeInset: CGFloat = 6
    private let bottomInset: CGFloat = 84
    private let snapDistance: CGFloat = 80

    private var buttonWidth: CGFloat {
        savedCollapsed ? collapsedWidth : expandedWidth
    }

    private var resolvedCenter: CGPoint {
        if savedCollapsed {
            return CGPoint(
                x: edge == .left ? collapsedWidth / 2 + edgeInset : containerSize.width - collapsedWidth / 2 - edgeInset,
                y: resolvedY
            )
        }
        if savedX >= 0, savedY >= 0 {
            return CGPoint(x: savedX, y: resolvedY)
        }
        return defaultCenter
    }

    private var edge: HorizontalEdge {
        savedEdge == "left" ? .left : .right
    }

    private var resolvedY: CGFloat {
        let value = savedY >= 0 ? savedY : defaultCenter.y
        return clamp(CGPoint(x: 0, y: value), width: 0).y
    }

    private var defaultCenter: CGPoint {
        CGPoint(
            x: max(edgeInset + expandedWidth / 2, containerSize.width - 16 - expandedWidth / 2),
            y: max(100, containerSize.height - bottomInset - buttonHeight / 2)
        )
    }

    var body: some View {
        buttonContent
            .frame(width: buttonWidth, height: buttonHeight)
            .background(Theme.brandGradient, in: Capsule())
            .shadow(color: .black.opacity(0.18), radius: 10, y: 5)
            .contentShape(Capsule())
            .position(visualCenter ?? resolvedCenter)
            .animation(.easeInOut(duration: 0.22), value: savedCollapsed)
            .onAppear {
                visualCenter = resolvedCenter
            }
            .onChange(of: containerSize) { _, _ in
                guard dragStartCenter == nil else { return }
                visualCenter = resolvedCenter
            }
            .gesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { value in
                        if dragStartCenter == nil {
                            dragStartCenter = visualCenter ?? resolvedCenter
                        }
                        guard let base = dragStartCenter else { return }
                        visualCenter = clamp(
                            CGPoint(
                                x: base.x + value.translation.width,
                                y: base.y + value.translation.height
                            ),
                            width: buttonWidth
                        )
                    }
                    .onEnded { _ in
                        finishDrag(visualCenter ?? resolvedCenter)
                        dragStartCenter = nil
                    }
            )
            .onTapGesture {
                guard !isAnalyzing else { return }
                if savedCollapsed {
                    expand()
                } else {
                    onOpen()
                }
            }
            .accessibilityLabel(isAnalyzing ? L10n.Pending.analyzing : L10n.Pending.count(count))
    }

    private var buttonContent: some View {
        HStack(spacing: 6) {
            Group {
                if isAnalyzing {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                } else {
                    Image(systemName: "tray.and.arrow.down.fill")
                        .font(.system(size: 16, weight: .semibold))
                }
            }
            .frame(width: 20, height: buttonHeight)

            if !savedCollapsed {
                Text(isAnalyzing ? L10n.Pending.analyzing : L10n.Pending.count(count))
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
                    .transition(
                        .asymmetric(
                            insertion: .move(edge: .trailing).combined(with: .opacity),
                            removal: .move(edge: .trailing).combined(with: .opacity)
                        )
                    )
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, savedCollapsed ? 12 : 14)
        .frame(width: buttonWidth, height: buttonHeight, alignment: .center)
        .clipShape(Capsule())
        .overlay(alignment: .topTrailing) {
            if savedCollapsed, !isAnalyzing, count > 0 {
                Text("\(count)")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .frame(minWidth: 15, minHeight: 15)
                    .background(Color.black.opacity(0.38), in: Capsule())
                    .offset(x: -1, y: 1)
                    .transition(.scale(scale: 0.7).combined(with: .opacity))
            }
        }
    }

    private func finishDrag(_ candidate: CGPoint) {
        let clamped = clamp(candidate, width: buttonWidth)
        if clamped.x <= snapDistance {
            savedCollapsed = true
            savedEdge = "left"
            savedY = clamped.y
            withAnimation(.easeInOut(duration: 0.22)) {
                visualCenter = collapsedCenter(edge: .left, y: clamped.y)
            }
        } else if clamped.x >= containerSize.width - snapDistance {
            savedCollapsed = true
            savedEdge = "right"
            savedY = clamped.y
            withAnimation(.easeInOut(duration: 0.22)) {
                visualCenter = collapsedCenter(edge: .right, y: clamped.y)
            }
        } else {
            savedCollapsed = false
            savedX = clamped.x
            savedY = clamped.y
            withAnimation(.easeInOut(duration: 0.22)) {
                visualCenter = clamp(clamped, width: expandedWidth)
            }
        }
    }

    private func expand() {
        let target = clamp(
            CGPoint(
                x: edge == .left
                    ? edgeInset + expandedWidth / 2
                    : containerSize.width - edgeInset - expandedWidth / 2,
                y: resolvedY
            ),
            width: expandedWidth
        )
        withAnimation(.easeInOut(duration: 0.22)) {
            savedCollapsed = false
            savedX = target.x
            visualCenter = target
        }
    }

    private func collapsedCenter(edge: HorizontalEdge, y: CGFloat) -> CGPoint {
        CGPoint(
            x: edge == .left ? collapsedWidth / 2 + edgeInset : containerSize.width - collapsedWidth / 2 - edgeInset,
            y: clamp(CGPoint(x: 0, y: y), width: collapsedWidth).y
        )
    }

    private func clamp(_ point: CGPoint, width: CGFloat) -> CGPoint {
        let halfWidth = max(width, 1) / 2
        let x = min(max(point.x, halfWidth + edgeInset), max(halfWidth + edgeInset, containerSize.width - halfWidth - edgeInset))
        let y = min(max(point.y, 84), max(84, containerSize.height - bottomInset - buttonHeight / 2))
        return CGPoint(x: x, y: y)
    }

    private enum HorizontalEdge {
        case left
        case right
    }
}
