import Foundation
import Testing
@testable import LauncherCore

@Suite struct CalculatorTests {
    private func value(_ text: String) -> Double? {
        Calculator.evaluate(text)
    }

    @Test(arguments: [
        ("1 + 2", 3.0), ("7-10", -3), ("6 * 7", 42), ("6×7", 42), ("1 / 4", 0.25), ("9 ÷ 3", 3), ("2 + 3 * 4", 14), ("(2 + 3) * 4", 20),
        ("2^10", 1024), ("2**10", 1024), ("2^3^2", 512), ("-2^2", -4), ("(-2)^2", 4), ("--3 + 1", 4), ("2 * -3", -6),
        ("10 mod 3", 1), ("17 MOD 5", 2), ("5!", 120), ("0!", 1), ("3! + 1", 7),
        ("1.5 + 1.5", 3), ("3,5 * 2", 7), (".5 + .5", 1), ("1'000 + 1", 1001), ("1’000’000 / 4", 250_000), ("1_000 * 3", 3000),
        ("2e3 + 1", 2001), ("1.5E-3 * 1000", 1.5), ("0xFF + 1", 256), ("0b1010 * 2", 20), ("0x10", 16),
    ])
    func arithmetic(text: String, expected: Double) {
        #expect(value(text) == expected, "\(text)")
    }

    @Test func percentMeansWhatACalculatorMeansByIt() {
        // Next to a sum it is a share of what stands on the left; elsewhere it is a hundredth.
        #expect(value("200 + 10%") == 220)
        #expect(value("200 - 10 %") == 180)
        #expect(value("200 * 10%") == 20)
        #expect(value("50%") == 0.5)
        #expect(value("10% + 5") == 5.1)
        #expect(value("1250 + 7.7%").map { ($0 * 100).rounded() / 100 } == 1346.25)
    }

    @Test func constantsFunctionsAndTheSilentProduct() throws {
        #expect(value("pi") == Double.pi && value("π") == Double.pi && value("tau") == 2 * Double.pi)
        #expect(value("2pi") == 2 * Double.pi && value("2 pi") == 2 * Double.pi && value("2e") == 2 * M_E)
        #expect(value("2(3 + 4)") == 14 && value("(1 + 2)(3 + 4)") == 21)
        #expect(value("sqrt(16)") == 4 && value("SQRT(2)^2").map { ($0 * 1e9).rounded() / 1e9 } == 2)
        #expect(value("abs(-3) + round(2.5) + floor(2.9) + ceil(2.1)") == 11)
        #expect(value("ln(e)") == 1 && value("log(1000)").map { ($0 * 1e9).rounded() / 1e9 } == 3 && value("log2(8)") == 3)
        #expect(value("sin(0) + cos(0)") == 1)
        // Inside a function the comma separates arguments, inside brackets of their own it is a decimal mark again.
        #expect(value("max(3,5)") == 5 && value("min(3, 5; 1)") == 1 && value("max(1; (2,5))") == 2.5)
        #expect(value("max(2, 3) * 2") == 6)
    }

    @Test(arguments: ["", " ", "40", "3.5", "-7", "1'000", "hello", "2 +", "* 3", "(1 + 2", "1 + 2)", "2 ** ", "1 / 0", "0 / 0", "sqrt(-1)", "ln(0)",
                      "171!", "2.5!", "(-1)!", "sqrt", "sqrt()", "sqrt(1, 2)", "foo(1)", "1 + x", "1 2", "0x", "0xZZ", "1 +* 2", "2 mod", "5 % 3 x",
                      "1e999 * 10", "max()", "MERIDIAN 34W", "bri 40", "..5 + 1"])
    func whatIsNoCalculationHasNoResult(text: String) {
        #expect(value(text) == nil, "\(text) gave \(String(describing: value(text)))")
    }

    @Test func resultsReadWellAndPasteCleanly() {
        let plain = { Calculator.format($0, isGrouped: false) }
        #expect(plain(3) == "3" && plain(-0.25) == "-0.25" && plain(1234567.5) == "1234567.5")
        // The last bit of a binary fraction is not shown.
        #expect(plain(0.1 + 0.2) == "0.3" && plain(1.0 / 3) == "0.333333333333")
        #expect(plain(2e20) == "2e+20" && plain(1.5e-12) == "1.5e-12" && plain(0) == "0")
        // For reading, the digits are grouped the way the user's Mac groups them.
        let grouped = Calculator.format(1234567.5, isGrouped: true)
        #expect(grouped.count > "1234567.5".count && grouped.filter(\.isNumber) == "12345675")
    }

    @Test func installedAppsAreFoundWithoutAnyIndex() {
        let apps = Applications.installed()
        // Every Mac has these two, wherever its Spotlight stands.
        #expect(apps.contains { $0.path == "/System/Library/CoreServices/Finder.app" })
        #expect(apps.contains { $0.path.hasSuffix("/System Settings.app") || $0.path.hasSuffix("/System Preferences.app") })
        #expect(apps.allSatisfy { $0.kind == .app && !$0.name.hasSuffix(".app") && !$0.name.isEmpty })
    }
}
