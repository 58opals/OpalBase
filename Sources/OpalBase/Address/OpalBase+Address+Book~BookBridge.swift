// OpalBase+Address+Book~BookBridge.swift

import Foundation

extension _OpalBase.Address.Book {
    func addUTXO(_ utxo: OpalBase.Transaction.Output.Unspent) {
        utxoStore.add(utxo)
    }
    
    func addUTXOs(_ utxos: [OpalBase.Transaction.Output.Unspent]) {
        utxoStore.add(utxos)
    }
    
    package func listUTXOs() -> Set<OpalBase.Transaction.Output.Unspent> {
        utxoStore.listUTXOs()
    }
    
    package func listSpendableUTXOs() -> [OpalBase.Transaction.Output.Unspent] {
        utxoStore.spendableUTXOs(excluding: claimedOutpoints).sorted { $0.compareOrder(before: $1) }
    }
    
    package func listUTXOs(for address: OpalBase.Address) -> [OpalBase.Transaction.Output.Unspent] {
        utxoStore.listUTXOs(for: address)
    }
    
    func replaceUTXOs(with utxos: Set<OpalBase.Transaction.Output.Unspent>) {
        utxoStore.replace(with: utxos)
    }
    
    func makeUTXOChangeSet(for address: OpalBase.Address,
                           with utxos: [OpalBase.Transaction.Output.Unspent],
                           timestamp: Date = .now,
                           inventory: Inventory? = nil) throws -> OpalBase.Account.UTXOChangeSet {
        guard (inventory ?? self.inventory).contains(address: address) else { throw Error.addressNotFound }

        let lockingScript = address.lockingScript.data
        var seenOutpoints: Set<UTXORepository.Outpoint> = .init()
        for utxo in utxos {
            guard utxo.lockingScript == lockingScript else {
                throw OpalBase.Network.Error(
                    reason: .protocolViolation,
                    message: "Unspent output locking script does not match requested address"
                )
            }
            guard seenOutpoints.insert(UTXORepository.Outpoint(utxo)).inserted else {
                throw OpalBase.Network.Error(
                    reason: .protocolViolation,
                    message: "Unspent output response contained duplicate outpoints"
                )
            }
        }
        let previousUnspentOutputs = listUTXOs(for: address)
        let orderedUnspentOutputs = utxos.sorted { $0.compareOrder(before: $1) }
        return try OpalBase.Account.UTXOChangeSet(address: address,
                                              previous: previousUnspentOutputs,
                                              updated: orderedUnspentOutputs,
                                              timestamp: timestamp)
    }
    
    func replaceUTXOs(for address: OpalBase.Address,
                      with utxos: [OpalBase.Transaction.Output.Unspent],
                      timestamp: Date = .now) throws -> OpalBase.Account.UTXOChangeSet {
        let changeSet = try makeUTXOChangeSet(for: address,
                                              with: utxos,
                                              timestamp: timestamp)
        replaceUTXOs(for: address, withValidated: changeSet.updated)
        return changeSet
    }

    func replaceUTXOs(for address: OpalBase.Address,
                      withValidated utxos: [OpalBase.Transaction.Output.Unspent]) {
        utxoStore.replace(for: address, with: utxos)
    }

    package func removeUTXO(_ utxo: OpalBase.Transaction.Output.Unspent) {
        utxoStore.remove(utxo)
    }
    
    func sortSpendableUTXOs(by areInIncreasingOrder: ((OpalBase.Transaction.Output.Unspent, OpalBase.Transaction.Output.Unspent) -> Bool)) async -> [OpalBase.Transaction.Output.Unspent] {
        utxoStore.spendableUTXOs(excluding: claimedOutpoints).sorted(by: areInIncreasingOrder)
    }

    func sortSpendableUTXOs(by areInIncreasingOrder: (OpalBase.Transaction.Output.Unspent, OpalBase.Transaction.Output.Unspent) -> Bool,
                            tokenSelectionPolicy: CoinSelection.TokenSelectionPolicy) -> [OpalBase.Transaction.Output.Unspent] {
        Self.sortSpendableUTXOs(
            from: utxoStore.spendableUTXOs(excluding: claimedOutpoints),
            by: areInIncreasingOrder,
            tokenSelectionPolicy: tokenSelectionPolicy
        )
    }

    static func sortSpendableUTXOs(
        from candidates: some Sequence<OpalBase.Transaction.Output.Unspent>,
        by areInIncreasingOrder: (OpalBase.Transaction.Output.Unspent, OpalBase.Transaction.Output.Unspent) -> Bool,
        tokenSelectionPolicy: CoinSelection.TokenSelectionPolicy
    ) -> [OpalBase.Transaction.Output.Unspent] {
        candidates
            .filter { tokenSelectionPolicy == .allowTokenUTXOs || $0.tokenData == nil }
            .sorted(by: areInIncreasingOrder)
    }
}

// A monitoring response commits UTXOs, balance cache, and usage in one actor turn.
extension _OpalBase.Address.Book {
    func applyMonitoringUTXOs(for address: OpalBase.Address,
                              with utxos: [OpalBase.Transaction.Output.Unspent],
                              timestamp: Date,
                              mutationPermit: OpalBase.Network.ChainRefreshMutationPermit?) async throws -> OpalBase.Account.UTXOChangeSet {
        let (changeSet, usage) = try commitChainRefresh(using: mutationPermit) {
            let changeSet = try replaceUTXOs(for: address, with: utxos, timestamp: timestamp)
            let entry = changeSet.updated.isEmpty ? nil : try inventory.mark(address: address, isUsed: true)
            try updateCachedBalance(for: address, balance: changeSet.balance, timestamp: timestamp)
            return (changeSet, entry?.derivationPath.usage)
        }
        if let usage { try await generateEntriesIfNeeded(for: usage) }
        return changeSet
    }
}
