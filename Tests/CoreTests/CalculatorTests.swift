import Foundation
import CoreKit

func testCalculator() {
    func assertCalc(_ raw: String,
                    formatted: String,
                    copy: String? = nil,
                    expression: String? = nil,
                    approx: Double? = nil) {
        guard let res = Calculator.evaluate(raw) else {
            fatalError("Expected calculation result for: \(raw)")
        }
        precondition(res.formatted == formatted, "For '\(raw)': got formatted '\(res.formatted)', expected '\(formatted)'")
        let expectedCopy = copy ?? formatted.replacingOccurrences(of: ",", with: "")
        precondition(res.copyText == expectedCopy, "For '\(raw)': got copyText '\(res.copyText)', expected '\(expectedCopy)'")
        if let expression {
            precondition(res.expression == expression, "For '\(raw)': got expression '\(res.expression)', expected '\(expression)'")
        }
        if let approx {
            precondition(abs(res.value - approx) < 1e-9, "For '\(raw)': got value \(res.value), expected \(approx)")
        }
    }

    // 1. Basic arithmetic, precedence, floating-point precision, and no integer division truncation
    assertCalc("1 + 2", formatted: "3", expression: "1 + 2")
    assertCalc("1 + 2 * 3", formatted: "7")
    assertCalc("(1 + 2) * 3", formatted: "9")
    assertCalc("10 - 3 - 2", formatted: "5")
    assertCalc("12-5", formatted: "7")
    assertCalc("10-3", formatted: "7")
    assertCalc("10 - 3", formatted: "7")
    assertCalc("2024 - 11", formatted: "2,013", copy: "2013")
    assertCalc("2024 - 11 =", formatted: "2,013", copy: "2013", expression: "2024 - 11")
    assertCalc("100/4", formatted: "25")
    assertCalc("0-5", formatted: "-5")
    assertCalc("10-0", formatted: "10")
    assertCalc("24 / 6 / 2", formatted: "2")
    assertCalc("1 / 3", formatted: "0.3333333333", approx: 1.0 / 3.0)
    assertCalc("2 / 3", formatted: "0.6666666667", approx: 2.0 / 3.0)
    assertCalc("0.1 + 0.2", formatted: "0.3", approx: 0.3)
    assertCalc("0.1 + 0.2 - 0.3", formatted: "0", approx: 0)
    assertCalc(".5 + .25", formatted: "0.75", approx: 0.75)

    // 2. Thousands grouping on input/output, plain copyText, and no "-0"
    assertCalc("128 * 9", formatted: "1,152", copy: "1152")
    assertCalc("1,000 + 118", formatted: "1,118", copy: "1118")
    assertCalc("1,234,567.5 * 2", formatted: "2,469,135", copy: "2469135")
    assertCalc("-0 * 5", formatted: "0", copy: "0", approx: 0)
    assertCalc("-1234 * 2", formatted: "-2,468", copy: "-2468")

    // 3. Unicode operators (× ÷), power (^), and unary signs
    assertCalc("128 × 9", formatted: "1,152", copy: "1152")
    assertCalc("100 ÷ 4", formatted: "25")
    assertCalc("2 ^ 10", formatted: "1,024", copy: "1024")
    assertCalc("2^3^2", formatted: "512")
    assertCalc("-2^2", formatted: "-4")
    assertCalc("(-2)^2", formatted: "4")
    assertCalc("2^-3", formatted: "0.125")
    assertCalc("-5-3", formatted: "-8")
    assertCalc("10 * -2", formatted: "-20")
    assertCalc("10--3", formatted: "13")

    // 4. Phone-calculator / Raycast percent semantics (+ / - relative vs * / and standalone / 100 vs binary %)
    assertCalc("50%", formatted: "0.5")
    assertCalc("200*15%", formatted: "30")
    assertCalc("200 * 15%", formatted: "30")
    assertCalc("200 / 50%", formatted: "400")
    assertCalc("100 + 10%", formatted: "110")
    assertCalc("200 - 15%", formatted: "170")
    assertCalc("50% + 10%", formatted: "0.55")
    assertCalc("(50%) + 10%", formatted: "0.55")
    assertCalc("50% + 25%", formatted: "0.625")
    assertCalc("50% - 10%", formatted: "0.45")
    assertCalc("100 + 10% + 10%", formatted: "121")
    assertCalc("100 + (10%)", formatted: "100.1")
    assertCalc("100 + 200 * 15%", formatted: "130")
    assertCalc("(10 + 40)%", formatted: "0.5")
    assertCalc("10 % 3", formatted: "1")
    assertCalc("10 % (1 + 2)", formatted: "1")

    // 5. Full-width characters and optional trailing '='
    assertCalc("（１２＋８）÷４＝", formatted: "5", expression: "（１２＋８）÷４")
    assertCalc("１２８＊９＝", formatted: "1,152", copy: "1152", expression: "１２８＊９")
    assertCalc("１，０００＋１１８＝", formatted: "1,118", copy: "1118", expression: "１，０００＋１１８")
    assertCalc("２００×１５％", formatted: "30", expression: "２００×１５％")
    assertCalc("1+2 =", formatted: "3", expression: "1+2")

    // 6. Non-expressions, dates, filenames, and invalid inputs must return nil
    let rejected = [
        "", "   ", "2024", "11.12", "1,000", "(2024)", "-2024", "+86",
        "2026-12-05", "2026-12-05-01", "010-8888-9999", "２０２６－１２－０５", "10-3-2",
        "2024/11/05", "11/05", "2024-11", "11-05", "11-011", "05/12", "２０２４－１１", "１１／０５", "2024-11=",
        "油罐解库需求11.12.xlsx", "2025-11-12.csv", "report+final.pdf",
        "1+2a", "1.2.3 + 4", "1,2 + 3", "(1 + 2", "1 + 2)", "()", "1 +", "1+2==", "2(3+4)",
        "1 / 0", "1 / (2 - 2)", "10 % 0", "10 ^ 400", "(-2) ^ 0.5", "0 ^ -1",
        String(repeating: "(", count: 100) + "1+1" + String(repeating: ")", count: 100)
    ]
    for input in rejected {
        precondition(Calculator.evaluate(input) == nil, "Expected nil for '\(input)'")
    }
}
