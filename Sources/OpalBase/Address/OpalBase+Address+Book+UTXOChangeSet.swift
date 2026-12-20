// OpalBase+Address+Book+UTXOChangeSet.swift

import Foundation

extension _OpalBase.Account.UTXOChangeSet {
    private typealias Outpoint = OpalBase.Transaction.Outpoint

    init(
        address: OpalBase.Address,
        previous: [OpalBase.Transaction.Output.Unspent],
        updated: [OpalBase.Transaction.Output.Unspent],
        timestamp: Date
    ) throws {
        let previousByOutpoint = Self.makeOutpointIndex(previous)
        let updatedByOutpoint = Self.makeOutpointIndex(updated)
        let inserted = updated.filter { updatedOutput in
            guard let previousOutput = previousByOutpoint[Outpoint(updatedOutput)] else {
                return true
            }
            return !previousOutput.hasSameOutpointAndPayload(as: updatedOutput)
        }.sorted { $0.compareOrder(before: $1) }
        var retained: [OpalBase.Transaction.Output.Unspent] = []
        var removed: [OpalBase.Transaction.Output.Unspent] = []
        for previousOutput in previous {
            if let updatedOutput = updatedByOutpoint[Outpoint(previousOutput)],
               previousOutput.hasSameOutpointAndPayload(as: updatedOutput) {
                retained.append(previousOutput)
            } else {
                removed.append(previousOutput)
            }
        }
        self.init(
            address: address,
            previous: previous,
            updated: updated,
            inserted: inserted,
            removed: removed.sorted { $0.compareOrder(before: $1) },
            retained: retained.sorted { $0.compareOrder(before: $1) },
            balance: try Set(updated).sumSatoshi { try OpalBase.Satoshi($0.value) },
            timestamp: timestamp
        )
    }

    private static func makeOutpointIndex(
        _ utxos: [OpalBase.Transaction.Output.Unspent]
    ) -> [Outpoint: OpalBase.Transaction.Output.Unspent] {
        utxos.reduce(into: .init()) { result, utxo in
            result[Outpoint(utxo)] = utxo
        }
    }
}
