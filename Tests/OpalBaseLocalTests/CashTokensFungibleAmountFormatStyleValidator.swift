// CashTokensFungibleAmountFormatStyleValidator.swift

import Foundation
import OpalBase
import Testing

@Suite("CashTokens fungible amount format style", .tags(.unit, .cashTokens))
struct CashTokensFungibleAmountFormatStyleValidator {
    @Test("formats raw amounts", arguments: rawAmountFormatCases)
    fileprivate func formatsRawAmounts(_ formatCase: RawAmountFormatCase) {
        #expect(formatCase.value.formatted(.fungibleTokenAmount(decimals: formatCase.decimals)) == formatCase.expected)
    }

    @Test("clamps oversized decimal metadata")
    func clampsOversizedDecimalMetadata() {
        let formattedValue = UInt64(1).formatted(.fungibleTokenAmount(decimals: .max))

        #expect(formattedValue == "0.\(String(repeating: "0", count: 63))1")
    }

    @Test("formats optional symbols", arguments: symbolFormatCases)
    fileprivate func formatsOptionalSymbols(_ formatCase: SymbolFormatCase) {
        #expect(1_234.formatted(.fungibleTokenAmount(decimals: 2, symbol: formatCase.symbol)) == formatCase.expected)
    }

    @Test("decoded styles apply the display limits and trim the symbol")
    func normalizesDecodedStyles() throws {
        let data = Data(#"{"decimals":65,"symbol":"  TOK  "}"#.utf8)
        let style = try JSONDecoder().decode(OpalBase.CashTokens.FungibleAmountFormatStyle.self, from: data)

        #expect(UInt64(1).formatted(style) == "0.\(String(repeating: "0", count: 63))1 TOK")
    }

    @Test("the display style retains its serialized fields and accepts an absent symbol")
    func preservesSerializedFields() throws {
        let dataWithoutSymbol = Data(#"{"decimals":2}"#.utf8)
        let styleWithoutSymbol = try JSONDecoder().decode(
            OpalBase.CashTokens.FungibleAmountFormatStyle.self,
            from: dataWithoutSymbol
        )
        #expect(UInt64(1_234).formatted(styleWithoutSymbol) == "12.34")

        let style = OpalBase.CashTokens.FungibleAmountFormatStyle(decimals: 2, symbol: "TOK")
        let data = try JSONEncoder().encode(style)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])

        #expect(Set(json.keys) == ["decimals", "symbol"])
        #expect(json["decimals"] as? Int == 2)
        #expect(json["symbol"] as? String == "TOK")
    }

    private static let rawAmountFormatCases = [
        RawAmountFormatCase(value: 1_234, decimals: nil, expected: "1234"),
        RawAmountFormatCase(value: 1_234, decimals: -1, expected: "1234"),
        RawAmountFormatCase(value: 1_234, decimals: 0, expected: "1234"),
        RawAmountFormatCase(value: 0, decimals: 2, expected: "0.00"),
        RawAmountFormatCase(value: 1, decimals: 2, expected: "0.01"),
        RawAmountFormatCase(value: 100, decimals: 2, expected: "1.00"),
        RawAmountFormatCase(value: 1_234, decimals: 2, expected: "12.34"),
        RawAmountFormatCase(value: UInt64.max, decimals: 8, expected: "184467440737.09551615")
    ]

    private static let symbolFormatCases = [
        SymbolFormatCase(symbol: "TOK", expected: "12.34 TOK"),
        SymbolFormatCase(symbol: "  TOK  ", expected: "12.34 TOK"),
        SymbolFormatCase(symbol: nil, expected: "12.34"),
        SymbolFormatCase(symbol: "   ", expected: "12.34")
    ]

    struct RawAmountFormatCase: Sendable {
        let value: UInt64
        let decimals: Int?
        let expected: String
    }

    struct SymbolFormatCase: Sendable {
        let symbol: String?
        let expected: String
    }
}
