// OpalBase+Address+Book+CoinSelection.swift

import Foundation

// MARK: - Coin Selection
extension _OpalBase.Address.Book {
    package enum CoinSelection: Sendable {
        case greedyLargestFirst
        case branchAndBound
        case sweepAll
    }
}

extension _OpalBase.Address.Book.CoinSelection {
    package enum TokenSelectionPolicy: Sendable {
        case excludeTokenUTXOs
        case allowTokenUTXOs
    }
    
    struct Configuration {
        let recipientOutputs: [OpalBase.Transaction.Output]
        let outputsWithChange: [OpalBase.Transaction.Output]
        let strategy: OpalBase.Address.Book.CoinSelection
        let shouldAllowDustDonation: Bool
        let tokenSelectionPolicy: TokenSelectionPolicy
        
        init(recipientOutputs: [OpalBase.Transaction.Output],
             outputsWithChange: [OpalBase.Transaction.Output],
             strategy: OpalBase.Address.Book.CoinSelection,
             shouldAllowDustDonation: Bool = false,
             tokenSelectionPolicy: TokenSelectionPolicy = .excludeTokenUTXOs) {
            self.recipientOutputs = recipientOutputs
            self.outputsWithChange = outputsWithChange
            self.strategy = strategy
            self.shouldAllowDustDonation = shouldAllowDustDonation
            self.tokenSelectionPolicy = tokenSelectionPolicy
        }
        
        init(recipientOutputs: [OpalBase.Transaction.Output],
             changeLockingScript: Data?,
             strategy: OpalBase.Address.Book.CoinSelection = .greedyLargestFirst,
             shouldAllowDustDonation: Bool = false,
             tokenSelectionPolicy: TokenSelectionPolicy = .excludeTokenUTXOs) {
            let outputsWithChange: [OpalBase.Transaction.Output]
            if let changeLockingScript {
                let changeTemplate = OpalBase.Transaction.Output(value: 0, lockingScript: changeLockingScript)
                outputsWithChange = recipientOutputs + [changeTemplate]
            } else {
                outputsWithChange = recipientOutputs
            }
            
            self.init(recipientOutputs: recipientOutputs,
                      outputsWithChange: outputsWithChange,
                      strategy: strategy,
                      shouldAllowDustDonation: shouldAllowDustDonation,
                      tokenSelectionPolicy: tokenSelectionPolicy)
        }
        
        static func makeTemplateConfiguration(strategy: OpalBase.Address.Book.CoinSelection = .greedyLargestFirst,
                                              shouldAllowDustDonation: Bool = false,
                                              tokenSelectionPolicy: TokenSelectionPolicy = .excludeTokenUTXOs) -> Self {
            Self(recipientOutputs: OpalBase.Address.Book.CoinSelection.Templates.recipientOutputs,
                 outputsWithChange: OpalBase.Address.Book.CoinSelection.Templates.outputsWithChange,
                 strategy: strategy,
                 shouldAllowDustDonation: shouldAllowDustDonation,
                 tokenSelectionPolicy: tokenSelectionPolicy)
        }
    }
    
    struct Evaluation {
        let excess: UInt64
        let fee: UInt64
    }
    
    enum Templates {
        static let lockingScript: Data = Data(repeating: 0, count: 25)
        static let recipientOutputs: [OpalBase.Transaction.Output] = [OpalBase.Transaction.Output(value: 0,
                                                                                lockingScript: lockingScript)]
        static let outputsWithChange: [OpalBase.Transaction.Output] = {
            let recipient = OpalBase.Transaction.Output(value: 0, lockingScript: lockingScript)
            let change = OpalBase.Transaction.Output(value: 0, lockingScript: lockingScript)
            return [recipient, change]
        }()
    }
    
    static func evaluate(configuration: Configuration,
                         total: UInt64,
                         inputCount: Int,
                         targetAmount: UInt64,
                         minimumRelayFeeRate: UInt64,
                         feePerByte: UInt64) throws -> Evaluation? {
        let changeOutputTemplate: OpalBase.Transaction.Output? = configuration.outputsWithChange.count > configuration.recipientOutputs.count
            ? configuration.outputsWithChange.last
            : nil
        let changeDustThreshold = try changeOutputTemplate?.calculateDustThreshold(feeRate: minimumRelayFeeRate) ?? 0
        let feeWithoutChange = try OpalBase.Transaction.estimateFee(inputCount: inputCount,
                                                           outputs: configuration.recipientOutputs,
                                                           feePerByte: feePerByte)
        let requiredWithoutChange = try targetAmount.addOrThrow(
            feeWithoutChange,
            overflowError: OpalBase.Address.Book.Error.paymentExceedsMaximumAmount
        )
        
        if total >= requiredWithoutChange {
            let excess = total - requiredWithoutChange
            if excess == 0 {
                return Evaluation(excess: excess, fee: feeWithoutChange)
            }
            if configuration.shouldAllowDustDonation,
               changeOutputTemplate?.tokenData == nil,
               excess < changeDustThreshold {
                return Evaluation(excess: excess, fee: total - targetAmount)
            }
        }

        guard changeOutputTemplate != nil else { return nil }
        
        let feeWithChange = try OpalBase.Transaction.estimateFee(inputCount: inputCount,
                                                        outputs: configuration.outputsWithChange,
                                                        feePerByte: feePerByte)
        let requiredWithChange = try targetAmount.addOrThrow(
            feeWithChange,
            overflowError: OpalBase.Address.Book.Error.paymentExceedsMaximumAmount
        )
        
        guard total >= requiredWithChange else { return nil }
        
        let change = total - requiredWithChange
        guard change >= changeDustThreshold else { return nil }
        
        return Evaluation(excess: change, fee: feeWithChange)
    }
}
