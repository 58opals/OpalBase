// OpalBase+Account~Command~SpendPreparation.swift

import Foundation
import OpalDiagnostics

// MARK: - Spend
extension _OpalBase.Account {
    /// Estimates the fee paid by an ordinary BCH spend, including any permitted dust donation.
    ///
    /// Pass the account's currently spendable UTXOs, omitting unavailable outputs such as
    /// reserved, claimed, or disputed UTXOs. Token-bearing UTXOs are excluded from selection.
    /// Uses standard P2PKH inputs and change with Schnorr sizing. Returns `nil` if valid
    /// inputs cannot fund the payment under its selection policy. Throws for invalid or
    /// unsupported payments and snapshots.
    /// Call `prepareSpend(_:feePolicy:)` and review the plan before approving a payment.
    public static func estimateSpendFee(
        _ payment: Payment,
        spendableUTXOs: [Snapshot.AddressBook.UTXO],
        feePolicy: OpalBase.Wallet.FeePolicy = .init()
    ) throws -> OpalBase.Satoshi? {
        let outputPreparation = try makeBCHSpendOutputs(for: payment, feePolicy: feePolicy)
        let changeTemplate = OpalBase.Script.p2pkh_OPCHECKSIG(hash: .init(Data(repeating: 0, count: 20)))
        let configuration = outputPreparation.coinSelectionConfiguration(
            for: payment,
            changeLockingScript: changeTemplate.data
        )
        let selectedUTXOs: [OpalBase.Transaction.Output.Unspent]
        do {
            let candidates = try OpalBase.Address.Book.makeSnapshotUTXOs(from: spendableUTXOs) { lockingScript in
                guard case .p2pkh_OPCHECKSIG = try? OpalBase.Script.decode(lockingScript: lockingScript) else {
                    throw OpalBase.Address.Book.Error.invalidSnapshotUTXOLockingScript(lockingScript)
                }
            }
            selectedUTXOs = try OpalBase.Address.Book.selectUTXOs(
                from: candidates,
                targetAmount: outputPreparation.targetAmount,
                feePerByte: outputPreparation.feeRate,
                configuration: configuration
            )
        } catch OpalBase.Address.Book.Error.insufficientFunds,
                OpalBase.Transaction.Error.insufficientFunds(required: _) {
            return nil
        } catch {
            throw Error.coinSelectionFailed(error)
        }

        let funding = try evaluateBCHSpendFunding(
            inputs: selectedUTXOs,
            outputPreparation: outputPreparation,
            configuration: configuration
        )
        return try OpalBase.Satoshi(funding.fee)
    }

    public func prepareSpend(_ payment: Payment,
                             feePolicy: OpalBase.Wallet.FeePolicy = .init()) async throws -> SpendPlan {
        try await prepareSpend(payment, feePolicy: feePolicy, boundedChangeEntry: nil, boundedFrontier: nil)
    }

    func prepareSpend(_ payment: Payment, feePolicy: OpalBase.Wallet.FeePolicy,
                      boundedChangeEntry: OpalBase.Address.Book.Entry?, boundedFrontier: OpalBase.ConfirmedAddressFrontier?) async throws -> SpendPlan {
        try await OpalDiagnostics.withTraceID {
            let fields = [
                OpalDiagnostics.Field.operation("spend_prepare"),
                OpalDiagnostics.Field.module(),
                OpalDiagnostics.Field.publicValue(OpalDiagnostics.Field.Name.recipientCount, payment.recipients.count)
            ]
            OpalDiagnostics.record(
                OpalDiagnostics.Event.spendPrepareStarted,
                category: OpalDiagnostics.Category.account,
                fields: fields
            )

            do {
                try requirePrivateKeyMaterial()
                let outputPreparation = try await prepareBCHSpendOutputs(
                    for: payment,
                    feePolicy: feePolicy
                )
                let fundingPreparation = try await prepareBCHSpendFunding(
                    for: payment,
                    outputPreparation: outputPreparation,
                    preferredChangeEntry: boundedChangeEntry
                )

                let (reservation, reservedChangeEntry, signingKeys) = try await reserveSpendAndDeriveSigningKeys(
                    utxos: fundingPreparation.inputs,
                    changeEntry: fundingPreparation.changeEntry,
                    tokenSelectionPolicy: .excludeTokenUTXOs,
                    reuseMatchingReservation: boundedChangeEntry == nil,
                    requiresExactChangeEntry: boundedChangeEntry != nil,
                    mapReservationError: { Error.coinSelectionFailed($0) }
                )
                if let boundedFrontier {
                    do { try await addressBook.bindBoundedReservation(reservation, frontier: boundedFrontier) }
                    catch { try await addressBook.releaseSpendReservation(reservation, outcome: .cancelled); throw error }
                }
                let reservationHandle = OpalBase.Account.SpendReservation(addressBook: addressBook, reservation: reservation)
                let changeOutput = OpalBase.Transaction.Output(value: fundingPreparation.initialChangeValue, address: reservedChangeEntry.address)

                let plan = SpendPlan(payment: payment,
                                     feeRate: outputPreparation.feeRate,
                                     inputs: fundingPreparation.inputs,
                                     totalSelectedAmount: fundingPreparation.totalSelectedAmount,
                                     targetAmount: outputPreparation.targetAmount,
                                     shouldAllowDustDonation: payment.shouldAllowDustDonation,
                                     reservationHandle: reservationHandle,
                                     changeOutput: changeOutput,
                                     recipientOutputs: outputPreparation.recipientOutputs,
                                     signingKeys: signingKeys,
                                     shouldRandomizeRecipientOrdering: privacyConfiguration.shouldRandomizeRecipientOrdering)
                OpalDiagnostics.record(
                    OpalDiagnostics.Event.spendPrepareSucceeded,
                    category: OpalDiagnostics.Category.account,
                    fields: fields + [
                        OpalDiagnostics.Field.publicValue(OpalDiagnostics.Field.Name.inputCount, fundingPreparation.inputs.count),
                        OpalDiagnostics.Field.publicValue(OpalDiagnostics.Field.Name.outputCount, outputPreparation.recipientOutputs.count)
                    ]
                )
                return plan
            } catch {
                OpalDiagnostics.record(
                    OpalDiagnostics.Event.spendPrepareFailed,
                    category: OpalDiagnostics.Category.account,
                    fields: fields + OpalDiagnostics.Field.errorFields(for: error)
                )
                throw error
            }
        }
    }

    func prepareSpendForExternalReview(
        _ payment: Payment,
        feePolicy: OpalBase.Wallet.FeePolicy = .init(),
        signatureFormat: OpalBase.Transaction.SignatureFormat = .schnorr,
        unlockers: [OpalBase.Transaction.Output.Unspent: OpalBase.Transaction.Unlocker] = .init()
    ) async throws -> OpalBase.WalletUnsignedSpendPlan {
        try await OpalDiagnostics.withTraceID {
            let fields = [
                OpalDiagnostics.Field.operation("spend_prepare_external_review"),
                OpalDiagnostics.Field.module(),
                OpalDiagnostics.Field.publicValue(OpalDiagnostics.Field.Name.recipientCount, payment.recipients.count)
            ]
            OpalDiagnostics.record(
                OpalDiagnostics.Event.spendPrepareStarted,
                category: OpalDiagnostics.Category.account,
                fields: fields
            )

            do {
                let outputPreparation = try await prepareBCHSpendOutputs(
                    for: payment,
                    feePolicy: feePolicy
                )

                try OpalBase.Transaction.requireTransactionSigningSupport(
                    signatureFormat: signatureFormat,
                    unlockers: unlockers.values
                )
                let fundingPreparation = try await prepareBCHSpendFunding(
                    for: payment,
                    outputPreparation: outputPreparation
                )

                let reservation: OpalBase.Address.Book.SpendReservation
                do {
                    reservation = try await addressBook.reserveSpend(
                        utxos: fundingPreparation.inputs,
                        changeEntry: fundingPreparation.changeEntry,
                        tokenSelectionPolicy: .excludeTokenUTXOs
                    )
                } catch {
                    throw Error.coinSelectionFailed(error)
                }
                let reservationHandle = OpalBase.Account.SpendReservation(
                    addressBook: addressBook,
                    reservation: reservation
                )
                let changeOutput = OpalBase.Transaction.Output(
                    value: fundingPreparation.initialChangeValue,
                    address: reservation.changeEntry.address
                )
                let outputOrderingStrategy: OpalBase.Transaction.OutputOrderingStrategy = privacyConfiguration.shouldRandomizeRecipientOrdering
                ? .privacyRandomized
                : .canonicalBIP69
                let envelope: OpalBase.WalletUnsignedTransactionEnvelope
                let orderedEnvelopeInputs: [OpalBase.Transaction.Output.Unspent]
                do {
                    envelope = try OpalBase.Transaction.makeUnsignedTransactionEnvelope(
                        unspentOutputs: fundingPreparation.inputs,
                        recipientOutputs: outputPreparation.recipientOutputs,
                        changeOutput: changeOutput,
                        outputOrderingStrategy: outputOrderingStrategy,
                        signatureFormat: signatureFormat,
                        feePerByte: outputPreparation.feeRate,
                        shouldAllowDustDonation: payment.shouldAllowDustDonation,
                        unlockers: unlockers
                    )
                    orderedEnvelopeInputs = try Self.orderUnspentOutputs(
                        fundingPreparation.inputs,
                        toMatch: envelope.unsignedTransaction.inputs
                    )
                } catch {
                    try await reservationHandle.cancel()
                    throw Error.transactionBuildFailed(error)
                }

                OpalDiagnostics.record(
                    OpalDiagnostics.Event.spendPrepareSucceeded,
                    category: OpalDiagnostics.Category.account,
                    fields: fields + [
                        OpalDiagnostics.Field.publicValue(OpalDiagnostics.Field.Name.inputCount, fundingPreparation.inputs.count),
                        OpalDiagnostics.Field.publicValue(OpalDiagnostics.Field.Name.outputCount, outputPreparation.recipientOutputs.count)
                    ]
                )

                return OpalBase.WalletUnsignedSpendPlan(
                    payment: payment,
                    feeRate: outputPreparation.feeRate,
                    inputs: orderedEnvelopeInputs,
                    totalSelectedAmount: fundingPreparation.totalSelectedAmount,
                    targetAmount: outputPreparation.targetAmount,
                    envelope: envelope,
                    reservationHandle: reservationHandle
                )
            } catch {
                OpalDiagnostics.record(
                    OpalDiagnostics.Event.spendPrepareFailed,
                    category: OpalDiagnostics.Category.account,
                    fields: fields + OpalDiagnostics.Field.errorFields(for: error)
                )
                throw error
            }
        }
    }
}

private extension _OpalBase.Account {
    static func orderUnspentOutputs(
        _ unspentOutputs: [OpalBase.Transaction.Output.Unspent],
        toMatch inputs: [OpalBase.Transaction.Input]
    ) throws -> [OpalBase.Transaction.Output.Unspent] {
        var remainingUnspentOutputs = unspentOutputs

        return try inputs.map { input in
            guard let index = remainingUnspentOutputs.firstIndex(where: { unspentOutput in
                unspentOutput.previousTransactionHash == input.previousTransactionHash
                    && unspentOutput.previousTransactionOutputIndex == input.previousTransactionOutputIndex
            }) else {
                throw OpalBase.Transaction.Error.cannotCreateTransaction
            }

            return remainingUnspentOutputs.remove(at: index)
        }
    }

    struct BCHSpendOutputPreparation {
        let targetAmount: OpalBase.Satoshi
        let feeRate: UInt64
        var recipientOutputs: [OpalBase.Transaction.Output]

        func coinSelectionConfiguration(
            for payment: Payment,
            changeLockingScript: Data
        ) -> OpalBase.Address.Book.CoinSelection.Configuration {
            .init(
                recipientOutputs: recipientOutputs,
                changeLockingScript: changeLockingScript,
                strategy: payment.coinSelection.addressBookStrategy,
                shouldAllowDustDonation: payment.shouldAllowDustDonation,
                tokenSelectionPolicy: .excludeTokenUTXOs
            )
        }
    }

    struct BCHSpendFundingPreparation {
        let changeEntry: OpalBase.Address.Book.Entry
        let inputs: [OpalBase.Transaction.Output.Unspent]
        let totalSelectedAmount: OpalBase.Satoshi
        let initialChangeValue: UInt64
    }

    func prepareBCHSpendFunding(
        for payment: Payment,
        outputPreparation: BCHSpendOutputPreparation,
        preferredChangeEntry: OpalBase.Address.Book.Entry? = nil
    ) async throws -> BCHSpendFundingPreparation {
        let changeEntry: OpalBase.Address.Book.Entry
        if let preferredChangeEntry { changeEntry = preferredChangeEntry }
        else { changeEntry = try await addressBook.selectNextEntry(for: .change) }

        let configuration = outputPreparation.coinSelectionConfiguration(
            for: payment,
            changeLockingScript: changeEntry.address.lockingScript.data
        )

        let selectedUTXOs: [OpalBase.Transaction.Output.Unspent]
        do {
            selectedUTXOs = try await addressBook.selectUTXOs(
                targetAmount: outputPreparation.targetAmount,
                feePerByte: outputPreparation.feeRate,
                configuration: configuration
            )
        } catch {
            throw Error.coinSelectionFailed(error)
        }

        let heuristicallyOrderedInputs = await privacyShaper.applyCoinSelectionHeuristics(to: selectedUTXOs)
        let funding = try Self.evaluateBCHSpendFunding(
            inputs: heuristicallyOrderedInputs,
            outputPreparation: outputPreparation,
            configuration: configuration
        )
        return .init(
            changeEntry: changeEntry,
            inputs: heuristicallyOrderedInputs,
            totalSelectedAmount: funding.totalSelectedAmount,
            initialChangeValue: funding.totalSelectedAmount.uint64 - outputPreparation.targetAmount.uint64
        )
    }

    static func evaluateBCHSpendFunding(
        inputs: [OpalBase.Transaction.Output.Unspent],
        outputPreparation: BCHSpendOutputPreparation,
        configuration: OpalBase.Address.Book.CoinSelection.Configuration
    ) throws -> (totalSelectedAmount: OpalBase.Satoshi, fee: UInt64) {
        let targetAmount = outputPreparation.targetAmount.uint64
        let totalSelectedAmount = try inputs.sumSatoshi(or: Error.paymentExceedsMaximumAmount) { input in
            try OpalBase.Satoshi(input.value)
        }
        let total = totalSelectedAmount.uint64

        guard total >= targetAmount else {
            throw Error.coinSelectionFailed(OpalBase.Transaction.Error.insufficientFunds(required: targetAmount - total))
        }

        do {
            if let evaluation = try OpalBase.Address.Book.CoinSelection.evaluate(
                configuration: configuration,
                total: total,
                inputCount: inputs.count,
                targetAmount: targetAmount,
                minimumRelayFeeRate: OpalBase.Transaction.minimumRelayFeeRate,
                feePerByte: outputPreparation.feeRate
            ) {
                return (totalSelectedAmount, evaluation.fee)
            }

            let feeWithoutChange = try OpalBase.Transaction.estimateFee(
                inputCount: inputs.count,
                outputs: outputPreparation.recipientOutputs,
                feePerByte: outputPreparation.feeRate
            )
            let requiredAmount = try targetAmount.addOrThrow(feeWithoutChange, overflowError: Error.paymentExceedsMaximumAmount)
            let requiredAdditionalAmount = requiredAmount > total ? requiredAmount - total : 0
            throw Error.coinSelectionFailed(OpalBase.Transaction.Error.insufficientFunds(required: requiredAdditionalAmount))
        } catch let error as Error {
            throw error
        } catch {
            throw Error.coinSelectionFailed(error)
        }
    }

    func prepareBCHSpendOutputs(
        for payment: Payment,
        feePolicy: OpalBase.Wallet.FeePolicy
    ) async throws -> BCHSpendOutputPreparation {
        var preparation = try Self.makeBCHSpendOutputs(for: payment, feePolicy: feePolicy)
        preparation.recipientOutputs = try await privacyShaper.organizeOutputs(preparation.recipientOutputs)
        return preparation
    }

    static func makeBCHSpendOutputs(
        for payment: Payment,
        feePolicy: OpalBase.Wallet.FeePolicy
    ) throws -> BCHSpendOutputPreparation {
        guard !payment.recipients.isEmpty else { throw Error.paymentHasNoRecipients }

        if payment.recipients.contains(where: { $0.tokenData != nil }) { throw Error.paymentDoesNotSupportTokensUseTokenTransfer }
        if payment.tokenInputPolicy == .allowTokenUTXOs { throw Error.paymentCannotSpendTokenUTXOs }

        let targetAmount = try payment.recipients.sumSatoshi(or: Error.paymentExceedsMaximumAmount) { recipient in
            recipient.amount
        }

        let feeRate = feePolicy.recommendFeeRate(
            for: payment.feeContext,
            override: payment.feeOverride
        )
        let recipientOutputs = payment.recipients.map { recipient in
            OpalBase.Transaction.Output(
                value: recipient.amount.uint64,
                address: recipient.address,
                tokenData: nil
            )
        }
        for output in recipientOutputs {
            let dustThreshold = try output.calculateDustThreshold(feeRate: OpalBase.Transaction.minimumRelayFeeRate)
            guard output.value >= dustThreshold else {
                throw Error.coinSelectionFailed(OpalBase.Transaction.Error.outputValueIsLessThanTheDustLimit)
            }
        }
        return BCHSpendOutputPreparation(
            targetAmount: targetAmount,
            feeRate: feeRate,
            recipientOutputs: recipientOutputs
        )
    }
}
