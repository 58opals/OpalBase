// OpalBase+Address+Book+ChainReconciliation.swift

import Foundation
import Synchronization

extension _OpalBase.Address.Book {
    private typealias Hash = OpalBase.Transaction.Hash
    private typealias Outpoint = OpalBase.Transaction.Outpoint
    private typealias Record = OpalBase.Transaction.History.Record
    private typealias Unspent = OpalBase.Transaction.Output.Unspent

    struct ConcurrentChainUpdate: Swift.Error {}

    private struct AddressState: Sendable {
        let history: History.QueryResult
        let unspent: [Unspent]
    }

    private final class ChainRead: Sendable {
        let sequence: UInt64
        let restoration: UUID
        let originalCoins: [Outpoint: Unspent]
        let unspentReplies = Mutex<[OpalBase.Address: [Unspent]]>([:])

        init(sequence: UInt64, restoration: UUID, originalCoins: [Outpoint: Unspent]) {
            self.sequence = sequence
            self.restoration = restoration
            self.originalCoins = originalCoins
        }
    }

    private struct TransactionDetails {
        let transaction: OpalBase.Transaction
        let spentOutpoints: Set<Outpoint>
        let previousOutputs: [OpalBase.Transaction.Output]
        let hasUnresolvedInputs: Bool

        var lockingScripts: Set<Data> {
            Set(transaction.outputs.map(\.lockingScript) + previousOutputs.map(\.lockingScript))
        }
    }

    /// Closes over the tracked scripts touched by changed transactions before replacing either view.
    func reconcileChainState(
        triggeredBy address: OpalBase.Address? = nil,
        using reader: OpalBase.Network.AddressReader,
        includeUnconfirmed: Bool = true,
        transactionReader: OpalBase.Network.TransactionReader?,
        mutationPermit: OpalBase.Network.ChainRefreshMutationPermit? = nil
    ) async throws -> (OpalBase.Account.UTXORefresh, OpalBase.Transaction.History.ChangeSet) {
        try Task.checkCancellation()
        if let mutationPermit, !mutationPermit.isCurrent { throw CancellationError() }
        try requireSnapshotRefreshAccess()

        chainReadSequence += 1
        let read = ChainRead(sequence: chainReadSequence, restoration: restoredChainState,
                             originalCoins: utxoStore.utxosByOutpoint)
        do {
            return try await completeReconciliation(triggeredBy: address, using: reader,
                includeUnconfirmed: includeUnconfirmed, transactionReader: transactionReader,
                mutationPermit: mutationPermit, read: read)
        } catch {
            if !error.isCancellationError {
                try? retainDisputedOutputs(from: read, using: mutationPermit)
            }
            throw error
        }
    }

    private func completeReconciliation(
        triggeredBy address: OpalBase.Address?,
        using reader: OpalBase.Network.AddressReader,
        includeUnconfirmed: Bool,
        transactionReader: OpalBase.Network.TransactionReader?,
        mutationPermit: OpalBase.Network.ChainRefreshMutationPermit?,
        read: ChainRead
    ) async throws -> (OpalBase.Account.UTXORefresh, OpalBase.Transaction.History.ChangeSet) {
        let originalInventory = inventory
        let originalCoins = read.originalCoins
        let originalCoinScripts = Set(utxoStore.utxosByLockingScript.keys)
        let originalRecords = transactionLog
        let originalUnresolved = unresolvedChainTransactions
        let originalAddresses = originalInventory.allEntries.map(\.address)
        if let address {
            guard originalInventory.contains(address: address) else { throw Error.addressNotFound }
            pendingChainAddresses.insert(address)
        } else if mutationPermit == nil {
            needsFullChainReconciliation = true
        }
        isConfirmedFrontierCurrent = false
        var committed = false
        defer {
            // A related update can clear stale evidence while this read is suspended.
            if !committed, let address, restoredChainState == read.restoration {
                pendingChainAddresses.insert(address)
            }
        }

        var stagedInventory = originalInventory
        var newEntries: [Entry] = []
        var states: [OpalBase.Address: AddressState] = [:]
        var transactions: [Hash: OpalBase.Transaction] = [:]
        var unavailableParents: Set<Hash> = []
        var details: [Hash: TransactionDetails] = [:]
        var withdrawals: Set<Hash> = []
        var relatedLockingScripts: Set<Data> = []
        var readAllAddresses = address == nil
        var targets = address.map { [$0] } ?? originalAddresses

        while !targets.isEmpty {
            let batch = try await targets.mapConcurrently { address in
                let scriptHash = address.makeScriptHash().hexadecimalString
                let unspent = try await reader.fetchUnspentOutputs(for: address.string, tokenFilter: .include)
                // Preserve the reply even when its history or another address's read fails.
                if originalCoinScripts.contains(address.lockingScript.data) {
                    try Task.checkCancellation()
                    read.unspentReplies.withLock { $0[address] = unspent }
                }
                // Unconfirmed spends can change inventory even in a confirmed-only history view.
                let history = try await self.fetchHistoryQueryResult(for: address, scriptHash: scriptHash,
                                                                     using: reader, includeUnconfirmed: true)
                return AddressState(history: history, unspent: unspent)
            }
            try Task.checkCancellation()
            if let mutationPermit, !mutationPermit.isCurrent { throw CancellationError() }

            var relatedScripts: Set<String> = []
            var usedUsages: Set<OpalBase.Key.DerivationPath.Usage> = []
            for state in batch {
                let history = state.history
                states[history.address] = state
                if !history.entries.isEmpty || !state.unspent.isEmpty {
                    let entry = try stagedInventory.mark(address: history.address, isUsed: true)
                    usedUsages.insert(entry.derivationPath.usage)
                }
                let previousHashes = originalRecords.transactionHashes(for: history.scriptHash)
                let currentHashes = Set(history.entries.map(\.transactionHash))
                let removedHashes = previousHashes.subtracting(currentHashes)
                let addedKnownOutpoint = state.unspent.contains { coin in
                    previousHashes.contains(coin.previousTransactionHash) && originalCoins[Outpoint(coin)] == nil
                }
                if transactionReader == nil, addedKnownOutpoint {
                    throw chainEvidenceError("An additional output of a known transaction requires transaction evidence")
                }
                let needsInventoryRecheck = !removedHashes.isEmpty || addedKnownOutpoint
                withdrawals.formUnion(removedHashes)
                for hash in removedHashes {
                    if let record = originalRecords.loadRecord(for: hash) {
                        relatedScripts.formUnion(record.chainMetadata.scriptHashes)
                    }
                }
                for entry in history.entries {
                    let hash = entry.transactionHash
                    let previous = originalRecords.loadRecord(for: hash)?.chainMetadata
                    let hasNewAssociation = !previousHashes.contains(hash)
                    let changed = hasNewAssociation || previous?.height != entry.height || previous?.fee != entry.fee
                    if changed, let previous { relatedScripts.formUnion(previous.scriptHashes) }
                    // Withdrawals and newly listed outputs of known transactions need the script's spending history.
                    if let transactionReader, details[hash] == nil,
                       readAllAddresses || hasNewAssociation || needsInventoryRecheck ||
                        (changed && originalUnresolved.contains(hash)) {
                        do {
                            details[hash] = try await resolveDetails(
                                for: hash, using: transactionReader, knownCoins: originalCoins,
                                transactions: &transactions, unavailableParents: &unavailableParents
                            )
                        } catch {
                            if error.isCancellationError { throw error }
                            throw Error.transactionDetailsRefreshFailed(hash, error)
                        }
                    }
                    if changed, let detail = details[hash] {
                        relatedLockingScripts.formUnion(detail.lockingScripts)
                    }
                    // Without a transaction reader, discover affected scripts from paired reads.
                    if transactionReader == nil, hasNewAssociation { readAllAddresses = true }
                }
                if transactionReader == nil, !removedHashes.isEmpty { readAllAddresses = true }
            }

            for usage in usedUsages {
                let trailingUnused = stagedInventory.listEntries(for: usage).reversed().prefix { !$0.isUsed }.count
                let entries = try makeEntries(for: usage, entryCount: gapLimit - trailingUnused, isUsed: false,
                                              in: stagedInventory)
                for entry in entries { stagedInventory.append(entry, usage: usage) }
                newEntries += entries
            }

            targets = stagedInventory.allEntries.map(\.address).filter { candidate in
                states[candidate] == nil && (readAllAddresses ||
                    relatedScripts.contains(candidate.makeScriptHash().hexadecimalString) ||
                    relatedLockingScripts.contains(candidate.lockingScript.data))
            }
        }

        // Snapshot replacement and new derivations may reenter the actor during I/O.
        try requireSnapshotRefreshAccess()
        guard restoredChainState == read.restoration else { throw CancellationError() }
        guard originalAddresses == inventory.allEntries.map(\.address),
              originalUnresolved == unresolvedChainTransactions, originalRecords == transactionLog,
              originalCoins.count == utxoStore.utxosByOutpoint.count,
              originalCoins.values.allSatisfy({ utxoStore.containsExact([$0]) }) else {
            throw ConcurrentChainUpdate()
        }

        var historyEntries: [Hash: OpalBase.Transaction.History.Entry] = [:]
        try Self.validateConsistentHistoryEntries(in: states.values.map(\.history), entriesByTransactionHash: &historyEntries)
        guard withdrawals.isDisjoint(with: historyEntries.keys) else {
            throw chainEvidenceError("Address histories disagree about a withdrawal")
        }
        let queriedScripts = Set(states.values.map(\.history.scriptHash))
        var seenScripts: [Hash: Set<String>] = [:]
        for state in states.values {
            for entry in state.history.entries {
                seenScripts[entry.transactionHash, default: []].insert(state.history.scriptHash)
            }
        }
        var spent: Set<Outpoint> = []
        for (hash, detail) in details {
            let scripts = Set(detail.lockingScripts.map(makeScriptHashHex(from:)))
            guard spent.isDisjoint(with: detail.spentOutpoints) else {
                throw chainEvidenceError("History contains competing spends")
            }
            spent.formUnion(detail.spentOutpoints)
            guard seenScripts[hash] == scripts.intersection(queriedScripts) else {
                throw chainEvidenceError("Transaction does not match the affected address histories")
            }
        }

        let timestamp = Date.now
        var nextInventory = inventory
        for entry in newEntries { nextInventory.append(entry, usage: entry.derivationPath.usage) }
        var nextCoins = utxoStore
        var nextHistory = transactionLog
        var changes: [OpalBase.Account.UTXOChangeSet] = []
        var observedOutpoints: Set<Outpoint> = []
        var tokenDeltas: [Hash: Record.TokenDelta] = [:]
        var unresolved = unresolvedChainTransactions
        if transactionReader == nil { unresolved.formUnion(historyEntries.keys) }
        let walletScripts = Set(nextInventory.allEntries.map { $0.address.makeScriptHash().hexadecimalString })
        for (hash, detail) in details {
            if detail.hasUnresolvedInputs {
                unresolved.insert(hash)
            } else {
                tokenDeltas[hash] = try makeTokenDelta(from: detail.transaction, previousOutputs: detail.previousOutputs,
                                                      walletScriptHashes: walletScripts)
                unresolved.remove(hash)
            }
        }

        let disputedAddresses = Set(utxoStore.disputedOutputs.values)
        for state in states.values {
            let history = state.history
            let change = try makeUTXOChangeSet(for: history.address, with: state.unspent,
                                               timestamp: timestamp, inventory: nextInventory)
            let currentHashes = Set(history.entries.map(\.transactionHash))
            for coin in change.updated {
                let hash = coin.previousTransactionHash
                let outpoint = Outpoint(coin)
                guard observedOutpoints.insert(outpoint).inserted, currentHashes.contains(hash), !spent.contains(outpoint) else {
                    throw chainEvidenceError("Inventory and history disagree about an unspent output")
                }
                if let transaction = transactions[hash] {
                    let index = Int(coin.previousTransactionOutputIndex)
                    guard transaction.outputs.indices.contains(index),
                          coin.hasSameOutpointAndPayload(as: .init(output: transaction.outputs[index],
                              previousTransactionHash: hash, previousTransactionOutputIndex: UInt32(index))) else {
                        throw chainEvidenceError("Unspent output does not match its transaction")
                    }
                }
                if let previous = originalCoins[outpoint], !previous.hasSameOutpointAndPayload(as: coin) {
                    throw chainEvidenceError("Unspent output payload changed for an existing outpoint")
                }
            }
            let previousHashes = originalRecords.transactionHashes(for: history.scriptHash)
            let hasNewHistory = !currentHashes.isSubset(of: previousHashes)
            for coin in change.removed where currentHashes.contains(coin.previousTransactionHash) {
                guard spent.contains(Outpoint(coin)) || (transactionReader == nil && hasNewHistory) else {
                    throw chainEvidenceError("History does not account for a missing unspent output")
                }
            }
            changes.append(change)
            nextCoins.replace(for: history.address, with: change.updated)
            try nextInventory.updateCache(for: history.address, balance: change.balance, timestamp: timestamp)
            if !history.entries.isEmpty || !change.updated.isEmpty {
                _ = try nextInventory.mark(address: history.address, isUsed: true)
            }

            let entries = includeUnconfirmed ? history.entries : history.entries.filter { $0.height > 0 }
            let replacesHistory = Set(entries.map(\.transactionHash)) != previousHashes || entries.contains { entry in
                guard let record = originalRecords.loadRecord(for: entry.transactionHash) else { return true }
                return record.chainMetadata.height != entry.height || record.chainMetadata.fee != entry.fee ||
                    tokenDeltas[entry.transactionHash].map { $0 != record.tokenDelta } == true
            }
            // An unchanged reply can overlap newer coverage unless it would clear a dispute.
            if latestChainEvidence[history.address, default: 0] > read.sequence,
               replacesHistory || !change.inserted.isEmpty || !change.removed.isEmpty ||
                disputedAddresses.contains(history.address) {
                throw ConcurrentChainUpdate()
            }
            if replacesHistory {
                _ = nextHistory.replaceHistory(for: history.scriptHash, entries: entries,
                                               tokenDeltasByHash: tokenDeltas, timestamp: timestamp)
            }
        }
        let queriedLockingScripts = Set(states.keys.map { $0.lockingScript.data })
        for (hash, detail) in details {
            for (index, output) in detail.transaction.outputs.enumerated()
                where queriedLockingScripts.contains(output.lockingScript) {
                let outpoint = Outpoint(transactionHash: hash, outputIndex: UInt32(index))
                guard observedOutpoints.contains(outpoint) || spent.contains(outpoint) else {
                    throw chainEvidenceError("Inventory omits an owned output with no observed spend")
                }
            }
        }
        guard spent.allSatisfy({ nextCoins.utxosByOutpoint[$0] == nil }) else {
            throw chainEvidenceError("A spent output remains in the account inventory")
        }
        let totalBalance = try nextCoins.listUTXOs().sumSatoshi { try OpalBase.Satoshi($0.value) }
        let historyChange = nextHistory.changes(since: originalRecords)
        unresolved = unresolved.filter { nextHistory.loadRecord(for: $0) != nil }
        nextCoins.disputedOutputs = nextCoins.disputedOutputs.filter { states[$0.value] == nil }

        try commitChainRefresh(using: mutationPermit) {
            inventory = nextInventory
            utxoStore = nextCoins
            transactionLog = nextHistory
            for address in states.keys {
                latestChainEvidence[address] = max(latestChainEvidence[address, default: 0], read.sequence)
            }
            pendingChainAddresses.subtract(states.keys)
            if readAllAddresses { needsFullChainReconciliation = false }
            unresolvedChainTransactions = unresolved
        }
        committed = true
        for entry in newEntries { await notifyNewEntry(entry) }
        return (.init(utxosByAddress: Dictionary(uniqueKeysWithValues: changes.map { ($0.address, $0.updated) }), changeSets: changes, totalBalance: totalBalance),
                historyChange)
    }

    private func retainDisputedOutputs(
        from read: ChainRead,
        using mutationPermit: OpalBase.Network.ChainRefreshMutationPermit?
    ) throws {
        guard restoredChainState == read.restoration else { return }
        try requireSnapshotRefreshAccess()

        let replies = read.unspentReplies.withLock { $0 }
        var disputed: [Outpoint: OpalBase.Address] = [:]
        for (address, reply) in replies {
            guard latestChainEvidence[address, default: 0] < read.sequence,
                  let change = try? makeUTXOChangeSet(for: address, with: reply),
                  change.updated.allSatisfy({ coin in
                      read.originalCoins[Outpoint(coin)]?.hasSameOutpointAndPayload(as: coin) ?? true
                  }) else { continue }
            for coin in change.removed {
                let outpoint = Outpoint(coin)
                if read.originalCoins[outpoint]?.hasSameOutpointAndPayload(as: coin) == true {
                    disputed[outpoint] = address
                }
            }
        }
        guard !disputed.isEmpty else { return }
        try commitChainRefresh(using: mutationPermit) {
            for (outpoint, address) in disputed {
                utxoStore.disputedOutputs[outpoint] = address
                latestChainEvidence[address] = read.sequence
            }
        }
    }

    private func resolveDetails(
        for hash: Hash,
        using reader: OpalBase.Network.TransactionReader,
        knownCoins: [Outpoint: OpalBase.Transaction.Output.Unspent],
        transactions: inout [Hash: OpalBase.Transaction],
        unavailableParents: inout Set<Hash>
    ) async throws -> TransactionDetails {
        let transaction: OpalBase.Transaction
        if let cached = transactions[hash] {
            transaction = cached
        } else {
            transaction = try await fetchCompleteTransaction(for: hash, transactionReader: reader)
            transactions[hash] = transaction
        }

        var outpoints: Set<Outpoint> = []
        var previousOutputs: [OpalBase.Transaction.Output] = []
        var missing = false
        for input in transaction.inputs where !input.isCoinbase {
            let outpoint = Outpoint(input)
            guard outpoints.insert(outpoint).inserted else {
                throw chainEvidenceError("Transaction contains duplicate inputs")
            }
            let parentHash = input.previousTransactionHash
            if transactions[parentHash] == nil, !unavailableParents.contains(parentHash) {
                do {
                    transactions[parentHash] = try await fetchCompleteTransaction(for: parentHash, transactionReader: reader)
                } catch OpalBase.Transaction.Error.transactionNotFound {
                    unavailableParents.insert(parentHash)
                } catch let error as URLError where error.code == .timedOut {
                    unavailableParents.insert(parentHash)
                } catch let error as OpalBase.Network.Error {
                    switch error.reason {
                    case .server, .timeout, .transport, .network: unavailableParents.insert(parentHash)
                    default: throw error
                    }
                }
            }
            if let parent = transactions[parentHash] {
                let index = Int(input.previousTransactionOutputIndex)
                guard parent.outputs.indices.contains(index) else { throw Data.Error.indexOutOfRange }
                let output = parent.outputs[index]
                if let known = knownCoins[outpoint], !known.hasSameOutpointAndPayload(as: .init(
                    output: output, previousTransactionHash: parentHash, previousTransactionOutputIndex: UInt32(index)
                )) {
                    throw chainEvidenceError("Previous output contradicts the account inventory")
                }
                previousOutputs.append(output)
            } else if let coin = knownCoins[outpoint] {
                previousOutputs.append(.init(value: coin.value, lockingScript: coin.lockingScript, tokenData: coin.tokenData))
            } else {
                missing = true
            }
        }
        if !missing, !outpoints.isEmpty {
            let inputs = try previousOutputs.sumSatoshi { try OpalBase.Satoshi($0.value) }
            let outputs = try transaction.outputs.sumSatoshi { try OpalBase.Satoshi($0.value) }
            guard inputs >= outputs else { throw chainEvidenceError("Transaction outputs exceed its inputs") }
        }
        return TransactionDetails(transaction: transaction, spentOutpoints: outpoints,
                                  previousOutputs: previousOutputs, hasUnresolvedInputs: missing)
    }

    private func chainEvidenceError(_ message: String) -> OpalBase.Network.Error {
        .init(reason: .protocolViolation, message: message)
    }
}
