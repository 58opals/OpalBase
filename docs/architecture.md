# Opal Base Architecture

Opal Base is the Bitcoin Cash application-layer package in the Opal stack. It sits above raw cryptography and transport packages, and below app UI, persistence policy, offline signing ceremonies, support tooling, and product-specific workflow decisions.

## Package Boundary

| Package | Responsibility |
| --- | --- |
| `OpalBase` | Wallet/account orchestration, CashAddr reservation, BCH balance/history/UTXO/confirmation refresh, spend planning, transaction construction, snapshots, storage helpers, CashTokens metadata, and redacted diagnostics integration |
| `OpalCrypto` | Cryptography, seed/key derivation primitives, public key support, and signing primitives |
| `SwiftFulcrum` | Fulcrum protocol transport and low-level network communication |
| `OpalDiagnostics` | Shared diagnostics vocabulary, redacted record model, and presentation helpers |

Opal Base owns the app-facing orchestration above those packages. It should not become a UI toolkit, hardware-wallet firmware layer, raw socket library, cross-chain abstraction, or portfolio operations surface.

## Builder Integration Lanes

- Wallet management lane: `WalletManagementInteractor` works around an existing `OpalBase.Wallet` for account creation, account lookup, and snapshot composition.
- Secret lane: `WalletSecretAccessInteractor` owns mnemonic-bearing save, restore, and wipe flows through `OpalBase.Storage.PersistenceSession`; the storage or custom mnemonic-persistence root owns one immutable write policy.
- Snapshot lane: `WalletSnapshotInteractor` moves `OpalBase.Wallet.Snapshot` values without retaining secrets, transport clients, or raw transactions.
- Public-chain lane: `WalletAccountPublicDescriptor`, `WalletPublicChainOperations`, `WalletTransportInteractor`, and `WalletBlockchainSyncInteractor` refresh BCH balances, transaction history, UTXOs, and confirmations from public account data.
- Receive lane: `WalletReceiveAddressInteractor` reserves CashAddr receive addresses and keeps reservation/cache mutation separate from generic sync.
- Money-movement lane: `WalletTransactionAuthoringInteractor(privateAccount:)` prepares BCH spends, token transactions, and external-review unsigned spend plans.
- Broadcast lane: `WalletBroadcastInteractor` relays prepared transactions and reconciles confirmations for explicitly named transaction hashes.
- Asset lane: `WalletAssetInteractor` reads token inventory/metadata and makes token mint authoring explicit when private account authority is supplied.
- Diagnostics lane: `WalletObservabilityInteractor` reads redacted diagnostics records only.

## Data Flow

```text
mnemonic/private wallet lane
    -> wallet/account actor state
    -> public descriptor + snapshots
    -> Fulcrum-backed public-chain sync
    -> refreshed account snapshot
```

```text
private account lane
    -> spend/token authoring
    -> signed transaction or external-review unsigned plan
    -> app-owned signing/review/broadcast policy
    -> targeted confirmation reconciliation
```

The first flow can run without mnemonic authority after descriptor construction. The second flow is user-triggered money movement and stays behind `privateAccount` surfaces.

## State And Persistence

Wallet and account objects are actor-isolated so mutation stays serialized. Snapshot persistence is intentionally separate from secret persistence: `WalletSnapshotInteractor` handles snapshot values, while `WalletSecretAccessInteractor` handles mnemonic-bearing state. `Storage` requires an explicit backend, security provider, and construction-bound secret policy; manually composed mnemonic persistence likewise binds the policy once. Existing plaintext and historical Secure Enclave envelopes remain readable. New plaintext writes remain possible when `.legacyFallbackToPlaintext` is explicitly selected or when an explicitly supplied provider returns `.plaintext` under `.acceptProviderOutput`; only `.requireSecureEnclave` fails closed on weaker output.

Secure Enclave-backed persistence protects stored mnemonic material at rest. It does not move BCH secp256k1 signing into the Secure Enclave; apps that need external signing review should use `WalletUnsignedSpendPlan` and keep review, signature verification policy, and relay outside the signing boundary.

## Cash Code Spend-Plan Lifecycle

Every copy of a Cash Code spend plan retains one `CashCodeSpendPlanLifecycle` actor. It admits one valid build and one terminal reservation disposition. Invalid bounds fail before signing; construction failure and task cancellation release the reservation automatically. A failed disposition becomes uncertain instead of retrying a possibly applied address-book effect. Successful construction remains separate from relay acceptance and the integrating application's complete-or-cancel decision.

The fixture-light `CashCodeSpendPlanLifecycleValidator` validates ownership without creating signing keys. `CashCodeSenderRealCryptoConformanceValidator` retains the explicitly slow random-nonce signing path; a successful grind plus Bitcoin Cash VM verification remains a release validation requirement. See the [local validation commands](../README.md#validation) and [public API guide](public-api.md) for commands and caller-visible behavior.

## Public-Chain Sync

Descriptor-backed sync starts from `WalletAccountPublicDescriptor` and `WalletPublicChainOperations`. `WalletBlockchainSyncInteractor` can refresh BCH balances, transaction history, UTXOs, and confirmations without root private account authority. Confirmed and unconfirmed state should remain distinct in app UI and storage because unconfirmed state can change at the mempool level.

## Non-Goals

- UI, app shell, onboarding screens, settings screens, or end-user product UX.
- Raw cryptography or key primitive ownership that belongs in `OpalCrypto`.
- Raw Fulcrum protocol ownership that belongs in `SwiftFulcrum`.
- Diagnostics infrastructure ownership that belongs in `OpalDiagnostics`.
- Multi-chain abstractions. Opal Base is Bitcoin Cash-specific.

## Review Pointers

- Start with [BCH Builder Starter Guide](starter-guide.md) for the first-success path.
- Use [Recipes](recipes.md) for task lookup.
- Use [Trust Boundaries](trust-boundaries.md) before wiring secrets, signing, broadcast, or diagnostics.
- Use [Public API Guide](public-api.md) for facade-level reference.
- Use `Tests/OpalBaseLocalTests/PublicAPISmokeValidator.swift` and `Tests/OpalBaseNetworkTests/NetworkLiveSmokeValidator.swift` as runnable public API examples.
