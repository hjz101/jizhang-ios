import LedgerCore
import SwiftUI

struct ImportBatchHistoryView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    @State private var batches: [ImportBatch] = []
    @State private var pendingRevertBatch: ImportBatch?
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    var body: some View {
        let income = environment.themeAccent.incomeColor(for: colorScheme)

        ZStack {
            LiquidGlassBackground()

            ScrollView {
                LazyVStack(spacing: 14) {
                    if let statusMessage {
                        Label(statusMessage, systemImage: "checkmark.circle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(income)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: income, padding: 12, cornerRadius: 18)
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .liquidGlassTintedCard(tint: .red, padding: 12, cornerRadius: 18)
                    }

                    if batches.isEmpty {
                        ContentUnavailableView(
                            "暂无导入记录",
                            systemImage: "tray.and.arrow.down",
                            description: Text("导入账单后可在此查看批次明细，并支持一键撤销。")
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .cardContainerStyle(padding: 12, cornerRadius: 24)
                    } else {
                        ForEach(batches) { batch in
                            batchCard(batch)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("导入历史")
        .navigationBarTitleDisplayMode(.inline)
        .alert(
            "确认撤销导入批次",
            isPresented: Binding(
                get: { pendingRevertBatch != nil },
                set: { if !$0 { pendingRevertBatch = nil } }
            ),
            presenting: pendingRevertBatch
        ) { batch in
            Button("取消", role: .cancel) {
                pendingRevertBatch = nil
            }
            Button("确认撤销", role: .destructive) {
                pendingRevertBatch = nil
                revertBatch(batch)
            }
        } message: { batch in
            Text("将撤销「\(batch.fileName)」导入的 \(batch.importedCount) 笔流水。若其中有支出已被其他退款或报销单引用，系统会自动跳过并保留。")
        }
        .task(id: "\(environment.activeLedgerID)-\(environment.refreshToken)") {
            loadBatches()
        }
    }

    private func batchCard(_ batch: ImportBatch) -> some View {
        let isReverted = batch.status == "reverted"
        let source = BillSource(rawValue: batch.sourcePlatform)
        let accent = environment.themeAccent.accentColor(for: colorScheme)
        let badgeColor: Color = isReverted ? .secondary : accent

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: source?.symbolName ?? "doc.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isReverted ? .secondary : (source?.tintColor ?? accent))
                    .frame(width: 36, height: 36)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill((isReverted ? Color.secondary : (source?.tintColor ?? accent)).opacity(0.14))
                    )

                VStack(alignment: .leading, spacing: 3) {
                    Text(batch.fileName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isReverted ? .secondary : .primary)
                        .lineLimit(2)

                    HStack(spacing: 6) {
                        Text(source?.displayName ?? batch.sourcePlatform)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text("·")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Text(importFormatDateTime(batch.createdAt))
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 8)

                Text(isReverted ? "已撤销" : "已完成")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(badgeColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(badgeColor.opacity(0.14)))
            }

            if let startMs = batch.periodStartMs, let endMs = batch.periodEndMs {
                Text("账单周期：\(importFormatDate(startMs)) – \(importFormatDate(endMs))")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            HStack {
                Text("导入 \(batch.importedCount) 笔 · 跳过重复 \(batch.skippedDuplicateCount) 笔")
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)

                Spacer()

                if !isReverted {
                    Button(role: .destructive) {
                        pendingRevertBatch = batch
                    } label: {
                        Label("撤销批次", systemImage: "arrow.uturn.backward")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.red)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.red.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .cardContainerStyle(padding: 14, cornerRadius: 22)
    }

    private func loadBatches() {
        do {
            batches = try environment.importPipeline.listBatches(ledgerID: environment.activeLedgerID)
            errorMessage = nil
        } catch {
            errorMessage = friendlyImportError(error)
        }
    }

    private func revertBatch(_ batch: ImportBatch) {
        do {
            let result = try environment.importPipeline.revertBatch(
                batchID: batch.id,
                actorID: environment.localUserID
            )
            environment.notifyMutation()
            if result.skippedReferencedCount > 0 {
                statusMessage = "已撤销 \(result.revertedTransactionCount) 笔流水，另有 \(result.skippedReferencedCount) 笔因被退款或报销引用而保留"
            } else {
                statusMessage = "已撤销「\(batch.fileName)」导入的 \(result.revertedTransactionCount) 笔流水"
            }
            errorMessage = nil
            loadBatches()
        } catch {
            statusMessage = nil
            errorMessage = friendlyImportError(error)
        }
    }
}
