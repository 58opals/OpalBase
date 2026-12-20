// OpalBase+Transaction+CompetingSpend.swift

import Foundation

extension _OpalBase.Transaction {
    /// A different transaction spent the matching outpoints in one accepted chain view.
    public struct CompetingSpend: Sendable, Equatable {
        public struct BlockReference: Sendable, Equatable {
            public let height: UInt32
            /// The raw 32-byte double-SHA256 digest of the header, in natural order.
            public let hash: Data

            public init(height: UInt32, hash: Data) {
                self.height = height
                self.hash = Data(hash)
            }
        }

        /// Identifies a source observation scoped to the exact selected outpoints.
        public struct View: Sendable, Equatable {
            public let network: OpalBase.Network.Environment
            public let sourceID: String
            public let viewID: String
            public let tip: BlockReference
            public let observedAt: Date
            public let selectedOutpoints: Set<Outpoint>

            public init(
                network: OpalBase.Network.Environment,
                sourceID: String,
                viewID: String,
                tip: BlockReference,
                observedAt: Date,
                selectedOutpoints: Set<Outpoint>
            ) {
                self.network = network
                self.sourceID = sourceID
                self.viewID = viewID
                self.tip = tip
                self.observedAt = observedAt
                self.selectedOutpoints = selectedOutpoints
            }
        }

        /// Supplied evidence from the source identified by `view`.
        public struct Evidence: Sendable {
            public let view: View
            public let activeBlock: BlockReference
            public let header: OpalBase.Block.Header
            public let transactionHash: Hash
            public let rawTransaction: Data
            public let proof: MerkleProof

            /// Supply the source's active block as of `view.tip` independently of `proof`.
            /// Merkle siblings and any supplied `proof.blockHash` use natural order.
            public init(
                view: View,
                activeBlock: BlockReference,
                header: OpalBase.Block.Header,
                transactionHash: Hash,
                rawTransaction: Data,
                proof: MerkleProof
            ) {
                self.view = view
                self.activeBlock = activeBlock
                self.header = header
                self.transactionHash = transactionHash
                self.rawTransaction = Data(rawTransaction)
                self.proof = proof
            }
        }

        public enum ValidationError: Swift.Error, Equatable {
            case invalidRequest
            case viewMismatch
            case blockOutsideView
            case blockIdentityMismatch
            case invalidHeader
            case invalidTransactionEncoding
            case transactionHashMismatch
            case invalidMerkleProof
            case merkleRootMismatch
        }

        public let originalTransactionHash: Hash
        public let competingTransactionHash: Hash
        public let matchingOutpoints: Set<Outpoint>
        public let block: BlockReference
        public let view: View
        /// The competing transaction's outputs in transaction order.
        public let outputs: [Output]

        /// Checks transaction inclusion and input overlap in the caller's accepted view.
        /// The caller authenticates one trusted full-node-backed source, accepts its active
        /// chain selection and checks freshness, completeness and consistency. Revalidate
        /// the view before relying on the fact.
        ///
        /// Returns `nil` for valid evidence of the original transaction or a transaction
        /// that spends none of the selected outpoints. Either result leaves other spenders
        /// unknown. Invalid evidence throws a validation or transaction codec error.
        public static func verify(
            originalTransactionHash: Hash,
            expectedView: View,
            evidence: Evidence
        ) throws -> Self? {
            let hashLength = Hash.expectedByteCount
            guard originalTransactionHash.naturalOrder.count == hashLength,
                  !expectedView.sourceID.isEmpty, !expectedView.viewID.isEmpty,
                  expectedView.tip.hash.count == hashLength,
                  expectedView.observedAt.timeIntervalSinceReferenceDate.isFinite,
                  !expectedView.selectedOutpoints.isEmpty,
                  expectedView.selectedOutpoints.allSatisfy({ $0.transactionHash.naturalOrder.count == hashLength }) else {
                throw ValidationError.invalidRequest
            }
            guard expectedView == evidence.view else {
                throw ValidationError.viewMismatch
            }

            let block = evidence.activeBlock
            let tip = evidence.view.tip
            let header = evidence.header
            let proof = evidence.proof
            guard block.hash.count == hashLength else {
                throw ValidationError.blockIdentityMismatch
            }
            guard block.height <= tip.height,
                  (block.height == tip.height) == (block.hash == tip.hash) else {
                throw ValidationError.blockOutsideView
            }
            guard header.previousBlockHash.count == hashLength, header.merkleRoot.count == hashLength else {
                throw ValidationError.invalidHeader
            }
            guard header.proofOfWorkHash.reversedData == block.hash, proof.blockHeight == block.height,
                  proof.blockHash == nil || proof.blockHash == block.hash else {
                throw ValidationError.blockIdentityMismatch
            }

            let (candidate, bytesRead) = try OpalBase.Transaction.decode(from: evidence.rawTransaction)
            guard bytesRead == evidence.rawTransaction.count,
                  try candidate.encode() == evidence.rawTransaction else {
                throw ValidationError.invalidTransactionEncoding
            }
            let candidateHash = Hash(naturalOrder: OpalCryptoAdapter.hash256(evidence.rawTransaction))
            guard candidateHash == evidence.transactionHash else {
                throw ValidationError.transactionHashMismatch
            }
            let root = proof.computeRoot(for: candidateHash)
            guard !root.isEmpty else {
                throw ValidationError.invalidMerkleProof
            }
            guard root == header.merkleRoot else {
                throw ValidationError.merkleRootMismatch
            }

            guard candidateHash != originalTransactionHash else { return nil }
            let spent = Set(candidate.inputs.filter { !$0.isCoinbase }.map(Outpoint.init))
            let matching = expectedView.selectedOutpoints.intersection(spent)
            guard !matching.isEmpty else { return nil }
            return Self(
                originalTransactionHash: originalTransactionHash,
                competingTransactionHash: candidateHash,
                matchingOutpoints: matching,
                block: block,
                view: expectedView,
                outputs: candidate.outputs
            )
        }
    }
}
