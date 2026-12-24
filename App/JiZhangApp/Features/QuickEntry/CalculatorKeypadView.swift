import LedgerCore
import SwiftUI
import UIKit

struct CalculatorKeypadView: View {
    @Binding var expression: String
    let currencyCode: String
    let requirePositive: Bool
    let primaryActionTitle: String
    let showSaveAnother: Bool
    let isActionEnabled: Bool
    let onSaveAnother: () -> Void
    let onPrimaryAction: () -> Void

    private let feedback = UIImpactFeedbackGenerator(style: .light)

    private var evaluation: Result<Int64, ExpressionError> {
        ExpressionEvaluator.evaluateToMinorUnits(expression, requirePositive: requirePositive)
    }

    var body: some View {
        VStack(spacing: 10) {
            expressionDisplay

            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    digitButton("7")
                    digitButton("8")
                    digitButton("9")
                    backspaceButton
                }
                GridRow {
                    digitButton("4")
                    digitButton("5")
                    digitButton("6")
                    operatorButton("+")
                }
                GridRow {
                    digitButton("1")
                    digitButton("2")
                    digitButton("3")
                    operatorButton("-")
                }
                GridRow {
                    decimalButton
                    digitButton("0")
                    operatorButton("×")
                    operatorButton("÷")
                }
            }

            HStack(spacing: 10) {
                if showSaveAnother {
                    Button {
                        tapHaptic()
                        onSaveAnother()
                    } label: {
                        Text("再记一笔")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 48)
                    }
                    .buttonStyle(.bordered)
                    .tint(.accentColor)
                    .disabled(!canSubmit)
                }

                Button {
                    tapHaptic()
                    onPrimaryAction()
                } label: {
                    Text(primaryActionTitle)
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                }
                .buttonStyle(.borderedProminent)
                .tint(.accentColor)
                .disabled(!canSubmit)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }

    private var canSubmit: Bool {
        guard isActionEnabled else { return false }
        if case .success = evaluation {
            return true
        }
        return false
    }

    private var expressionDisplay: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(expression.isEmpty ? "0" : expression)
                .font(.system(.title2, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(expression.isEmpty ? .tertiary : .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)

            Spacer(minLength: 8)

            previewBadge
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(.tertiarySystemGroupedBackground))
        )
    }

    @ViewBuilder
    private var previewBadge: some View {
        if expression.isEmpty {
            Text(Money.format(0, currencyCode: currencyCode))
                .font(.subheadline.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        } else {
            switch evaluation {
            case .success(let minorUnits):
                Text("= \(Money.format(minorUnits, currencyCode: currencyCode))")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.accentColor)
            case .failure(let error):
                Text(errorLabel(for: error))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.red)
            }
        }
    }

    private func digitButton(_ digit: String) -> some View {
        Button {
            tapHaptic()
            appendDigit(digit)
        } label: {
            Text(digit)
                .font(.title3.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(.tertiarySystemGroupedBackground))
                )
        }
        .buttonStyle(.plain)
    }

    private var decimalButton: some View {
        Button {
            tapHaptic()
            appendDecimal()
        } label: {
            Text(".")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(.tertiarySystemGroupedBackground))
                )
        }
        .buttonStyle(.plain)
    }

    private func operatorButton(_ op: String) -> some View {
        Button {
            tapHaptic()
            appendOperator(op)
        } label: {
            Text(op)
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.accentColor.opacity(0.12))
                )
        }
        .buttonStyle(.plain)
    }

    private var backspaceButton: some View {
        Button {
            tapHaptic()
            if !expression.isEmpty {
                expression.removeLast()
            }
        } label: {
            Image(systemName: "delete.left")
                .font(.title3.weight(.medium))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(.tertiarySystemGroupedBackground))
                )
        }
        .buttonStyle(.plain)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                tapHaptic()
                expression = ""
            }
        )
        .accessibilityLabel("退格")
        .accessibilityHint("长按清空表达式")
    }

    private func tapHaptic() {
        feedback.impactOccurred()
    }

    private func appendDigit(_ digit: String) {
        let segment = currentNumberSegment()
        if segment == "0" {
            expression.removeLast()
        }
        expression.append(digit)
    }

    private func appendDecimal() {
        let segment = currentNumberSegment()
        if segment.contains(".") {
            return
        }
        if segment.isEmpty {
            expression.append("0.")
        } else {
            expression.append(".")
        }
    }

    private func appendOperator(_ op: String) {
        if expression.isEmpty {
            if op == "-" {
                expression = "-"
            }
            return
        }
        if let last = expression.last, Self.isOperator(last) {
            // Avoid generating consecutive binary operators like "15++".
            if expression.count == 1 && last == "-" && op != "-" {
                return
            }
            expression.removeLast()
        }
        expression.append(op)
    }

    private func currentNumberSegment() -> Substring {
        if let lastOpIndex = expression.lastIndex(where: Self.isOperator) {
            return expression[expression.index(after: lastOpIndex)...]
        }
        return expression[...]
    }

    private static func isOperator(_ ch: Character) -> Bool {
        ch == "+" || ch == "-" || ch == "×" || ch == "÷" || ch == "*" || ch == "/"
    }

    private func errorLabel(for error: ExpressionError) -> String {
        switch error {
        case .empty: "请输入金额"
        case .divisionByZero: "不能除以 0"
        case .overflow: "金额超出范围"
        case .nonPositiveResult: "金额须大于 0"
        case .invalidCharacter, .malformedNumber, .unexpectedToken: "表达式未完成"
        }
    }
}
