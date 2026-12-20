// OpalBase+Address+Book+TokenInventory.swift

import Foundation

extension _OpalBase.Address.Book {
    typealias TokenInventory = OpalBase.Account.TokenInventory

    func calculateUnspentOutputBalances() async throws -> OpalBase.Account.UnspentOutputBalances {
        let utxos = listUTXOs()
        var tokenUTXOs: Set<OpalBase.Transaction.Output.Unspent> = .init()
        tokenUTXOs.reserveCapacity(utxos.count)
        
        var bchTotal: OpalBase.Satoshi = try .init(0)
        for utxo in utxos {
            bchTotal = try bchTotal + OpalBase.Satoshi(utxo.value)
            if utxo.tokenData != nil {
                tokenUTXOs.insert(utxo)
            }
        }
        let spendableBchOnlyUTXOs = await sortSpendableUTXOs(by: { $0.value > $1.value })
            .filter { $0.tokenData == nil }
        let bchSpendable = try spendableBchOnlyUTXOs.sumSatoshi { try OpalBase.Satoshi($0.value) }
        let tokenInventory = try makeTokenInventory(from: tokenUTXOs)
        return .init(bchTotal: bchTotal,
                     bchSpendable: bchSpendable,
                     tokenInventory: tokenInventory)
    }
    
    func calculateTokenInventory() throws -> TokenInventory {
        try makeTokenInventory(from: listUTXOs())
    }
}

private extension _OpalBase.Address.Book {
    func makeTokenInventory(from utxos: Set<OpalBase.Transaction.Output.Unspent>) throws -> TokenInventory {
        var fungibleAmountsByCategory: [OpalBase.CashTokens.CategoryID: UInt64] = .init()
        var nonFungibleTokensByGroup: [TokenInventory.NonFungibleTokenGroup: Int] = .init()
        for utxo in utxos {
            guard let tokenData = utxo.tokenData else { continue }
            if let amount = tokenData.amount {
                let current = fungibleAmountsByCategory[tokenData.category] ?? 0
                fungibleAmountsByCategory[tokenData.category] = try current.addOrThrow(
                    amount,
                    overflowError: Error.paymentExceedsMaximumAmount
                )
            }
            if let nonFungibleToken = tokenData.nft {
                let group = TokenInventory.NonFungibleTokenGroup(category: tokenData.category,
                                                                 commitment: nonFungibleToken.commitment,
                                                                 capability: nonFungibleToken.capability)
                nonFungibleTokensByGroup[group] = try (nonFungibleTokensByGroup[group] ?? 0).addOrThrow(
                    1,
                    overflowError: Error.paymentExceedsMaximumAmount
                )
            }
        }
        return TokenInventory(fungibleAmountsByCategory: fungibleAmountsByCategory,
                              nonFungibleTokensByGroup: nonFungibleTokensByGroup)
    }
}
