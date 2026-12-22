// OpalBase+Address+Book.swift

import Foundation
import OpalCrypto

extension _OpalBase.Address {
    package actor Book {
        struct UsageDerivationCache {
            let baseExtendedPrivateKey: OpalCrypto.Key.ExtendedPrivate
            let baseCompressedPublicKey: Data
            let baseFingerprint: Data

            init(
                baseExtendedPrivateKey: OpalCrypto.Key.ExtendedPrivate,
                baseCompressedPublicKey: Data,
                baseFingerprint: Data
            ) {
                self.baseExtendedPrivateKey = baseExtendedPrivateKey
                self.baseCompressedPublicKey = Data(baseCompressedPublicKey)
                self.baseFingerprint = Data(baseFingerprint)
            }
        }
        
        let keyOrigin: KeyOrigin
        let purpose: OpalBase.Key.DerivationPath.Purpose
        let coinType: OpalBase.Key.DerivationPath.CoinType
        let account: OpalBase.Key.DerivationPath.Account
        var usageDerivationCache: [OpalBase.Key.DerivationPath.Usage: UsageDerivationCache]
        
        package var inventory: Inventory
        package var utxoStore: UTXORepository
        var transactionLog: TransactionLog
        var restoredChainState = UUID()
        // Per-address evidence is ordered by the start of its reconciliation.
        var chainReadSequence: UInt64 = 0
        var latestChainEvidence: [OpalBase.Address: UInt64] = [:]
        var pendingChainAddresses: Set<OpalBase.Address> = []
        var needsFullChainReconciliation = false
        var unresolvedChainTransactions: Set<OpalBase.Transaction.Hash> = []
        
        let gapLimit: Int
        
        let spendReservationExpirationInterval: TimeInterval
        var spendReservationReleaseTasks: [UUID: Task<Void, Never>]
        var spendReservationStates: [UUID: SpendReservation.State]
        var isConfirmedFrontierCurrent = false
        var confirmedAddressFrontier: OpalBase.ConfirmedAddressFrontier?
        var bchSpendReviews: [UUID: OpalBase.BCHSpendReview] = [:]
        var boundedBCHFrontierRevisions: [UUID: UUID] = [:]
        var finalizedBCHTransactions: [UUID: OpalBase.FinalizedBCHTransaction] = [:]
        var claimedBCHInvocations: [UUID: OpalBase.TransactionRelayAttempt] = [:]
        var snapshotRefreshOwner: UUID?
        
        let entryPublisher = Entry.PublisherActor()
        nonisolated let chainRefreshCoordinator = ChainRefreshCoordinator()

        init(rootExtendedPrivateKey: OpalCrypto.Key.ExtendedPrivate? = nil,
             accountExtendedPublicKey: OpalCrypto.Key.ExtendedPublic? = nil,
             purpose: OpalBase.Key.DerivationPath.Purpose,
             coinType: OpalBase.Key.DerivationPath.CoinType,
             account: OpalBase.Key.DerivationPath.Account,
             gapLimit: Int = 20,
             cacheValidityDuration: TimeInterval = 10 * 60,
             spendReservationExpirationInterval: TimeInterval = 10 * 60,
             restoring snapshot: Snapshot? = nil) async throws {
            guard gapLimit > 0 else { throw Error.indexOutOfBounds }

            if let extendedPrivateKey = rootExtendedPrivateKey {
                self.keyOrigin = .rootPrivate(extendedPrivateKey)
            } else if let accountExtendedPublicKey {
                self.keyOrigin = .accountPublic(accountExtendedPublicKey)
            } else {
                throw Error.privateKeyNotFound
            }
            
            self.purpose = purpose
            self.coinType = coinType
            self.account = account
            
            self.gapLimit = gapLimit
            
            self.inventory = .init(cacheValidityDuration: cacheValidityDuration)
            self.utxoStore = .init()
            self.transactionLog = .init()
            self.spendReservationExpirationInterval = spendReservationExpirationInterval
            self.spendReservationStates = .init()
            self.spendReservationReleaseTasks = .init()
            self.usageDerivationCache = .init()
            
            try buildUsageDerivationCacheIfNeeded()
            if let snapshot {
                try await refresh(with: snapshot)
            } else {
                try await initializeEntries()
            }
        }
        
        deinit {
            for task in spendReservationReleaseTasks.values {
                task.cancel()
            }
        }
    }
}

// MARK: - Gap
extension _OpalBase.Address.Book {
    func readGapLimit() -> Int {
        gapLimit
    }
}
