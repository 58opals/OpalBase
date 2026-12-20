// CompetingSpendValidator.swift

import Foundation
import OpalBase
import OpalCrypto
import Testing

struct CompetingSpendValidator {
    private typealias BCH = OpalBase.Transaction
    private typealias Spend = BCH.CompetingSpend

    enum Scenario: CaseIterable {
        case overlappingInput, multipleOverlappingInputs, omittedProofHash
        case originalTransaction, sameParentWrongIndex, trailingBytes, invalidBytes, wrongID
        case malformedBranch, invalidPosition, wrongRoot, invalidHeader
        case reversedProofHash, wrongProofHeight, missingActiveHash, detachedBlock
        case aboveTip, sameHeightReplacement
        case wrongNetwork, wrongSource, wrongView, wrongTip, wrongObservationTime, wrongScope, emptyScope
    }

    private enum Outcome {
        case match(Set<BCH.Outpoint>)
        case noMatch
        case invalid(Spend.ValidationError)
        case invalidTransaction(BCH.Error)
    }

    @Test("verifies only exact input overlaps in the accepted active-chain view", arguments: Scenario.allCases)
    func verify(_ scenario: Scenario) throws {
        let parent = BCH.Hash(naturalOrder: Data(repeating: 0x11, count: 32))
        let a = BCH.Outpoint(transactionHash: parent, outputIndex: 2)
        let b = BCH.Outpoint(transactionHash: parent, outputIndex: 4)
        let unrelated = BCH.Outpoint(
            transactionHash: .init(naturalOrder: Data(repeating: 0x22, count: 32)),
            outputIndex: a.outputIndex
        )
        let destination = Data([0x76, 0xa9, 0x14]) + Data(repeating: 0x33, count: 20) + Data([0x88, 0xac])
        let output = BCH.Output(value: 1_000, lockingScript: destination)
        func transaction(spending outpoints: [BCH.Outpoint], lockTime: UInt32) -> BCH {
            BCH(version: 2, inputs: outpoints.map {
                BCH.Input(previousTransactionHash: $0.transactionHash,
                          previousTransactionOutputIndex: $0.outputIndex, unlockingScript: Data([0x51]))
            }, outputs: [output], lockTime: lockTime)
        }

        let original = transaction(spending: [a, b], lockTime: 0)
        let candidate: BCH
        switch scenario {
        case .originalTransaction:
            candidate = original
        case .sameParentWrongIndex:
            candidate = transaction(spending: [.init(transactionHash: parent, outputIndex: 3), unrelated], lockTime: 1)
        case .multipleOverlappingInputs:
            candidate = transaction(spending: [a, b, unrelated], lockTime: 1)
        default:
            candidate = transaction(spending: [a, unrelated], lockTime: 1)
        }

        let originalHash = BCH.Hash(naturalOrder: OpalCrypto.Hashing.hash256(try original.encode()))
        var bytes = try candidate.encode()
        let candidateHash = BCH.Hash(naturalOrder: OpalCrypto.Hashing.hash256(bytes))
        var reportedHash = candidateHash
        let sibling = Data(repeating: 0x44, count: 32)
        let root = OpalCrypto.Hashing.hash256(sibling + candidateHash.naturalOrder)
        let previousBlockHash = Data(repeating: 0x55, count: 32)
        var header = OpalBase.Block.Header(
            version: 1, previousBlockHash: previousBlockHash, merkleRoot: root,
            time: 1, bits: 0x1d00ffff, nonce: 2
        )
        let encodedHeader = Data([1, 0, 0, 0]) + previousBlockHash + root
            + Data([1, 0, 0, 0, 0xff, 0xff, 0, 0x1d, 2, 0, 0, 0])
        let block = Spend.BlockReference(height: 10, hash: OpalCrypto.Hashing.hash256(encodedHeader))
        let laterTip = Spend.BlockReference(height: 11, hash: Data(repeating: 0x66, count: 32))
        let replacement = Spend.BlockReference(height: block.height, hash: Data(repeating: 0x77, count: 32))
        let selection: Set<BCH.Outpoint> = [a, b]
        let observationTime = Date(timeIntervalSince1970: 10_000)
        func view(
            network: OpalBase.Network.Environment = .mainnet, sourceID: String = "node-1",
            viewID: String = "view-1", tip: Spend.BlockReference? = nil, time: Date? = nil,
            selectedOutpoints: Set<BCH.Outpoint>? = nil
        ) -> Spend.View {
            Spend.View(network: network, sourceID: sourceID, viewID: viewID, tip: tip ?? laterTip,
                       observedAt: time ?? observationTime, selectedOutpoints: selectedOutpoints ?? selection)
        }

        var expectedView = view()
        var evidenceView = expectedView
        var activeBlock = block
        var proofHeight = block.height
        var proofHash: Data? = block.hash
        var branch = [sibling]
        var position: UInt32 = 1
        let outcome: Outcome
        switch scenario {
        case .overlappingInput:
            outcome = .match([a])
        case .multipleOverlappingInputs:
            outcome = .match([a, b])
        case .omittedProofHash:
            proofHash = nil
            expectedView = view(tip: block)
            evidenceView = expectedView
            outcome = .match([a])
        case .originalTransaction, .sameParentWrongIndex:
            outcome = .noMatch
        case .trailingBytes:
            bytes.append(0)
            outcome = .invalid(.invalidTransactionEncoding)
        case .invalidBytes:
            bytes = Data([2, 0, 0, 0, 0]) // Version followed by an empty input vector.
            outcome = .invalidTransaction(.cannotCreateTransaction)
        case .wrongID:
            reportedHash = parent
            outcome = .invalid(.transactionHashMismatch)
        case .malformedBranch:
            branch = [Data(sibling.dropLast())]
            outcome = .invalid(.invalidMerkleProof)
        case .invalidPosition:
            position = 2
            outcome = .invalid(.invalidMerkleProof)
        case .wrongRoot:
            branch = [parent.naturalOrder]
            outcome = .invalid(.merkleRootMismatch)
        case .invalidHeader:
            header = .init(version: 1, previousBlockHash: Data(), merkleRoot: root, time: 1, bits: 0x1d00ffff, nonce: 2)
            outcome = .invalid(.invalidHeader)
        case .reversedProofHash:
            proofHash = Data(block.hash.reversed())
            outcome = .invalid(.blockIdentityMismatch)
        case .wrongProofHeight:
            proofHeight = block.height + 1
            outcome = .invalid(.blockIdentityMismatch)
        case .missingActiveHash:
            activeBlock = .init(height: block.height, hash: Data())
            outcome = .invalid(.blockIdentityMismatch)
        case .detachedBlock:
            activeBlock = replacement
            proofHash = nil
            outcome = .invalid(.blockIdentityMismatch)
        case .aboveTip:
            expectedView = view(tip: .init(height: block.height - 1, hash: laterTip.hash))
            evidenceView = expectedView
            outcome = .invalid(.blockOutsideView)
        case .sameHeightReplacement:
            expectedView = view(tip: replacement)
            evidenceView = expectedView
            outcome = .invalid(.blockOutsideView)
        case .wrongNetwork:
            evidenceView = view(network: .chipnet)
            outcome = .invalid(.viewMismatch)
        case .wrongSource:
            evidenceView = view(sourceID: "node-2")
            outcome = .invalid(.viewMismatch)
        case .wrongView:
            evidenceView = view(viewID: "view-2")
            outcome = .invalid(.viewMismatch)
        case .wrongTip:
            evidenceView = view(tip: .init(height: laterTip.height, hash: replacement.hash))
            outcome = .invalid(.viewMismatch)
        case .wrongObservationTime:
            evidenceView = view(time: observationTime.addingTimeInterval(1))
            outcome = .invalid(.viewMismatch)
        case .wrongScope:
            evidenceView = view(selectedOutpoints: [a])
            outcome = .invalid(.viewMismatch)
        case .emptyScope:
            expectedView = view(selectedOutpoints: [])
            evidenceView = expectedView
            outcome = .invalid(.invalidRequest)
        }

        let evidence = Spend.Evidence(
            view: evidenceView, activeBlock: activeBlock, header: header, transactionHash: reportedHash,
            rawTransaction: bytes, proof: .init(blockHeight: proofHeight, position: position, branch: branch, blockHash: proofHash)
        )
        func verify() throws -> Spend? {
            try Spend.verify(originalTransactionHash: originalHash, expectedView: expectedView, evidence: evidence)
        }

        switch outcome {
        case .match(let outpoints):
            let result = try verify()
            let fact = try #require(result)
            #expect(fact.originalTransactionHash == originalHash)
            #expect(fact.competingTransactionHash == candidateHash)
            #expect(fact.matchingOutpoints == outpoints)
            #expect(fact.block == block)
            #expect(fact.view == expectedView)
            #expect(fact.outputs == [output])
        case .noMatch:
            #expect(try verify() == nil)
        case .invalid(let error):
            #expect(throws: error) { try verify() }
        case .invalidTransaction(let error):
            #expect(throws: error) { try verify() }
        }
    }
}
