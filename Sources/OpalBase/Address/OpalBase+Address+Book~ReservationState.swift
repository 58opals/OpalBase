// OpalBase+Address+Book~ReservationState.swift

import Foundation

// MARK: - State
extension _OpalBase.Address.Book {
    // A claim can outlive the current UTXO inventory, so use its retained inputs.
    var claimedOutpoints: Set<UTXORepository.Outpoint> {
        var outpoints: Set<UTXORepository.Outpoint> = []
        for identifier in claimedBCHInvocations.keys {
            if let state = spendReservationStates[identifier] {
                outpoints.formUnion(state.utxos.map(UTXORepository.Outpoint.init))
            }
        }
        return outpoints
    }

    func findMatchingReservation(for utxos: Set<OpalBase.Transaction.Output.Unspent>) -> (identifier: UUID, state: SpendReservation.State)? {
        spendReservationStates.first { _, state in
            state.utxos.hasExactPayloads(matching: utxos)
        }
        .map { element in
            (identifier: element.key, state: element.value)
        }
    }
    
    func removeReservationState(for identifier: UUID) -> SpendReservation.State? {
        claimedBCHInvocations.removeValue(forKey: identifier)
        bchSpendReviews.removeValue(forKey: identifier)
        boundedBCHFrontierRevisions.removeValue(forKey: identifier)
        finalizedBCHTransactions.removeValue(forKey: identifier)
        cancelAutomaticSpendReservationRelease(for: identifier)
        return spendReservationStates.removeValue(forKey: identifier)
    }
}

extension _OpalBase.Address.Book {
    func clearSpendReservationState() {
        for task in spendReservationReleaseTasks.values {
            task.cancel()
        }
        
        spendReservationReleaseTasks.removeAll()
        spendReservationStates.removeAll()
        utxoStore.releaseAllReservations()
    }
}

private extension Set where Element == OpalBase.Transaction.Output.Unspent {
    func hasExactPayloads(matching other: Self) -> Bool {
        guard count == other.count else {
            return false
        }

        return allSatisfy { expected in
            other.contains { candidate in
                candidate.hasSameOutpointAndPayload(as: expected)
            }
        }
    }
}
