// OpalBase+CashTokens+FungibleAmountFormatStyle.swift

import Foundation

extension _OpalBase.CashTokens {
    /// Displays a raw token amount exactly, using a period as the decimal separator and no digit grouping.
    /// The style preserves trailing zeros and uses the same output across locales.
    public struct FungibleAmountFormatStyle: FormatStyle, Sendable {
        public typealias FormatInput = UInt64
        public typealias FormatOutput = String
        private static let maximumDisplayDecimals = 64

        public let decimals: Int
        public let symbol: String?

        /// Uses zero fractional digits for absent or negative `decimals` and caps the count at 64.
        /// Trims surrounding whitespace and newlines from `symbol` and omits an empty symbol.
        public init(decimals: Int?, symbol: String? = nil) {
            self.decimals = min(max(0, decimals ?? 0), Self.maximumDisplayDecimals)
            let trimmedSymbol = symbol?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.symbol = trimmedSymbol?.isEmpty == false ? trimmedSymbol : nil
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            try self.init(
                decimals: container.decode(Int.self, forKey: .decimals),
                symbol: container.decodeIfPresent(String.self, forKey: .symbol)
            )
        }

        private enum CodingKeys: String, CodingKey {
            case decimals
            case symbol
        }

        public func format(_ value: UInt64) -> String {
            let rawValue = String(value)
            let scaledValue = makeScaledValue(from: rawValue)
            guard let symbol else { return scaledValue }
            return "\(scaledValue) \(symbol)"
        }

        private func makeScaledValue(from rawValue: String) -> String {
            guard decimals > 0 else { return rawValue }

            if rawValue.count <= decimals {
                let leadingZeros = String(repeating: "0", count: decimals - rawValue.count)
                return "0.\(leadingZeros)\(rawValue)"
            }

            let splitIndex = rawValue.index(rawValue.endIndex, offsetBy: -decimals)
            let whole = rawValue[..<splitIndex]
            let fraction = rawValue[splitIndex...]
            return "\(whole).\(fraction)"
        }
    }
}

public extension FormatStyle where Self == OpalBase.CashTokens.FungibleAmountFormatStyle {
    /// Creates an exact, locale-independent display style for use with `UInt64.formatted(_:)`.
    static func fungibleTokenAmount(decimals: Int?, symbol: String? = nil) -> Self {
        Self(decimals: decimals, symbol: symbol)
    }
}
