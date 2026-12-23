// AccountChainRefreshValidator.swift

import Foundation
import Testing
import OpalBaseTestSupport
@testable import OpalBase

@Suite("Account chain reconciliation", .tags(.unit, .wallet))
struct AccountChainRefreshValidator {
    @Test("The first notification publishes the whole owned spend", arguments: [false, true])
    func spendReconcilesBothAddresses(changeFirst: Bool) async throws {
        let fixture = try await Fixture()
        let spend = try fixture.makeSpend()
        let coin = spend.coin(at: 1)
        let client = WalletFulcrumReadinessAddressClient()
        let receiving = fixture.receiving.string
        let change = fixture.change.string
        let spendingHistory = [fixture.funding.history, spend.history]
        await client.setUnspentReplies([.value([coin]), .value([coin])], for: change)
        await client.setHistoryReplies([.value([spend.history]), .value([spend.history])], for: change)
        await client.setHistoryReplies([.value(spendingHistory), .value(spendingHistory)], for: receiving)
        let account = fixture.account
        let raw = RawReads(fixture.fundingBytes.merging([spend.hash: spend.raw]) { original, _ in original })
        let transactionReader = OpalBase.Network.TransactionReader(raw)
        let monitor = fixture.makeMonitor(client, transactionReader: transactionReader)
        let stream = await monitor.makeObservationStream(autoStart: false)
        let generation = await monitor.eventHub.makeMutationPermit()
        let address = changeFirst ? fixture.change : fixture.receiving
        let result = await OpalBase.Wallet.Fulcrum.Monitor.handleAddressUpdate(
            for: address, dependencies: monitor.dependencies, mutationPermit: generation
        )
        let snapshot = try await account.makeChainStateSnapshot()
        #expect(await raw.requests.count == 2)
        let otherAddress = changeFirst ? fixture.receiving : fixture.change
        _ = await OpalBase.Wallet.Fulcrum.Monitor.handleAddressUpdate(
            for: otherAddress, dependencies: monitor.dependencies, mutationPermit: generation
        )
        #expect(await raw.requests.count == 2)
        #expect(try await account.makeChainStateSnapshot().history == snapshot.history)

        let scripts = Set([fixture.receiving, fixture.change].map { $0.makeScriptHash().hexadecimalString })
        #expect(result.successfulPermit != nil)
        #expect(snapshot.balance == (try OpalBase.Satoshi(9_800)))
        #expect(snapshot.addressBook.utxos.map(\.value) == [9_800])
        #expect(snapshot.history.count == 2)
        #expect(snapshot.addressBook.changeEntries.count == 21)
        let spendRecord = try #require(snapshot.history.first { $0.transactionHash == spend.hash })
        #expect(spendRecord.chainMetadata.scriptHashes == scripts)
        let ownedScripts = Set([fixture.receiving, fixture.change].filter {
            spendRecord.chainMetadata.scriptHashes.contains($0.makeScriptHash().hexadecimalString)
        }.map { $0.lockingScript.data })
        let received = spend.transaction.outputs.filter { ownedScripts.contains($0.lockingScript) }.reduce(0) { $0 + Int($1.value) }
        let previous = fixture.funding.coin(at: 0)
        let spent = ownedScripts.contains(previous.lockingScript) ? Int(previous.value) : 0
        #expect(received - spent == -15_200)

        do {
            let addressOnly = try await AccountReadOnlyRuntimeValidator.makeReadOnlyAccount(from: account)
            let recordedSpend = OpalBase.Network.TransactionHistoryEntry(
                transactionIdentifier: spend.history.transactionIdentifier,
                blockHeight: changeFirst ? spend.history.blockHeight : spend.history.blockHeight + 1,
                fee: nil
            )
            await client.setUnspentReplies([.value([previous])], for: receiving)
            await client.setHistoryReplies([.value([fixture.funding.history, recordedSpend])], for: receiving)
            await client.setUnspentReplies([.value([coin])], for: change)
            await client.setHistoryReplies([.value([recordedSpend])], for: change)
            await #expect(throws: OpalBase.Network.Error.self) {
                try await addressOnly.refreshChainState(using: .init(client))
            }
            let retained = try await addressOnly.makeChainStateSnapshot()
            #expect(retained.isStale)
            #expect(retained.balance.uint64 == 9_800)
            #expect(retained.addressBook.utxos == snapshot.addressBook.utxos)
        }

        let wrongValue = OpalBase.Transaction.Output.Unspent(
            value: 24_999, lockingScript: previous.lockingScript,
            previousTransactionHash: previous.previousTransactionHash, previousTransactionOutputIndex: 0
        )
        let fabricatedIndex = OpalBase.Transaction.Output.Unspent(
            value: previous.value, lockingScript: previous.lockingScript,
            previousTransactionHash: previous.previousTransactionHash, previousTransactionOutputIndex: 1
        )
        let unexpectedCoins = changeFirst ? [fabricatedIndex, previous] : [previous, fabricatedIndex]
        let badReads = unexpectedCoins.map { (coins: [$0], hasSpend: true) } +
            [(coins: [], hasSpend: false), (coins: [wrongValue], hasSpend: false)]
        for read in badReads {
            await client.setUnspentReplies([.value(read.coins)], for: receiving)
            await client.setHistoryReplies([.value(read.hasSpend ? spendingHistory : [fixture.funding.history])], for: receiving)
            await client.setUnspentReplies([.value(read.hasSpend ? [coin] : [])], for: change)
            await client.setHistoryReplies([.value(read.hasSpend ? [spend.history] : [])], for: change)
            await #expect(throws: OpalBase.Network.Error.self) {
                try await account.refreshMonitoringAddressChainState(
                    for: read.hasSpend ? fixture.receiving : address,
                    using: .init(client), includeUnconfirmed: true, transactionReader: transactionReader,
                    mutationPermit: generation, didRefreshHistory: { _ in Issue.record("Contradictory reads published history") },
                    didRefreshUTXOs: { _ in Issue.record("Contradictory reads published inventory") }
                )
            }
            let retained = try await account.makeChainStateSnapshot()
            #expect(retained.isStale)
            #expect(retained.history == snapshot.history)
            #expect(retained.addressBook.utxos == snapshot.addressBook.utxos)
        }

        let beforeWithdrawal = Self.readCounts(await client.queries.snapshot())
        let rawBeforeWithdrawal = await raw.requests.count
        await client.setUnspentReplies([.value([previous])], for: receiving)
        await client.setHistoryReplies([.value([fixture.funding.history])], for: receiving)
        await client.setUnspentReplies([.value([])], for: change)
        await client.setHistoryReplies([.value([])], for: change)
        let withdrawn = await OpalBase.Wallet.Fulcrum.Monitor.handleAddressUpdate(
            for: address, dependencies: monitor.dependencies, mutationPermit: generation
        )
        #expect(withdrawn.successfulPermit != nil)
        let restored = try await account.makeChainStateSnapshot()
        #expect(restored.balance.uint64 == 25_000)
        #expect(restored.addressBook.utxos.map(\.value) == [25_000])
        #expect(restored.history.map(\.transactionHash) == [fixture.funding.hash])
        let restoredIsStale = restored.isStale
        #expect(!restoredIsStale)
        let afterWithdrawal = Self.readCounts(await client.queries.snapshot())
        #expect(afterWithdrawal.history - beforeWithdrawal.history == 2)
        #expect(afterWithdrawal.unspent - beforeWithdrawal.unspent == 2)
        #expect(await raw.requests.count - rawBeforeWithdrawal == 2)
        await monitor.stop()

        var published: [OpalBase.Transaction.History.Record] = []
        var removed: [OpalBase.Transaction.Hash] = []
        for try await observation in stream {
            if case .event(.historyChanged(let changes)) = observation {
                published += changes.inserted.filter { $0.transactionHash == spend.hash }
                removed += changes.removed
            }
        }
        #expect(published.map(\.chainMetadata.scriptHashes) == [scripts])
        #expect(removed == [spend.hash])
    }

    @Test("An overlapping address read cannot overwrite the newer account commit")
    func overlappingReads() async throws {
        let fixture = try await Fixture()
        let beforeSpend = await fixture.account.makeSnapshot()
        let spend = try fixture.makeSpend()
        let client = WalletFulcrumReadinessAddressClient()
        let held = WalletFulcrumReadinessQueryGate<[OpalBase.Network.TransactionHistoryEntry]>()
        let receiving = fixture.receiving.string
        let change = fixture.change.string
        let raw = RawReads(fixture.fundingBytes.merging([spend.hash: spend.raw]) { original, _ in original })
        let monitor = fixture.makeMonitor(client, transactionReader: .init(raw))
        let permit = await monitor.eventHub.makeMutationPermit()
        await client.setUnspentReplies([.value([]), .value([spend.coin(at: 1)]), .value([spend.coin(at: 1)])], for: change)
        await client.setHistoryReplies([.held(held), .value([spend.history]), .value([spend.history])], for: change)
        await client.setHistoryReplies([.value([fixture.funding.history, spend.history])], for: receiving)
        let older = Task {
            await OpalBase.Wallet.Fulcrum.Monitor.handleAddressUpdate(
                for: fixture.change, dependencies: monitor.dependencies, mutationPermit: permit
            )
        }
        defer {
            held.fail("overlapping refresh test cleanup")
            older.cancel()
        }
        _ = try await client.queries.wait("older change-address history read is held") {
            WalletFulcrumReadinessAddressClient.Query.historyCount(change, in: $0) == 1
        }
        let newer = try await walletFulcrumReadinessBounded("newer refresh completes while the older read waits") {
            await OpalBase.Wallet.Fulcrum.Monitor.handleAddressUpdate(
                for: fixture.receiving, dependencies: monitor.dependencies, mutationPermit: permit
            )
        }
        #expect(newer.successfulPermit != nil)
        let committed = try await fixture.account.makeChainStateSnapshot()
        #expect(committed.balance.uint64 == 9_800)
        held.succeed([])
        #expect(await older.value.successfulPermit != nil)
        let final = try await fixture.account.makeChainStateSnapshot()
        #expect(final.balance == committed.balance)
        #expect(final.addressBook.utxos == committed.addressBook.utxos)
        #expect(final.history == committed.history)
        #expect(!final.isStale)
        #expect(WalletFulcrumReadinessAddressClient.Query.historyCount(change, in: await client.queries.snapshot()) == 3)

        // A newer covering commit can keep the coin while the older list omitted it.
        let oldHistory = WalletFulcrumReadinessQueryGate<[OpalBase.Network.TransactionHistoryEntry]>()
        await client.setUnspentReplies([.value([]), .value([spend.coin(at: 1)])], for: change)
        let confirmed = OpalBase.Network.TransactionHistoryEntry(transactionIdentifier: spend.history.transactionIdentifier,
                                                               blockHeight: 11, fee: nil)
        await client.setHistoryReplies([.held(oldHistory), .value([confirmed])], for: change)
        await client.setHistoryReplies([.value([fixture.funding.history, confirmed])], for: receiving)
        let lateFailure = Task {
            try await fixture.account.refreshMonitoringAddressChainState(
                for: fixture.change, using: .init(client), includeUnconfirmed: true, transactionReader: .init(raw),
                mutationPermit: permit, didRefreshHistory: { _ in Issue.record("Older history published") },
                didRefreshUTXOs: { _ in Issue.record("Older inventory published") }
            )
        }
        defer {
            oldHistory.fail("late refresh test cleanup")
            lateFailure.cancel()
        }
        _ = try await client.queries.wait("older empty inventory is followed by pending history") {
            WalletFulcrumReadinessAddressClient.Query.historyCount(change, in: $0) == 4
        }
        let covering = try await walletFulcrumReadinessBounded("covering refresh confirms the change coin") {
            await OpalBase.Wallet.Fulcrum.Monitor.handleAddressUpdate(
                for: fixture.receiving, dependencies: monitor.dependencies, mutationPermit: permit
            )
        }
        try #require(covering.successfulPermit != nil)
        oldHistory.fail(URLError(.timedOut))
        await #expect(throws: OpalBase.Address.Book.Error.self) { try await lateFailure.value }
        let afterLateFailure = try await fixture.account.makeChainStateSnapshot()
        #expect(afterLateFailure.disputedOutpoints.isEmpty)
        #expect(afterLateFailure.addressBook.utxos == committed.addressBook.utxos)

        let changeCoin = spend.coin(at: 1)
        await client.setUnspentReplies([.value([changeCoin])], for: change)
        await client.setHistoryReplies([.value([confirmed])], for: change)
        let refreshedChange = await OpalBase.Wallet.Fulcrum.Monitor.handleAddressUpdate(
            for: fixture.change, dependencies: monitor.dependencies, mutationPermit: permit
        )
        try #require(refreshedChange.successfulPermit != nil)
        let timeout = WalletFulcrumReadinessQueryGate<[OpalBase.Network.TransactionHistoryEntry]>()
        timeout.fail(URLError(.timedOut))
        let moved = OpalBase.Network.TransactionHistoryEntry(transactionIdentifier: spend.history.transactionIdentifier,
                                                           blockHeight: 12, fee: nil)
        await client.setHistoryReplies([.value([fixture.funding.history, moved])], for: receiving)
        await client.setUnspentReplies([.value([])], for: change)
        await client.setHistoryReplies([.held(timeout)], for: change)
        let relatedFailure = await OpalBase.Wallet.Fulcrum.Monitor.handleAddressUpdate(
            for: fixture.receiving, dependencies: monitor.dependencies, mutationPermit: permit
        )
        #expect(relatedFailure.retry == .immediate)
        let changeReads = WalletFulcrumReadinessAddressClient.Query.historyCount(change, in: await client.queries.snapshot())
        await client.setHistoryReplies([.value([fixture.funding.history, confirmed])], for: receiving)
        let receivingOnly = await OpalBase.Wallet.Fulcrum.Monitor.handleAddressUpdate(
            for: fixture.receiving, dependencies: monitor.dependencies, mutationPermit: permit
        )
        try #require(receivingOnly.successfulPermit != nil)
        #expect(WalletFulcrumReadinessAddressClient.Query.historyCount(change, in: await client.queries.snapshot()) == changeReads)
        let disputed = try await fixture.account.makeChainStateSnapshot()
        #expect(disputed.disputedOutpoints == [.init(changeCoin)])
        #expect(disputed.isStale)
        #expect(disputed.addressBook.utxos == committed.addressBook.utxos)

        let withChange = await fixture.account.makeSnapshot()
        try await fixture.account.refresh(with: withChange)
        let reloaded = try await fixture.account.makeChainStateSnapshot()
        #expect(reloaded.disputedOutpoints == [.init(changeCoin)])
        #expect(reloaded.isStale)
        try await fixture.account.refresh(with: beforeSpend)
        let withoutChange = try await fixture.account.makeChainStateSnapshot()
        #expect(withoutChange.balance.uint64 == 25_000)
        #expect(!withoutChange.isStale)
        await monitor.stop()
    }

    @Test("Initial hydration without a transaction reader tolerates overlapping empty addresses")
    func overlappingInitialHydration() async throws {
        typealias Monitor = OpalBase.Wallet.Fulcrum.Monitor
        let account = try await AccountReadOnlyRuntimeValidator.makeReadOnlyAccount(from: AccountTestFixtures.makeAccount())
        let receiving = try await account.selectNextDerivedAddress(for: .receiving).address
        let emptyAddresses = await account.listTrackedEntries().map(\.address).filter { $0 != receiving }.prefix(2)
        let mined = AccountTestFixtures.makeHistoryEntry(hashByte: 1, blockHeight: 10)
        let client = WalletFulcrumReadinessAddressClient()
        let monitor = Monitor(account: account, addressReader: .init(client),
                              blockHeaderReader: .init(WalletFulcrumReadinessHeaderClient()),
                              transactionClient: .init(confirmations: TransactionConfirmationClientTestActor()),
                              monitorsBlockHeaders: false)
        let stream = await monitor.makeObservationStream(autoStart: false)
        let permit = await monitor.eventHub.makeMutationPermit()
        let gates = emptyAddresses.map { _ in
            WalletFulcrumReadinessQueryGate<[OpalBase.Network.TransactionHistoryEntry]>()
        }
        await client.setHistoryReplies(gates.map { .held($0) } + [.value([mined])], for: receiving.string)

        // The fallback reads every address. Finish a newer empty hydration during each attempted sweep.
        let overlapping = Task {
            for (attempt, pair) in zip(emptyAddresses, gates).enumerated() {
                let (address, history) = pair
                _ = try await client.queries.wait("Receiving history read is held") {
                    WalletFulcrumReadinessAddressClient.Query.historyCount(receiving.string, in: $0) == attempt + 1
                }
                let result = await Monitor.handleAddressUpdate(
                    for: address, dependencies: monitor.dependencies, mutationPermit: permit
                )
                #expect(result.successfulPermit != nil)
                history.succeed([mined])
            }
        }
        defer {
            for gate in gates { gate.fail("Initial hydration test cleanup") }
            overlapping.cancel()
        }
        let initial = try await walletFulcrumReadinessBounded("Receiving address hydration finishes") {
            await Monitor.handleAddressUpdate(for: receiving, dependencies: monitor.dependencies, mutationPermit: permit)
        }
        overlapping.cancel()
        _ = await overlapping.result
        #expect(initial.successfulPermit != nil)
        let snapshot = try await account.makeChainStateSnapshot()
        #expect(snapshot.history.map(\.transactionHash) == [AccountTestFixtures.makeHash(byte: 1)])
        #expect(snapshot.balance.uint64 == 0)
        await monitor.stop()
        for try await observation in stream {
            if case .event(.encounteredFailure(let failure)) = observation {
                Issue.record("Initial hydration published a failure: \(failure.message)")
            }
        }
    }

    @Test("Missing historical input detail has the same read cost as a complete deposit", arguments: [false, true])
    func repeatedDeposit(missingParent: Bool) async throws {
        let fixture = try await Fixture()
        let receiving = fixture.receiving.string
        let client = WalletFulcrumReadinessAddressClient()
        let (deposit, parent) = try fixture.makeDeposit()
        let raw = RawReads(fixture.fundingBytes.merging([deposit.hash: deposit.raw, parent.hash: parent.raw]) { original, _ in original })
        if missingParent { await raw.timeOut(fixture.fundingParent.hash) }
        let reader = OpalBase.Network.TransactionReader(raw)
        let monitor = fixture.makeMonitor(client, transactionReader: reader)
        let coins = [fixture.funding.coin(at: 0), deposit.coin(at: 0)]
        let history = [fixture.funding.history, deposit.history]
        let callbackSnapshots = WalletFulcrumReadinessProbe<OpalBase.Account.ChainStateSnapshot>()
        let stream = await monitor.makeObservationStream(autoStart: false)
        let collector = Task {
            for try await observation in stream {
                if case .event(.historyChanged(let changes)) = observation,
                   changes.inserted.contains(where: { $0.transactionHash == deposit.hash }) {
                    try await callbackSnapshots.append(fixture.account.makeChainStateSnapshot())
                }
            }
        }
        let depositGate = WalletFulcrumReadinessQueryGate<[OpalBase.Network.TransactionHistoryEntry]>()
        let markerGate = WalletFulcrumReadinessQueryGate<[OpalBase.Network.TransactionHistoryEntry]>()
        defer {
            depositGate.fail("deposit test cleanup")
            markerGate.fail("deposit test cleanup")
            collector.cancel()
        }
        await monitor.start()
        await client.setUnspentReplies([.value(coins), .value(coins)], for: receiving)
        await client.setHistoryReplies([.held(depositGate), .held(markerGate)], for: receiving)
        let initial = try await fixture.account.makeChainStateSnapshot()
        await client.sendUpdate(receiving, status: "deposit")
        _ = try await client.queries.wait("deposit is suspended between inventory and history reads") {
            WalletFulcrumReadinessAddressClient.Query.historyCount(receiving, in: $0) == 1
        }
        assertRetained(try await fixture.account.makeChainStateSnapshot(), initial: initial)
        depositGate.succeed(history)
        let snapshots = try await callbackSnapshots.wait("deposit history callback reads the committed coins") { !$0.isEmpty }
        let snapshot = try #require(snapshots.first)
        #expect(snapshot.balance.uint64 == 40_000)
        #expect(snapshot.addressBook.utxos.count == 2)
        #expect(Set(snapshot.history.map(\.transactionHash)) == [fixture.funding.hash, deposit.hash])
        #expect(snapshot.history.count == 2)
        #expect(!snapshot.isStale)
        #expect(snapshot.transactionsWithUnresolvedInputs.isEmpty)
        #expect(snapshot.history.first { $0.transactionHash == deposit.hash }?.tokenDelta
            .fungibleDeltasByCategory.values.first == 3)
        #expect(snapshot.addressBook.utxos.contains(where: { $0.value == 15_000 && $0.tokenAmount == 3 }))
        let ordinaryCoins = await fixture.account.addressBook.sortSpendableUTXOs(
            by: { $0.compareOrder(before: $1) }, tokenSelectionPolicy: .excludeTokenUTXOs
        )
        #expect(ordinaryCoins.map(\.value) == [25_000])

        var queries = await client.queries.snapshot()
        #expect(queries.filter { if case .history = $0 { true } else { false } }.count == 1)
        #expect(queries.filter { if case .unspent = $0 { true } else { false } }.count == 1)
        #expect(await raw.requests.count == 2)
        print("Deposit reads (missing historical parent: \(missingParent)): 1 history, 1 unspent, 2 raw")

        // The worker must drain the equal status before it can enter the ordered marker.
        await client.sendUpdate(receiving, status: "deposit")
        await client.sendUpdate(receiving, status: "marker")
        queries = try await client.queries.wait("distinct status reaches its held history read") {
            WalletFulcrumReadinessAddressClient.Query.historyCount(receiving, in: $0) >= 2
        }
        #expect(WalletFulcrumReadinessAddressClient.Query.unspentCount(receiving, in: queries) == 2)
        #expect(await raw.requests.count == 2)
        await client.sendUpdate(fixture.change.string, status: "unrelated")
        markerGate.succeed(history)
        _ = try await client.queries.wait("unrelated notification reaches its own script") {
            WalletFulcrumReadinessAddressClient.Query.historyCount(fixture.change.string, in: $0) == 1
        }
        await monitor.stop()
        _ = await collector.result
        #expect(await raw.requests.count == 2)

        await client.setUnspentReplies([.value(coins)], for: receiving)
        await client.setHistoryReplies([.value(history)], for: receiving)
        let beforeRefresh = Self.readCounts(await client.queries.snapshot())
        let result = try await fixture.account.refreshChainState(using: .init(client), transactionReader: reader)
        let refreshed = try await fixture.account.makeChainStateSnapshot()
        #expect(result.utxos.totalBalance.uint64 == 40_000)
        #expect(refreshed.history.count == 2)
        #expect(refreshed.addressBook.utxos.count == 2)
        #expect(refreshed.transactionsWithUnresolvedInputs == (missingParent ? [fixture.funding.hash] : []))
        #expect(await raw.requests.count == 6)
        let afterRefresh = Self.readCounts(await client.queries.snapshot())
        #expect(afterRefresh.history - beforeRefresh.history == 41)
        #expect(afterRefresh.unspent - beforeRefresh.unspent == 41)
        print("Explicit deposit reads (older parent timeout: \(missingParent)): 41 history, 41 unspent, 4 raw")
    }

    @Test("An unavailable required history retries once promptly and backs off on continued failure", arguments: [false, true])
    func requiredHistoryTimeoutRetriesDeposit(repeatedTimeout: Bool) async throws {
        typealias Monitor = OpalBase.Wallet.Fulcrum.Monitor
        let fixture = try await Fixture()
        let receiving = fixture.receiving.string
        let client = WalletFulcrumReadinessAddressClient()
        let (deposit, parent) = try fixture.makeDeposit()
        let raw = RawReads(fixture.fundingBytes.merging([deposit.hash: deposit.raw, parent.hash: parent.raw]) { original, _ in original })
        let retryDelay: Duration = repeatedTimeout ? .seconds(2) : .seconds(60)
        let monitor = fixture.makeMonitor(client, transactionReader: .init(raw), retryDelay: retryDelay)
        let observations = WalletFulcrumReadinessProbe<Monitor.Observation>()
        let stream = await monitor.makeObservationStream(autoStart: false)
        let collector = Task {
            for try await observation in stream { await observations.append(observation) }
        }
        let firstRead = WalletFulcrumReadinessQueryGate<[OpalBase.Network.TransactionHistoryEntry]>()
        let immediateRetry = WalletFulcrumReadinessQueryGate<[OpalBase.Network.TransactionHistoryEntry]>()
        let delayedRetry = WalletFulcrumReadinessQueryGate<[OpalBase.Network.TransactionHistoryEntry]>()
        let urlTimeout = URLError(.timedOut)
        let networkTimeout = OpalBase.Network.Error(reason: .timeout, message: "History timed out")
        defer {
            firstRead.fail(urlTimeout)
            immediateRetry.fail(networkTimeout)
            delayedRetry.fail(networkTimeout)
            collector.cancel()
        }

        await monitor.start()
        await client.setUnspentReplies([.value([fixture.funding.coin(at: 0)])], for: receiving)
        await client.setHistoryReplies([.value([fixture.funding.history])], for: receiving)
        for entry in await fixture.account.listTrackedEntries() {
            await client.sendUpdate(entry.address.string, status: "initial")
        }
        let initialEvents = try await observations.wait("initial account hydrated") {
            $0.contains { if case .state(.synchronized) = $0 { true } else { false } }
        }
        let initialQueries = await client.queries.snapshot()
        let initial = try await fixture.account.makeChainStateSnapshot()
        let beforeReceiving = WalletFulcrumReadinessAddressClient.Query.historyCount(receiving, in: initialQueries)
        let coins = [fixture.funding.coin(at: 0), deposit.coin(at: 0)]
        let history = [fixture.funding.history, deposit.history]
        let laterReplies: [WalletFulcrumReadinessAddressClient.Reply<[OpalBase.Network.TransactionHistoryEntry]>] =
            repeatedTimeout ? [.held(delayedRetry), .value(history)] : []
        await client.setUnspentReplies(Array(repeating: .value(coins), count: 2 + laterReplies.count), for: receiving)
        await client.setHistoryReplies([.held(firstRead), .held(immediateRetry)] + laterReplies, for: receiving)
        await client.sendUpdate(receiving, status: "deposit")
        _ = try await client.queries.wait("deposit history requested") {
            WalletFulcrumReadinessAddressClient.Query.historyCount(receiving, in: $0) == beforeReceiving + 1
        }
        assertRetained(try await fixture.account.makeChainStateSnapshot(), initial: initial)
        firstRead.fail(urlTimeout)
        _ = try await client.queries.wait("history retried without another notification") {
            WalletFulcrumReadinessAddressClient.Query.historyCount(receiving, in: $0) == beforeReceiving + 2
        }
        if repeatedTimeout {
            let failedAt = ContinuousClock.now
            immediateRetry.fail(networkTimeout)
            _ = try await client.queries.wait("continued failure retries after backoff") {
                WalletFulcrumReadinessAddressClient.Query.historyCount(receiving, in: $0) == beforeReceiving + 3
            }
            #expect(failedAt.duration(to: .now) >= retryDelay)
            await client.sendUpdate(fixture.change.string, status: "unrelated")
            let whilePending = try await observations.wait("unrelated hydration commits while deposit history is unavailable") {
                $0.dropFirst(initialEvents.count).contains {
                    if case .event(.utxosChanged(let changeSet)) = $0 { changeSet.address == fixture.change } else { false }
                }
            }
            assertRetained(try await fixture.account.makeChainStateSnapshot(), initial: initial)
            let states = whilePending.dropFirst(initialEvents.count).compactMap { observation -> Monitor.State? in
                if case .state(let state) = observation { state } else { nil }
            }
            if case .failed(let failure) = states.last { #expect(failure.address == fixture.receiving) }
            else { Issue.record("Unrelated hydration cleared the deposit failure") }
            #expect(!states.contains { if case .synchronized = $0 { true } else { false } })

            #expect(await raw.requests.isEmpty)
            await client.sendUpdate(receiving, status: "replacement")
            delayedRetry.fail(networkTimeout)
        } else {
            immediateRetry.succeed(history)
        }

        let recovered = try await observations.wait("affected attachment becomes ready") {
            $0.dropFirst(initialEvents.count).contains { if case .state(.synchronized) = $0 { true } else { false } }
        }
        let reads = Self.readCounts(Array(await client.queries.snapshot().dropFirst(initialQueries.count)))
        #expect(reads.history == (repeatedTimeout ? 5 : 2))
        #expect(reads.unspent == reads.history)
        let snapshot = try await fixture.account.makeChainStateSnapshot()
        #expect(!snapshot.isStale)
        #expect(snapshot.balance.uint64 == 40_000)
        #expect(snapshot.addressBook.utxos.map(\.value).sorted() == [15_000, 25_000])
        #expect(snapshot.history.count == 2)
        #expect(Set(snapshot.history.map(\.transactionHash)) == [fixture.funding.hash, deposit.hash])
        #expect(recovered.filter {
            if case .event(.historyChanged(let changeSet)) = $0 {
                changeSet.inserted.contains { $0.transactionHash == deposit.hash }
            } else { false }
        }.count == 1)
        await monitor.stop()
        try await collector.value
    }

    @Test("Required history failure, cancellation and supersession preserve the restored view")
    func requiredHistoryFailureAndRecovery() async throws {
        let fixture = try await Fixture()
        let receiving = fixture.receiving.string
        let client = WalletFulcrumReadinessAddressClient()
        let (deposit, parent) = try fixture.makeDeposit()
        let raw = RawReads(fixture.fundingBytes.merging([deposit.hash: deposit.raw, parent.hash: parent.raw]) { original, _ in original })
        let reader = OpalBase.Network.TransactionReader(raw)
        let monitor = fixture.makeMonitor(client, transactionReader: reader)
        let permit = await monitor.eventHub.makeMutationPermit()
        let initial = try await fixture.account.makeChainStateSnapshot()
        #expect(initial.balance.uint64 == 25_000)
        let coins = [fixture.funding.coin(at: 0), deposit.coin(at: 0)]
        let history = [fixture.funding.history, deposit.history]
        let sync = OpalBase.WalletBlockchainSyncInteractor(readOnlyAccount: fixture.account, publicChain: .init(
            addressReader: .init(client), transactionClient: .init(confirmations: TransactionConfirmationClientTestActor()),
            transactionReader: reader
        ))

        await client.setUnspentReplies([.value(coins), .value(coins)], for: receiving)
        await client.setHistoryReplies([.failure("required history"), .failure("required history")], for: receiving)
        let events = await monitor.makeObservationStream(autoStart: false)
        let failed = await OpalBase.Wallet.Fulcrum.Monitor.handleAddressUpdate(
            for: fixture.receiving, dependencies: monitor.dependencies, mutationPermit: permit
        )
        #expect(failed.successfulPermit == nil)
        #expect(failed.retry == .delayed)
        assertRetained(try await fixture.account.makeChainStateSnapshot(), initial: initial)

        _ = await OpalBase.Wallet.Fulcrum.Monitor.handleAddressUpdate(
            for: fixture.change, dependencies: monitor.dependencies, mutationPermit: permit
        )
        assertRetained(try await fixture.account.makeChainStateSnapshot(), initial: initial)
        let failureQueries = await client.queries.snapshot()
        print("Required failure and unrelated notification reads: " +
              "\(failureQueries.filter { if case .history = $0 { true } else { false } }.count) history, " +
              "\(failureQueries.filter { if case .unspent = $0 { true } else { false } }.count) unspent, " +
              "\(await raw.requests.count) raw")

        let generation = OpalBase.Network.ChainRefreshGeneration()
        for cancel in [false, true] {
            let historyGate = WalletFulcrumReadinessQueryGate<[OpalBase.Network.TransactionHistoryEntry]>()
            await client.setUnspentReplies([.value([])], for: receiving)
            await client.setHistoryReplies([.held(historyGate)], for: receiving)
            let currentPermit = generation.makePermit()
            let priorReads = WalletFulcrumReadinessAddressClient.Query.historyCount(receiving, in: await client.queries.snapshot())
            let task = Task {
                try await fixture.account.refreshMonitoringAddressChainState(
                    for: fixture.receiving, using: .init(client), includeUnconfirmed: true, transactionReader: reader,
                    mutationPermit: currentPermit, didRefreshHistory: { _ in Issue.record("Obsolete history callback") },
                    didRefreshUTXOs: { _ in Issue.record("Obsolete inventory callback") }
                )
            }
            defer {
                historyGate.fail("cancelled reconciliation test cleanup")
                task.cancel()
            }
            _ = try await client.queries.wait("reconciliation is suspended between required reads") {
                WalletFulcrumReadinessAddressClient.Query.historyCount(receiving, in: $0) > priorReads
            }
            assertRetained(try await fixture.account.makeChainStateSnapshot(), initial: initial)
            if cancel { task.cancel() } else { generation.invalidate() }
            historyGate.succeed(history)
            await #expect(throws: CancellationError.self) { try await task.value }
            let afterCancellation = try await fixture.account.makeChainStateSnapshot()
            assertRetained(afterCancellation, initial: initial)
            #expect(afterCancellation.disputedOutpoints.isEmpty)
        }

        // A newer history with older inventory is also incomplete evidence.
        let priorReads = Self.readCounts(await client.queries.snapshot())
        let priorRaw = await raw.requests.count
        let olderCoins = [fixture.funding.coin(at: 0)]
        await client.setUnspentReplies([.value(olderCoins), .value(olderCoins)], for: receiving)
        await client.setHistoryReplies([.value(history), .value(history)], for: receiving)
        let skewed = await OpalBase.Wallet.Fulcrum.Monitor.handleAddressUpdate(
            for: fixture.receiving, dependencies: monitor.dependencies, mutationPermit: permit
        )
        #expect(skewed.successfulPermit == nil)
        assertRetained(try await fixture.account.makeChainStateSnapshot(), initial: initial)
        let skewReads = Self.readCounts(await client.queries.snapshot())
        print("Skewed inventory reads: \(skewReads.history - priorReads.history) history, " +
              "\(skewReads.unspent - priorReads.unspent) unspent, \(await raw.requests.count - priorRaw) raw")

        await client.setUnspentReplies([.value(coins)], for: receiving)
        await client.setHistoryReplies([.value(history)], for: receiving)
        await raw.corrupt(fixture.fundingParent.hash)
        await #expect(throws: OpalBase.Account.Error.self) { try await sync.refreshChainState() }
        assertRetained(try await fixture.account.makeChainStateSnapshot(), initial: initial)
        await raw.clearCorruption()
        await client.setUnspentReplies([.value(coins)], for: receiving)
        await client.setHistoryReplies([.value(history)], for: receiving)
        let recovered = try await sync.refreshChainState()
        #expect(recovered.utxos.totalBalance.uint64 == 40_000)
        #expect(recovered.history.inserted.map(\.transactionHash) == [deposit.hash])
        let snapshot = try await fixture.account.makeChainStateSnapshot()
        #expect(!snapshot.isStale)
        #expect(snapshot.history.count == 2)
        #expect(snapshot.addressBook.utxos.count == 2)
        #expect(snapshot.history.first { $0.transactionHash == fixture.funding.hash }?.confirmationMetadata.height
            == initial.history.first?.confirmationMetadata.height)

        let unavailable = OpalBase.Network.TransactionClient(
            broadcastTransaction: { _ in throw URLError(.unsupportedURL) },
            fetchConfirmations: { _ in throw URLError(.timedOut) },
            fetchConfirmationStatus: { _ in throw URLError(.timedOut) }
        )
        await #expect(throws: OpalBase.Account.Error.self) {
            try await fixture.account.updateTransactionConfirmations(using: unavailable, for: [fixture.funding.hash])
        }
        let afterLookupFailure = try await fixture.account.makeChainStateSnapshot()
        #expect(afterLookupFailure.history == snapshot.history)

        await monitor.stop()
        var sawFailure = false
        for try await observation in events {
            switch observation {
            case .event(.encounteredFailure): sawFailure = true
            case .event(.performedFullRefresh), .event(.historyChanged):
                Issue.record("Failed monitoring refresh published partial activity")
            default: break
            }
        }
        #expect(sawFailure)
    }

    private static func readCounts(_ queries: [WalletFulcrumReadinessAddressClient.Query]) -> (history: Int, unspent: Int) {
        (queries.count { if case .history = $0 { true } else { false } },
         queries.count { if case .unspent = $0 { true } else { false } })
    }

    @Test("Incomplete reconciliation narrows spend selection without changing accepted accounting",
          arguments: [false, true])
    func disputedOutputAfterIncompleteRefresh(fullRefresh: Bool) async throws {
        let fixture = try await Fixture(siblingValue: 15_000)
        let account = fixture.account
        let receiving = fixture.receiving.string
        let retainedCoin = fixture.funding.coin(at: 0)
        let disputedCoin = fixture.funding.coin(at: 1)
        let coins = [retainedCoin, disputedCoin]
        let history = [fixture.funding.history]
        let client = WalletFulcrumReadinessAddressClient()
        let spend = try Payment(inputs: [.init(previousTransactionHash: fixture.funding.hash,
                                               previousTransactionOutputIndex: 1, unlockingScript: Data())],
                                outputs: [.init(value: 14_500, lockingScript: Data([0x51]))])
        let raw = RawReads(fixture.fundingBytes.merging([spend.hash: spend.raw]) { original, _ in original })
        let reader = OpalBase.Network.TransactionReader(raw)
        let monitor = fixture.makeMonitor(client, transactionReader: reader)
        let permit = await monitor.eventHub.makeMutationPermit()
        let authoring = OpalBase.WalletTransactionAuthoringInteractor(privateAccount: account)
        let largerPayment = OpalBase.Account.Payment(recipients: [.init(address: fixture.change, amount: try .init(30_000))])
        let smallerPayment = OpalBase.Account.Payment(recipients: [.init(address: fixture.change, amount: try .init(20_000))])

        let accepted = try await account.makeChainStateSnapshot()
        try #require(accepted.balance.uint64 == 40_000)
        try #require(accepted.history.map(\.transactionHash) == [fixture.funding.hash])

        // A failed list is distinct from a successful empty list. A later partial relist cannot lift a hold.
        let attempts: [(WalletFulcrumReadinessAddressClient.Reply<[OpalBase.Transaction.Output.Unspent]>, Bool)] = [
            (.value(coins), false), (.failure("required unspent"), false),
            (.value([retainedCoin]), true), (.value(coins), true), (.failure("required unspent"), true),
        ]
        for (unspentReply, excludesDisputedCoin) in attempts {
            let timeout = WalletFulcrumReadinessQueryGate<[OpalBase.Network.TransactionHistoryEntry]>()
            timeout.fail(URLError(.timedOut))
            await client.setUnspentReplies([unspentReply, unspentReply], for: receiving)
            await client.setHistoryReplies([.held(timeout)], for: receiving)
            if fullRefresh {
                await #expect(throws: (any Swift.Error).self) {
                    try await account.refreshChainState(using: .init(client), transactionReader: reader)
                }
            } else {
                let result = await OpalBase.Wallet.Fulcrum.Monitor.handleAddressUpdate(
                    for: fixture.receiving, dependencies: monitor.dependencies, mutationPermit: permit
                )
                #expect(result.successfulPermit == nil)
            }
            let snapshot = try await account.makeChainStateSnapshot()
            #expect(snapshot.isStale)
            #expect(snapshot.balance == accepted.balance)
            #expect(snapshot.history == accepted.history)
            #expect(Set(snapshot.addressBook.utxos) == Set(accepted.addressBook.utxos))
            #expect(snapshot.disputedOutpoints == (excludesDisputedCoin ? [.init(disputedCoin)] : []))

            if excludesDisputedCoin {
                await #expect(throws: OpalBase.Account.Error.self) {
                    let plan = try await authoring.prepareSpendForExternalReview(largerPayment)
                    try await plan.cancelReservation()
                }
                let plan = try await authoring.prepareSpendForExternalReview(smallerPayment)
                #expect(plan.inputs.map(OpalBase.Transaction.Outpoint.init) == [.init(retainedCoin)])
                try await plan.cancelReservation()
            } else {
                let plan = try await authoring.prepareSpendForExternalReview(largerPayment)
                #expect(Set(plan.inputs.map(OpalBase.Transaction.Outpoint.init)) == Set(coins.map(OpalBase.Transaction.Outpoint.init)))
                try await plan.cancelReservation()
            }
        }

        let unrelated = await OpalBase.Wallet.Fulcrum.Monitor.handleAddressUpdate(
            for: fixture.change, dependencies: monitor.dependencies, mutationPermit: permit
        )
        #expect(unrelated.successfulPermit != nil)
        #expect(try await account.makeChainStateSnapshot().disputedOutpoints == [.init(disputedCoin)])

        await client.setUnspentReplies([.value(fullRefresh ? [retainedCoin] : coins)], for: receiving)
        await client.setHistoryReplies([.value(fullRefresh ? history + [spend.history] : history)], for: receiving)
        _ = try await account.refreshChainState(using: .init(client), transactionReader: reader)
        let recovered = try await account.makeChainStateSnapshot()
        #expect(recovered.disputedOutpoints.isEmpty)
        #expect(!recovered.isStale)
        #expect(recovered.balance.uint64 == (fullRefresh ? 25_000 : 40_000))
        #expect(recovered.history.contains { $0.transactionHash == spend.hash } == fullRefresh)
        let restored = try await authoring.prepareSpendForExternalReview(fullRefresh ? smallerPayment : largerPayment)
        let expected = fullRefresh ? [retainedCoin] : coins
        #expect(Set(restored.inputs.map(OpalBase.Transaction.Outpoint.init)) == Set(expected.map(OpalBase.Transaction.Outpoint.init)))
        try await restored.cancelReservation()
        await monitor.stop()
    }

    private func assertRetained(_ snapshot: OpalBase.Account.ChainStateSnapshot,
                                initial: OpalBase.Account.ChainStateSnapshot) {
        #expect(snapshot.isStale)
        #expect(snapshot.balance == initial.balance)
        #expect(snapshot.history == initial.history)
        #expect(snapshot.addressBook.utxos.map(\.value) == [25_000])
    }
}

private struct Fixture {
    let account: OpalBase.Account
    let receiving: OpalBase.Address
    let change: OpalBase.Address
    let funding: Payment
    let fundingParent: Payment

    var fundingBytes: [OpalBase.Transaction.Hash: Data] { [funding.hash: funding.raw, fundingParent.hash: fundingParent.raw] }

    init(siblingValue: UInt64? = nil) async throws {
        let original = try await AccountReadOnlyRuntimeValidator.makeReadOnlyAccount(from: AccountTestFixtures.makeAccount())
        receiving = try await original.selectNextDerivedAddress(for: .receiving).address
        change = try await original.selectNextDerivedAddress(for: .change).address
        fundingParent = try Payment(outputs: [.init(value: 25_300 + (siblingValue ?? 0), lockingScript: Data([0x51]))])
        let script = receiving.lockingScript.data
        var outputs = [OpalBase.Transaction.Output(value: 25_000, lockingScript: script)]
        if let siblingValue {
            outputs.append(.init(value: siblingValue, lockingScript: script))
        }
        let funding = try Payment(inputs: [.init(previousTransactionHash: fundingParent.hash,
                                                 previousTransactionOutputIndex: 0, unlockingScript: Data())],
                                  outputs: outputs)
        self.funding = funding
        let client = WalletAddressReaderTestActor(
            unspentByAddress: [receiving.string: outputs.indices.map { funding.coin(at: $0) }],
            historyByAddress: [receiving.string: [funding.history]]
        )
        _ = try await original.refreshUTXOSet(using: .init(client))
        let raw = RawReads([funding.hash: funding.raw, fundingParent.hash: fundingParent.raw])
        _ = try await original.refreshTransactionHistory(using: .init(client), transactionReader: .init(raw))
        account = try await AccountReadOnlyRuntimeValidator.makeReadOnlyAccount(from: original)
    }

    func makeSpend() throws -> Payment {
        try Payment(
            inputs: [.init(previousTransactionHash: funding.hash,
                           previousTransactionOutputIndex: 0, unlockingScript: Data())],
            outputs: [.init(value: 15_000, lockingScript: Data([0x51])),
                      .init(value: 9_800, lockingScript: change.lockingScript.data)]
        )
    }

    func makeDeposit() throws -> (deposit: Payment, parent: Payment) {
        let parent = try Payment(outputs: [.init(value: 15_300, lockingScript: Data([0x51]))])
        let category = try OpalBase.CashTokens.CategoryID(transactionOrderData: parent.hash.naturalOrder)
        let token = OpalBase.CashTokens.TokenData(category: category, amount: 3, nft: nil)
        let deposit = try Payment(inputs: [.init(previousTransactionHash: parent.hash,
                                                   previousTransactionOutputIndex: 0, unlockingScript: Data())],
                                  outputs: [.init(value: 15_000, lockingScript: receiving.lockingScript.data, tokenData: token)])
        return (deposit, parent)
    }

    func makeMonitor(_ client: any OpalBase.Network.AddressReadable, transactionReader: OpalBase.Network.TransactionReader,
                     retryDelay: Duration = .seconds(2))
        -> OpalBase.Wallet.Fulcrum.Monitor {
        .init(account: account, addressReader: .init(client),
              blockHeaderReader: .init(WalletFulcrumReadinessHeaderClient()),
              transactionClient: .init(confirmations: TransactionConfirmationClientTestActor()),
              transactionReader: transactionReader, retryDelay: retryDelay, monitorsBlockHeaders: false)
    }
}

private struct Payment {
    let transaction: OpalBase.Transaction
    let raw: Data
    let hash: OpalBase.Transaction.Hash

    init(inputs: [OpalBase.Transaction.Input] = [.init(
        previousTransactionHash: AccountTestFixtures.makeHash(byte: 0),
        previousTransactionOutputIndex: .max, unlockingScript: Data([0x01, 0x02])
    )], outputs: [OpalBase.Transaction.Output]) throws {
        transaction = .init(version: 2, inputs: inputs, outputs: outputs, lockTime: 0)
        raw = try transaction.encode()
        hash = .init(naturalOrder: OpalCryptoAdapter.hash256(raw))
    }

    var history: OpalBase.Network.TransactionHistoryEntry {
        .init(transactionIdentifier: hash.reverseOrder.hexadecimalString, blockHeight: 10, fee: nil)
    }

    func coin(at index: Int) -> OpalBase.Transaction.Output.Unspent {
        let output = transaction.outputs[index]
        return .init(value: output.value, lockingScript: output.lockingScript, tokenData: output.tokenData,
                     previousTransactionHash: hash, previousTransactionOutputIndex: UInt32(index))
    }
}


private actor RawReads: OpalBase.Network.TransactionReadableClient {
    private let bytes: [OpalBase.Transaction.Hash: Data]
    private(set) var requests: [OpalBase.Transaction.Hash] = []

    init(_ bytes: [OpalBase.Transaction.Hash: Data]) { self.bytes = bytes }

    private var timedOut: Set<OpalBase.Transaction.Hash> = []
    private var corruptHash: OpalBase.Transaction.Hash?
    func timeOut(_ hash: OpalBase.Transaction.Hash) { timedOut.insert(hash) }
    func corrupt(_ hash: OpalBase.Transaction.Hash) { corruptHash = hash }
    func clearCorruption() { corruptHash = nil }

    func fetchRawTransaction(for hash: OpalBase.Transaction.Hash) async throws -> Data {
        requests.append(hash)
        if timedOut.contains(hash) { throw URLError(.timedOut) }
        if corruptHash == hash { return Data([0]) }
        guard let raw = bytes[hash] else { throw OpalBase.Transaction.Error.transactionNotFound }
        return raw
    }
}
