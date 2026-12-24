import LedgerCore
import SwiftUI
import UIKit

struct CalculatorKeypadView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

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
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        VStack(spacing: 10) {
            expressionDisplay

            GlassEffectContainer(spacing: 8) {
                VStack(spacing: 10) {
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
                            operatorButton("+", accent: accent)
                        }
                        GridRow {
                            digitButton("1")
                            digitButton("2")
                            digitButton("3")
                            operatorButton("-", accent: accent)
                        }
                        GridRow {
                            decimalButton
                            digitButton("0")
                            operatorButton("×", accent: accent)
                            operatorButton("÷", accent: accent)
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
                                    .foregroundStyle(canSubmit ? accent : .secondary)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 48)
                                    .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .glassEffect(
                                canSubmit ? .regular.tint(accent.opacity(0.14)).interactive() : .regular,
                                in: RoundedRectangle(cornerRadius: 15, style: .continuous)
                            )
                            .disabled(!canSubmit)
                        }

                        Button {
                            tapHaptic()
                            onPrimaryAction()
                        } label: {
                            Text(primaryActionTitle)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(canSubmit ? Color.white : Color.secondary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 48)
                                .background(
                                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                                        .fill(canSubmit ? accent.opacity(0.92) : Color.primary.opacity(0.08))
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .glassEffect(
                            canSubmit ? .regular.tint(accent).interactive() : .regular,
                            in: RoundedRectangle(cornerRadius: 15, style: .continuous)
                        )
                        .disabled(!canSubmit)
                    }
                }
            }
        }
        .cardContainerStyle(padding: 13, cornerRadius: 24)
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
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.045))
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
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func operatorButton(_ op: String, accent: Color) -> some View {
        Button {
            tapHaptic()
            appendOperator(op)
        } label: {
            Text(op)
                .font(.title3.weight(.semibold))
                .foregroundStyle(accent)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .glassEffect(
            .regular.tint(accent.opacity(colorScheme == .dark ? 0.22 : 0.14)).interactive(),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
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
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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
