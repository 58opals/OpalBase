// OpalBase+Account~TokenInventory.swift

import Foundation

extension _OpalBase.Account {
    public func loadUnspentOutputBalances() async throws -> UnspentOutputBalances {
        try await addressBook.calculateUnspentOutputBalances()
    }
    
    public func loadTokenInventory() async throws -> TokenInventory {
        try await addressBook.calculateTokenInventory()
    }
}
