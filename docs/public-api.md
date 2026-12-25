# Public API Guide

Opal Base exposes a workflow-shaped API under the `OpalBase.*` namespace. Builder-facing integrations should start from the public facades in `Sources/OpalBase/Public` and only drop lower when custom storage, networking, transaction handling, or protocol research requires it.

## Unreleased Source Migration

Select the `OpalBase` library product and use `import OpalBase`. If your target used `OpalBaseCore`, update the product dependency, imports, and any module-qualified names, then rebuild. The module change affects binary compatibility.

The macOS CashFusion account, session, and interactor APIs and the Mosaic wallet-host SPI have been removed. Remove calls, imports, and diagnostics references for those integrations when adopting this version.

The construction-bound secret-persistence cleanup is a source-breaking change intended for the next explicitly breaking pre-1.0 release; it is not a patch-release compatibility change. Replace defaulted `Storage` construction with an explicit `ValueClient`, `Security`, and `secretPersistencePolicy`. Replace defaulted `Security` construction with `makePlaintextOnly()` only for an intentional plaintext provider, or provide concrete encrypt/decrypt closures. Bind `WalletSecurityProfile.secretPersistencePolicy` when constructing the storage or custom `StoredMnemonicPersistence` root, then call save methods without policy, profile, or fallback overrides. A custom `StoredMnemonicPersistence` save closure receives that already-bound policy so the backend can implement the selected provider or legacy-fallback behavior.

## How To Read The API

- Prefer facade names over internal domain types when wiring app features.
- Treat initializer labels as trust-boundary signals: `privateAccount` means the facade can reserve or move wallet-owned value.
- Use descriptor-backed surfaces for public-chain sync whenever mnemonic/private account authority is not required.
- Use [Recipes](recipes.md) for task-shaped examples and [Trust Boundaries](trust-boundaries.md) for security posture.

## Durable ordinary BCH contracts

`SpendPlan.review(network:)` freezes an unsigned Schnorr template; `finalize(network:)` signs those exact reviewed outputs once. `claimAndHandoff(_:using:admission:)` combines exact live reservation claim and synchronous transport ownership under caller middleware, while `TransactionRelayAttempt.value()` preserves accepted relay independently of cleanup failure. After affirmative public reconciliation, `completeClaimedReservationAfterReconciliation()` ends the exact claimed invocation and releases local ownership without deleting refreshed UTXOs; the caller retains its durable gate until disposal succeeds.

`Account.refreshConfirmedAddressFrontier`, `boundedReceivingAddress(at:frontier:)`, and `prepareBoundedSpend` provide the fixed twenty-entry receive window and frontier-compatible change candidate. Applications own durable issuance, request identity, policy, continuity, spending restrictions and retained-byte recovery. See [Durable BCH integration](durable-bch.md) for the complete contract and its provider/reorganization limits.

### Verify a competing spend

Call `OpalBase.Transaction.CompetingSpend.verify(originalTransactionHash:expectedView:evidence:)` with the original transaction ID and a `View` scoped to its nonempty set of exact selected `Transaction.Outpoint` values. Build the expected view from the caller's accepted observation and payment scope. It binds the network, authenticated source ID, observation ID, tip height and hash, observation time, and selected outpoints. Supply the source-bound `Evidence` with the candidate ID and bytes, block header, Merkle proof, and the source's independently reported active block height and hash as of that tip. Tip and block hashes, any optional `MerkleProof.blockHash`, and Merkle siblings use natural-order digest bytes. Convert displayed hash hex at the transport boundary.

The caller selects and authenticates one trusted full-node-backed source and checks the observation for freshness, completeness and consistency. The source selects the active chain and attests that the named block belongs to that observation. The verifier checks the header hash, proof height, branch shape, position and root against the supplied block identity. Consensus and chain selection remain with the source.

A returned fact carries both transaction IDs, all matching outpoints, the block and the accepted view, plus the decoded outputs in transaction order. A different transaction may pay the same destination. A valid original transaction or valid candidate with no shared inputs returns `nil`. Invalid evidence throws a validation or codec error. Both a fact and `nil` describe only this candidate and give no proof of absence. Revalidate the observation before relying on a fact, including the tip hash to detect a same-height replacement.

## Wallet And Account Facades

### `WalletManagementInteractor`

Broad wallet management around an existing `OpalBase.Wallet`. Use it for account creation, account lookup, account count, and wallet snapshot composition when the caller already has wallet authority.

Typical tasks: create the first account, fetch an account by unhardened index, and prepare a wallet for app-owned storage.

### `WalletAccountPublicDescriptor`

Public account handoff for sync and receive lanes. It contains a serialized account extended public key, derivation metadata, and an account snapshot, and can create a read-only `OpalBase.Account`.

Typical tasks: run public-chain sync without mnemonic, Keychain, Secure Enclave, or root private account authority.

### `WalletReceiveAddressInteractor`

Receive-address lane for derivation, reservation, and address cache validity. `reserveNextReceivingDerivedAddress()` is the receive-flow method; `selectNextDerivedAddress(for:)` is inspection-only.

Typical tasks: reserve a CashAddr receive address before showing it to a payer, list derived receiving/change addresses, and persist the resulting account snapshot.

## Public-Chain And Network Facades

### `WalletTransportInteractor`

Public transport lane for chain readers, broadcast clients, and public streams. It can wrap `WalletPublicChainOperations` directly or derive them from `OpalBase.Network.Fulcrum.Client`.

Typical tasks: connect to Fulcrum, subscribe to an address, subscribe to tip updates, and provide readers to sync or broadcast lanes.

### `WalletPublicChainOperations`

Small dependency container for public-chain operations: address reader, transaction client, optional transaction reader, and optional block header reader.

Typical tasks: inject test doubles, custom Fulcrum adapters, or app-specific public-chain clients into sync and broadcast features.

### `WalletBlockchainSyncInteractor`

Descriptor-backed public-chain sync lane for balances, transaction history, UTXOs, and confirmation freshness.

Call `refreshChainState()` to refresh receiving and change history and token-aware UTXOs together, including the derived address gap. The account-level equivalent accepts an address reader and an optional raw transaction reader. With a transaction reader, reconciliation derives script relationships from decoded transactions and checks new inventory against transaction outputs and spends. With only an address reader, verification is limited to cross-checking address-indexed histories, inventory and previously accepted output payloads. An additional outpoint of a known transaction requires transaction bytes, and the refresh retains the existing state until it can verify that output. Treat input ownership and input-derived amounts as unresolved until supporting transaction data is available. The balance, history, UTXO and confirmation methods remain available for independent reads and updates.

### `Wallet.Fulcrum.Monitor` readiness

Use the additive `makeObservationStream(autoStart:)` API when a caller needs both data events and current account readiness. It immediately yields a state and then ordered `.event` and `.state` observations. `.synchronized` requires the current tracked address scope to have active subscriptions and completed hydration; `.synchronizing` covers pending work or a disconnected transport, and `.failed` carries a current monitoring failure. A later successful update or fallback for the same address clears that address's failure. When a required history request reports a transport, network, server, or timeout failure on an open stream, the address worker reports the failure and makes one immediate retry of the affected reconciliation. Further automatic attempts wait for `retryDelay`. The worker also waits that long to retry when primary hydration and fallback both fail. These retries need no new notification, and a newer status replaces the pending retry. Healthy addresses have no retry timer. Actual input termination closes the address attachment immediately, so queued or held retries cannot publish address data or readiness after that attachment ends. Existing `Event` streams remain available, and `.addressTracked` reports registration. A transport `.connected` event can arrive before subscription restoration and hydration finish, so it does not establish account readiness. For connection-aware readiness, pass `Client.makeConnectionRecoveryStream()` as `connectionRecoveryStates`; this carries producer generations and phase sequences rather than raw transport states. Data or phases can establish a newer generation, older generations are ignored, and a delayed phase in the same generation cannot discard completed hydration.

Manual refreshes and live monitoring share one refresh owner per address book. A notification starts reconciliation of the triggering address and any tracked scripts implicated by the changed transactions. Up to four addresses can hydrate concurrently per account. A batch that overlaps a newer account change must reconcile again against that change before publishing. Full refresh remains exclusive to the account, with bounded parallel reads within a batch. Both history and UTXOs commit before the first data event. A required read or validation failure retains the prior state. Cancelled work and responses from a superseded connection or subscription cannot commit or publish readiness. A custom `Account.refreshBalances` loader must complete its address reads before starting another account refresh.

Use `Account.makeChainStateSnapshot()` to read history, inventory and the value of the included UTXOs in one address-book actor turn. `isStale` identifies pending or failed reconciliation. Account-wide hydration and connectivity are reported through the monitor's observation stream. `transactionsWithUnresolvedInputs` identifies records whose latest reconciliation lacked a transaction reader or some required previous outputs. Treat direction, input amounts and token deltas that depend on those outputs as unresolved. Retain prior reliable details if available, and reconcile durable rows by transaction hash, including removals.

An incomplete reconciliation can report `disputedOutpoints` when a valid unspent reply omits previously accepted outputs. The snapshot retains their last accepted accounting, and spend selection excludes those exact outpoints until complete reconciliation covers their addresses. An accepted output that remains disputed keeps `isStale` true. A dispute alone gives no basis for marking an output spent. Consumers that select their own inputs should subtract `disputedOutpoints` from their candidates and persist those exclusions with their projection. On restart, keep the persisted exclusions until complete reconciliation covers the corresponding addresses. The codable account snapshot carries accepted accounting, and a newly restored account starts with an empty set of live disputes.

The existing defaults remain: `monitorsBlockHeaders: true` enables tip-driven confirmation refreshes, while `Network.Fulcrum.AddressReader` defaults `forwardsUnchangedSubscriptionStatuses` to `false` for value deduplication. Callers using restored snapshots to establish freshness should explicitly forward unchanged statuses, including null statuses, and supply the recovery stream. That reader uses SwiftFulcrum's observed subscription API to retain producer generation stamps through the adapter. The monitor skips equal statuses only after successful primary hydration in the same generation and live attachment; reconnects, reattachments, and failed primary hydration still require current reads. Stamps describe producer publication generation, not the physical socket origin of an untagged message buffered by transport. Address statuses trigger current UTXO/history requests, whose recovery gate supplies current chain data. Successful SwiftFulcrum restoration publishes the current snapshot through the existing update type before subsequent notifications; the monitor completes address hydration before reporting it synchronized.

### `WalletBroadcastInteractor`

Broadcast lane for transaction relay and targeted post-broadcast confirmation reconciliation. It owns a transaction client and does not need mnemonic authority.

Typical tasks: broadcast a prepared transaction, fetch confirmation status for a transaction hash, and reconcile confirmations for transaction hashes named by the caller.

## Secret, Snapshot, And Security Facades

### `WalletSecretAccessInteractor`

Secret-loading and wipe lane for mnemonic, Keychain, Secure Enclave, migration, and recovery flows. Its storage or custom mnemonic-persistence root binds one immutable secret-persistence policy; save calls cannot silently select a different fallback.

Typical tasks: construct storage with an explicit backend, security provider, and `WalletSecurityProfile.secretPersistencePolicy`; save wallet secrets and snapshot; restore wallet secrets and snapshot; and wipe wallet secrets and snapshots. `OpalBase.Storage.makeSecureEnclaveBacked` binds `.requireSecureEnclave`; `.legacyFallbackToPlaintext` remains an explicitly selected migration policy, never a default.

### `WalletSnapshotInteractor`

Snapshot-only storage/import-export lane. This surface moves `OpalBase.Wallet.Snapshot` values and must not retain transport clients, raw transactions, or secrets.

Typical tasks: save/load/delete wallet snapshots by generation and save/load/delete the committed generation marker.

### `WalletSecurityProfile`

Security posture contract for secret persistence, network posture, and signing review boundaries. `offlineSavingsSigner` requires Secure Enclave-backed secret persistence, `networkAccess: .offline` with no public-chain sync or relay, and external signing review.

Typical tasks: make offline signer posture explicit, fail closed on weaker secret persistence, and prevent broadcast from profiles that do not allow network relay.

## Money Movement Facades

### `WalletTransactionAuthoringInteractor`

User-triggered money-movement lane. Its initializer label is `privateAccount` because the facade can reserve wallet-owned inputs, reserve change addresses, and prepare signing-capable transaction plans.

Typical tasks: prepare BCH spends, prepare external-review unsigned BCH spends, prepare token spends, prepare token genesis, prepare token mint, and prepare token commitment mutation.

### BCH spend fee estimate

Use the current `Account.Payment` and the account's filtered `[Account.Snapshot.AddressBook.UTXO]` to price a payment while it is being edited.

```swift
let fee = try OpalBase.Account.estimateSpendFee(payment, spendableUTXOs: spendableUTXOs)
let feeInSatoshis = fee?.uint64
```

Provide only the account's spendable candidates, omitting reserved, claimed, and disputed outputs. A full account snapshot can include those outputs. The estimate excludes token-bearing UTXOs, uses the payment's selection strategy and fee settings, and includes any permitted dust donation. A `nil` result means the supplied candidates cannot fund the payment under those rules, including when there is too little for the fee or viable change. Invalid or unsupported payments and snapshots throw. Pass the same `feePolicy` you use for preparation and use a side-effect-free callback if the policy has a custom estimator.

The estimate uses the supplied candidates and standard wallet P2PKH change and Schnorr sizing. Changes in live UTXO availability or fee recommendations can affect the result. Estimate calculation requires no account instance or network access. Use `prepareSpend` and `review(network:)` for the fee and change to approve.

### Two-account CashToken transfers

When a token-owning account and a BCH funding account differ, prepare through their common `OpalBase.Wallet` so both indices are resolved within one wallet:

```swift
let plan = try await wallet.prepareTokenSpend(
    forAccountAt: tokenAccountIndex,
    payingFeesFromAccountAt: bchAccountIndex,
    transfer: transfer
)
let review = try plan.buildReview()
// Present the exact token inputs, BCH inputs, recipients, token change,
// token-owner BCH change, payer BCH change, and fee before confirmation.
```

The token account supplies token inputs and receives token change plus any BCH residue carried by its spent token outputs. The BCH account supplies at least one BCH-only input, covers BCH required beyond the token-input value (including recipient BCH and the network fee), and receives its own BCH change. A subdust token-owner residue is retained in a token change output or raised to a dust-safe BCH change output with payer funding. A plan reserves both owners' inputs and change entries, combines only the keys for those selected inputs, and signs one transaction. `plan.tokenAccountIndex`, `plan.bchFundingAccountIndex`, `plan.tokenInputs`, `plan.bchInputs`, `plan.tokenChangeOutputs`, `plan.tokenOwnerBCHChangeOutput`, `plan.bchChangeOutput`, and `review` expose the exact owners and values needed for account-aware review and aftermath. `review.tokenOwnerBCHChange` and `review.bchChange` identify the separate changes after transaction construction, including a full-token send with no token change output. The same index selects the existing one-account path with one reservation. An unknown account index fails before reserving inputs; the wallet method cannot select an account from another wallet.

Call `cancelReservation()` if review is abandoned before submission. `broadcastReviewedTransactionWithOutcome(review.transaction, via: client)` checks both live reservations and the selected inputs and planned outputs, then submits the exact transaction displayed in review. It returns an accepted hash even if local reservation completion fails, with the failure in `reservationCompletionError`; reconcile and refresh both owners instead of preparing a new transfer. A network error during relay has an uncertain outcome until the caller reconciles the reviewed transaction hash. An app-owned relay can call `requireActiveReservations()` before submission and retain the reviewed transaction across that uncertainty. The plan's `buildAndBroadcastWithOutcome()` also returns an accepted hash and cleanup outcome, but builds a transaction at call time; the legacy `buildAndBroadcast()` tuple still throws on local completion failure. For new-category genesis, `prepareTokenGenesis` already accepts token-aware recipient addresses separate from the genesis input owner, so a BCH account can pay and send the minted output to a dedicated token account without a second genesis planner.

For an exact reviewed genesis submission, call `TokenGenesisPlan.requireActiveReservation()` immediately before persisting the app's durable submission-started marker. It throws `Account.Error.transactionBuildFailed(Address.Book.Error.spendReservationNotFound)` if the reservation expired or was released, allowing the review to fail before the app marks relay as attempted.

`Account.TokenGenesis` requires the combined fungible amount across every recipient and `reservedSupplyToSelf` to be at most `9223372036854775807`. Its initializer rejects a larger or overflowing aggregate with `Account.Error.paymentExceedsMaximumAmount`, before selecting or reserving inputs.

### `WalletUnsignedSpendPlan`

Reserved spend plan for external transaction review and signing without retained private-key material. It carries a `WalletUnsignedTransactionEnvelope`, selected UTXO/change reservation lifecycle, and completion/cancellation methods.

Typical tasks: hand an unsigned Bitcoin Cash transaction to an external signing flow, complete reservation after a structurally matching signed transaction returns, or cancel the reservation when review is abandoned.

### `WalletUnsignedTransactionEnvelope`

External signing boundary scaffold. It carries an unsigned Bitcoin Cash transaction, transaction outputs being spent, and requested signature format.

Typical tasks: pass review material to an app-owned QR, file, hardware-device, or offline UI flow without exposing account internals.

## Token, Claimable, And Diagnostics Facades

### `WalletAssetInteractor`

Asset lane for token holdings and token metadata. Read-oriented inventory/metadata operations can use `account`; mint authoring remains explicit through the `privateAccount` initializer.

Typical tasks: load token inventory, fetch/upsert token metadata through a metadata wallet, make a token metadata snapshot, and prepare token minting when private account authority is intentionally provided.

### `ClaimableInteractor`

Claimable contract lane for drafts, funding outputs, envelopes, status resolution, claim/refund transaction building, and recovery material without turning Claimable into a wallet/account backdoor.

Typical tasks: create and decode claimable envelopes, resolve local/network claimability, build claim/refund transactions, and handle share/recovery material.

### `WalletObservabilityInteractor`

Observability lane for redacted `OpalDiagnostics` records only.

Typical tasks: read recent diagnostics records filtered by category, level, trace ID, event, or date range.

## Cash Code Candidate API

`OpalBase.ReusablePaymentAddress` implements the Opal-owned Cash Code v1 compressed-P2PKH candidate profile as an unreleased reference implementation. Production-readiness gates remain open, and the profile is not presented as an ecosystem standard. See [Cash Code v1 Readiness](cash-code-readiness.md).

- Construct a profile with `init(cashCodeV1For:scanPublicKey:spendPublicKey:)` and use `Codec.parse(_:network:)` plus `Codec.encode(_:)` for strict network-bound identifier handling. Legacy Electron Cash `paycode:` values remain read-only migration data and cannot be encoded, sent to, or matched as Cash Code v1.
- Use `Network.ReusablePaymentAddressReader` as the transport-neutral confirmed/mempool candidate boundary. `init(_:)` adapts `Network.Fulcrum.ReusablePaymentAddressReader`; `ReusablePaymentAddress.Transport` keeps that reader separate from `Network.TransactionReader`.
- Obtain registration-scoped durable state with `await storage.makeReusablePaymentAddressStatePersistence(identifier:)`, then construct `CashCodeInteractor(transport:persistence:)`.
- Open the authorized lifecycle with `openRestoration(for:keyOrigin:restoreStartHeight:scanSigningKey:spendSigningKey:)`. Existing durable state must exactly match the profile, network, public keys, key origin, and restore start.
- Call `restoreConfirmed(upToHeightExclusive:windowSize:)` for bounded half-open confirmed windows, `refreshMempool()` for a full verified unconfirmed snapshot replacement, and `applyReorganization(eventIdentifier:firstAffectedHeight:)` before deterministic confirmed replay after trusted chain-event intake.
- Inspect `stateSnapshot` for public-only confirmed and mempool matched-output records. State retains the original BCH value and complete CashToken data plus public derivation context; it never stores `Match`, receiving signing capabilities, raw transactions, filter prefixes, complete Cash Codes, or shared material.
- Call `confirmUnspentOutput(for:using:)` with an explicit `Network.AddressReader` before treating a match as spendable. `prepareSpend(spending:recipientOutputs:changeOutput:feeRate:shouldAllowDustDonation:)` signs through rederived opaque capabilities without exporting private-key bytes and requires exact token-payload conservation.
- Prepare sending through `WalletTransactionAuthoringInteractor.prepareCashCodePayment(_:to:expectedNetwork:)`. The returned `CashCodeSpendPlan` uses normal account selection and reservation, chooses a qualifying compressed-P2PKH input among final positions 0 through 29, derives the exact destination, and exposes `buildTransaction(maximumGrindingAttempts:)`, `completeReservation()`, and `cancelReservation()`.
- `CashCodeSpendPlan.buildTransaction(maximumGrindingAttempts:)` fee-corrects and signs first, then varies only the designated fixed-size Schnorr signature with random nonces. It checks cancellation, yields during long work, enforces the hard attempt bound, and re-verifies the final serialized prefix, selected outpoint/public key, unchanged transaction fields, requested satoshi value, and complete CashToken data.
- Catch `CashCodeSpendPlan.LifecycleError` to distinguish a concurrent operation, use before build, terminal reuse, and an uncertain reservation disposition. A disposition failure is terminal because its backend may have applied the address-book effect before throwing.

Typical receiver composition:

```swift
let features = try await OpalBase.Network.Fulcrum.ServerInfoReader(
    client: fulcrumClient
).fetchServerFeatures()
let windowSize = UInt(
    features.reusablePaymentAddress?.historyBlockLimit ?? 60
)

let candidates = OpalBase.Network.ReusablePaymentAddressReader(fulcrumReader)
let persistence = await storage.makeReusablePaymentAddressStatePersistence(identifier: registrationID)
let cashCode = OpalBase.CashCodeInteractor(
    transport: .init(candidates: candidates, transactions: transactionReader),
    persistence: persistence
)
let restoration = try await cashCode.openRestoration(
    for: address,
    keyOrigin: keyOrigin,
    restoreStartHeight: restoreStartHeight,
    scanSigningKey: scanSigningKey,
    spendSigningKey: spendSigningKey
)
try await restoration.restoreConfirmed(
    upToHeightExclusive: tipHeight + 1,
    windowSize: windowSize
)
try await restoration.refreshMempool()
```

The server's advertised history block limit bounds each confirmed scan window. [Electrum Cash protocol 1.6](https://electrum-cash-protocol.readthedocs.io/en/latest/protocol-methods.html#blockchain-rpa-get-history) uses 60 blocks when `history_block_limit` is omitted; the Fulcrum reader rejects unsupported RPA capabilities and out-of-range requests.

Typical sender composition:

```swift
let plan = try await authoring.prepareCashCodePayment(
    .init(amount: amount, tokenData: tokenData),
    to: address,
    expectedNetwork: .mainnet
)
let transaction = try await plan.buildTransaction(maximumGrindingAttempts: 1_000_000)
```

Wallet/app code still owns secret storage and authorization, stable registration identity, scheduling, trusted chain-event detection, consent, migration UX, broadcast policy, and reservation completion after an accepted transaction lifecycle. See [Cash Code v1](cash-code-v1.md), [Cash Code v1 Readiness](cash-code-readiness.md), the [compatibility decision](rpa-compatibility-decision.md), and the [historical-scan benchmark gate](rpa-historical-scan-benchmark-gate.md).

## Domain Vocabulary

These primitives are intentionally public because they are part of the Bitcoin Cash domain contract:

- `OpalBase.Address`
- `OpalBase.Satoshi`
- `OpalBase.Transaction`
- `OpalBase.Transaction.Hash`
- `OpalBase.Transaction.Output.Unspent`
- `OpalBase.Block`
- `OpalBase.Network.Configuration`
- `OpalBase.Network.Fulcrum.Client`
- `OpalBase.Key.SigningKey`
- `OpalBase.ReusablePaymentAddress`
- `OpalBase.WalletUnsignedSpendPlan`
- `OpalBase.WalletUnsignedTransactionEnvelope`

## Where To See It Running

- `Tests/OpalBaseLocalTests/PublicAPISmokeValidator.swift` covers public-surface composition across wallet, descriptor, receive, storage, token metadata, claimable, and diagnostics areas.
- `Tests/OpalBaseLocalTests/WalletTrustDomainInteractorValidator.swift` checks trust-domain interactor separation.
- `Tests/OpalBaseLocalTests/WalletSecurityProfileValidator.swift` checks offline signer posture and secret persistence policy behavior.
- `Tests/OpalBaseNetworkTests/NetworkLiveSmokeValidator.swift` shows opt-in live Fulcrum usage behind `OPAL_RUN_LIVE_NETWORK_TESTS` and `OPAL_FULCRUM_URL`.
