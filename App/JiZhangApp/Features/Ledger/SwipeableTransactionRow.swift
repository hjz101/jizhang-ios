import SwiftUI

struct SwipeableTransactionRow<Content: View>: View {
    let isSwipeEnabled: Bool
    let canEdit: Bool
    let canDuplicate: Bool
    let onDuplicate: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var offsetX: CGFloat = 0
    @State private var isDraggingHorizontally: Bool?

    private var actionCount: Int {
        1 + (canEdit ? 1 : 0) + (canDuplicate ? 1 : 0)
    }

    private var revealWidth: CGFloat {
        CGFloat(actionCount) * 64
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            if offsetX < -4 {
                HStack(spacing: 0) {
                    if canDuplicate {
                        actionButton(title: "再记", icon: "doc.on.doc.fill", color: .teal) {
                            closeRow()
                            onDuplicate()
                        }
                    }
                    if canEdit {
                        actionButton(title: "编辑", icon: "pencil", color: .blue) {
                            closeRow()
                            onEdit()
                        }
                    }
                    actionButton(title: "删除", icon: "trash.fill", color: .red) {
                        closeRow()
                        onDelete()
                    }
                }
                .frame(width: revealWidth)
            }

            content()
                .background(Color.clear)
                .offset(x: offsetX)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 16, coordinateSpace: .local)
                        .onChanged { value in
                            guard isSwipeEnabled else { return }
                            if isDraggingHorizontally == nil {
                                let dx = abs(value.translation.width)
                                let dy = abs(value.translation.height)
                                isDraggingHorizontally = dx > dy * 1.35
                            }
                            guard isDraggingHorizontally == true else { return }
                            let base: CGFloat = offsetX <= -revealWidth / 2 ? -revealWidth : 0
                            let proposed = base + value.translation.width
                            offsetX = min(0, max(-revealWidth - 16, proposed))
                        }
                        .onEnded { value in
                            defer { isDraggingHorizontally = nil }
                            guard isSwipeEnabled, isDraggingHorizontally == true else { return }
                            withAnimation(.snappy(duration: 0.22)) {
                                if value.translation.width < -36 || offsetX < -revealWidth * 0.45 {
                                    offsetX = -revealWidth
                                } else {
                                    offsetX = 0
                                }
                            }
                        }
                )
        }
        .clipped()
        .onChange(of: isSwipeEnabled) { _, enabled in
            if !enabled && offsetX != 0 {
                closeRow()
            }
        }
    }

    private func actionButton(title: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                Text(title)
                    .font(.caption2.weight(.semibold))
            }
            .foregroundStyle(.white)
            .frame(width: 64)
            .frame(maxHeight: .infinity)
            .background(color)
        }
        .buttonStyle(.plain)
    }

    private func closeRow() {
        withAnimation(.snappy(duration: 0.2)) {
            offsetX = 0
        }
    }
}
