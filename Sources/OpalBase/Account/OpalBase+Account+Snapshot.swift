// OpalBase+Account+Snapshot.swift

import Foundation

extension _OpalBase.Account {
    public struct Snapshot: Codable {
        public struct AddressBook: Codable, Equatable, Hashable, Sendable {
            public struct Entry: Codable, Equatable, Hashable, Sendable {
                public let usage: OpalBase.Key.DerivationPath.Usage
                public let index: UInt32
                public let isUsed: Bool
                public let isReserved: Bool
                public let balance: UInt64?
                public let lastUpdated: Date?

                public init(
                    usage: OpalBase.Key.DerivationPath.Usage,
                    index: UInt32,
                    isUsed: Bool,
                    isReserved: Bool,
                    balance: UInt64?,
                    lastUpdated: Date?
                ) {
                    self.usage = usage
                    self.index = index
                    self.isUsed = isUsed
                    self.isReserved = isReserved
                    self.balance = balance
                    self.lastUpdated = lastUpdated
                }
            }

            public struct UTXO: Codable, Equatable, Hashable, Sendable {
                public let value: UInt64
                public let lockingScript: String
                public let tokenCategory: String?
                public let tokenAmount: UInt64?
                public let nftCapability: OpalBase.CashTokens.NFT.Capability?
                public let nftCommitment: String?
                public let transactionHash: String
                public let outputIndex: UInt32

                public init(
                    value: UInt64,
                    lockingScript: String,
                    tokenCategory: String?,
                    tokenAmount: UInt64?,
                    nftCapability: OpalBase.CashTokens.NFT.Capability?,
                    nftCommitment: String?,
                    transactionHash: String,
                    outputIndex: UInt32
                ) {
                    self.value = value
                    self.lockingScript = lockingScript
                    self.tokenCategory = tokenCategory
                    self.tokenAmount = tokenAmount
                    self.nftCapability = nftCapability
                    self.nftCommitment = nftCommitment
                    self.transactionHash = transactionHash
                    self.outputIndex = outputIndex
                }
            }

            public struct Transaction: Codable, Equatable, Hashable, Sendable {
                public struct MerkleProof: Codable, Equatable, Hashable, Sendable {
                    public let blockHeight: UInt32
                    public let position: UInt32
                    public let branch: [String]
                    public let blockHash: String?

                    public init(
                        blockHeight: UInt32,
                        position: UInt32,
                        branch: [String],
                        blockHash: String?
                    ) {
                        self.blockHeight = blockHeight
                        self.position = position
                        self.branch = branch
                        self.blockHash = blockHash
                    }
                }

                public let transactionHash: String
                public let height: Int
                public let fee: UInt64?
                public let scriptHashes: [String]
                public let firstSeenAt: Date
                public let lastUpdatedAt: Date
                public let status: OpalBase.Transaction.History.Status
                public let confirmationHeight: UInt64?
                public let confirmedAt: Date?
                public let verificationStatus: OpalBase.Transaction.History.Status.Verification
                public let merkleProof: MerkleProof?
                public let lastVerifiedHeight: UInt32?
                public let lastCheckedAt: Date?
                public let fungibleTokenDeltasByCategory: [OpalBase.CashTokens.CategoryID: Int64]?
                public let nonFungibleTokenAdditions: [OpalBase.CashTokens.TokenData]?
                public let nonFungibleTokenRemovals: [OpalBase.CashTokens.TokenData]?
                public let bchLockedInTokenOutputDelta: Int64?

                public init(
                    transactionHash: String,
                    height: Int,
                    fee: UInt64?,
                    scriptHashes: [String],
                    firstSeenAt: Date,
                    lastUpdatedAt: Date,
                    status: OpalBase.Transaction.History.Status,
                    confirmationHeight: UInt64?,
                    confirmedAt: Date?,
                    verificationStatus: OpalBase.Transaction.History.Status.Verification,
                    merkleProof: MerkleProof?,
                    lastVerifiedHeight: UInt32?,
                    lastCheckedAt: Date?,
                    fungibleTokenDeltasByCategory: [OpalBase.CashTokens.CategoryID: Int64]? = nil,
                    nonFungibleTokenAdditions: [OpalBase.CashTokens.TokenData]? = nil,
                    nonFungibleTokenRemovals: [OpalBase.CashTokens.TokenData]? = nil,
                    bchLockedInTokenOutputDelta: Int64? = nil
                ) {
                    self.transactionHash = transactionHash
                    self.height = height
                    self.fee = fee
                    self.scriptHashes = scriptHashes
                    self.firstSeenAt = firstSeenAt
                    self.lastUpdatedAt = lastUpdatedAt
                    self.status = status
                    self.confirmationHeight = confirmationHeight
                    self.confirmedAt = confirmedAt
                    self.verificationStatus = verificationStatus
                    self.merkleProof = merkleProof
                    self.lastVerifiedHeight = lastVerifiedHeight
                    self.lastCheckedAt = lastCheckedAt
                    self.fungibleTokenDeltasByCategory = fungibleTokenDeltasByCategory
                    self.nonFungibleTokenAdditions = nonFungibleTokenAdditions
                    self.nonFungibleTokenRemovals = nonFungibleTokenRemovals
                    self.bchLockedInTokenOutputDelta = bchLockedInTokenOutputDelta
                }
            }

            public let receivingEntries: [Entry]
            public let changeEntries: [Entry]
            public let utxos: [UTXO]
            public let transactions: [Transaction]

            public init(
                receivingEntries: [Entry],
                changeEntries: [Entry],
                utxos: [UTXO],
                transactions: [Transaction]
            ) {
                self.receivingEntries = receivingEntries
                self.changeEntries = changeEntries
                self.utxos = utxos
                self.transactions = transactions
            }
        }

        public let purpose: OpalBase.Key.DerivationPath.Purpose
        public let coinType: OpalBase.Key.DerivationPath.CoinType
        public let accountUnhardenedIndex: UInt32
        public let addressBook: AddressBook
        
        public init(purpose: OpalBase.Key.DerivationPath.Purpose,
                    coinType: OpalBase.Key.DerivationPath.CoinType,
                    accountUnhardenedIndex: UInt32,
                    addressBook: AddressBook) {
            self.purpose = purpose
            self.coinType = coinType
            self.accountUnhardenedIndex = accountUnhardenedIndex
            self.addressBook = addressBook
        }
    }
}

extension _OpalBase.Account.Snapshot: Equatable, Hashable, Sendable {}

extension _OpalBase.Account {
    public func makeSnapshot() async -> Snapshot {
        let bookSnap = await addressBook.makeSnapshot()
        return Snapshot(purpose: purpose,
                        coinType: coinType,
                        accountUnhardenedIndex: self.account.unhardenedIndex,
                        addressBook: bookSnap)
    }
    
    public func refresh(with snapshot: Snapshot) async throws {
        try await refresh(with: snapshot, snapshotRefreshOwner: nil)
    }

    func refresh(with snapshot: Snapshot, snapshotRefreshOwner: UUID?) async throws {
        guard snapshot.purpose == purpose,
              snapshot.coinType == coinType,
              snapshot.accountUnhardenedIndex == self.account.unhardenedIndex else {
            throw Error.snapshotDoesNotMatchAccount
        }
        try await addressBook.refresh(
            with: snapshot.addressBook,
            snapshotRefreshOwner: snapshotRefreshOwner
        )
    }
}

extension _OpalBase.Account.Snapshot.AddressBook.UTXO {
    init(value: UInt64,
         lockingScript: String,
         tokenData: OpalBase.CashTokens.TokenData?,
         transactionHash: String,
         outputIndex: UInt32) {
        let nftCommitment = tokenData?.nft?.commitment.hexadecimalString
        self.init(value: value,
                  lockingScript: lockingScript,
                  tokenCategory: tokenData?.category.hexForDisplay,
                  tokenAmount: tokenData?.amount,
                  nftCapability: tokenData?.nft?.capability,
                  nftCommitment: nftCommitment,
                  transactionHash: transactionHash,
                  outputIndex: outputIndex)
    }

    public func makeTokenData() throws -> OpalBase.CashTokens.TokenData? {
        guard let tokenCategory else {
            guard tokenAmount == nil, nftCapability == nil, nftCommitment == nil else {
                throw OpalBase.Address.Book.Error.invalidSnapshotTokenData(reason: SnapshotTokenDataError.missingTokenCategory)
            }
            return nil
        }

        let category: OpalBase.CashTokens.CategoryID
        do {
            category = try OpalBase.CashTokens.CategoryID(hexFromRPC: tokenCategory)
        } catch {
            throw OpalBase.Address.Book.Error.invalidSnapshotTokenData(reason: error)
        }

        if let tokenAmount,
           tokenAmount == 0 || tokenAmount > OpalBase.CashTokens.TokenData.maximumFungibleAmount {
            throw OpalBase.Address.Book.Error.invalidSnapshotTokenData(
                reason: OpalBase.CashTokens.Error.invalidTokenPrefixFungibleAmount
            )
        }

        let nonFungibleToken: OpalBase.CashTokens.NFT?
        if nftCapability == nil && nftCommitment == nil {
            nonFungibleToken = nil
        } else {
            guard let nftCapability, let nftCommitment else {
                throw OpalBase.Address.Book.Error.invalidSnapshotTokenData(
                    reason: SnapshotTokenDataError.missingNonFungibleTokenComponents
                )
            }
            do {
                guard !nftCommitment.hasPrefix("0x"),
                      !nftCommitment.hasPrefix("0X")
                else {
                    throw OpalBase.CashTokens.Error.invalidHexadecimalString
                }
                guard let commitmentData = try? Data(hexadecimalString: nftCommitment) else {
                    throw OpalBase.CashTokens.Error.invalidHexadecimalString
                }
                nonFungibleToken = try OpalBase.CashTokens.NFT(capability: nftCapability, commitment: commitmentData)
            } catch {
                throw OpalBase.Address.Book.Error.invalidSnapshotTokenData(reason: error)
            }
        }

        guard tokenAmount != nil || nonFungibleToken != nil else {
            throw OpalBase.Address.Book.Error.invalidSnapshotTokenData(
                reason: OpalBase.CashTokens.Error.invalidTokenPrefix
            )
        }

        return OpalBase.CashTokens.TokenData(category: category, amount: tokenAmount, nft: nonFungibleToken)
    }

    private enum SnapshotTokenDataError: Swift.Error {
        case missingTokenCategory
        case missingNonFungibleTokenComponents
    }
}
