# Watched Chain Reads

`OpalBase.Network.WatchedChainReader` is the public-chain contract for one explicitly registered set of public scripts and one inclusive history floor. `register(scripts:fromHeight:)` sets the requested coverage, `refresh()` acquires and verifies it, and `snapshot()` reads the current status and any complete view together. The reader uses the existing `Network.Environment` and projects history entries to `Network.TransactionHistoryEntry` where a consumer needs that type.

Every successful reply identifies the configured Bitcoin Cash network and checkpoint. An incomplete, unavailable, unsupported, uncertain, invalid, or stopped reply carries no accounting. The Olivine adapter returns a stale view only when the child reports complete verified coverage for the declared interval and the reply matches the registered scope. The view binds the watched scripts, checkpoint height, selected tip, confirmed history and unspent outputs in one response. Its satoshi total includes immature and token-bearing native value. Immature satoshis are a subset of that total. A token-bearing flag preserves the output distinction while token metadata and NFT semantics remain outside this slice. Treat the view as historical read data and keep it outside balance availability, spend selection, and signing decisions.

## Mac-local Olivine adapter

Construct `Network.OlivineWatchClient` with a trusted, explicitly selected local executable, a network, a numeric loopback peer, an Olivine checkpoint context file, and a dedicated private spool directory. `start()` launches the child and verifies its initial incomplete status. The actor owns one inherited stdin/stdout channel and serializes calls on a dedicated executor. The executable receives a fixed watch-only command and an empty environment. There is no socket listener, network fallback, custody handle, or inherited wallet credential. The caller retains ownership of executable selection and of the private filesystem locations. Watched scripts disclose wallet activity, so do not log them or persist adapter frames as ordinary diagnostics.

The channel uses a four-byte big-endian size and JSON payload. The adapter admits up to 4,096 request bytes and 262,144 response bytes per frame. It checks the version, request ID, network, checkpoint continuity, and complete view scope before returning a reply. Requests use a 30-second monotonic I/O deadline with cooperative cancellation. Cancellation detected before transport work starts leaves the channel intact. Cancellation during an exchange or a framing failure closes the channel and retires the owned child. A lost registration, refresh, or shutdown reply reports an uncertain outcome. Read transport failure reports unavailability, a timeout, or an invalid response as appropriate.

Version one accepts one to 64 public 25-byte P2PKH scripts, with duplicates removed and order canonicalized, and the selected profile's fixed checkpoint as the history floor. The supported profiles are mainnet and Chipnet. By default, registration and the verified view are in child memory. After shutdown, loss of the process channel, or process replacement, explicitly start a fresh child, register the same public scope, and refresh it before reading accounting. A live child can retry refresh explicitly after peer availability returns.

### Durable watch coverage

Supply an absolute file URL as `stateDirectory` to opt in. Give Olivine a dedicated owner-controlled state directory separate from its disposable spool. To create a store, prepare an existing empty directory with owner-only permissions (0700) and call `start(createStore: true)`. Use `start()` to open an existing store. An open failure reports unavailability through the adapter. Create and open each select one explicit child command, with no automatic retry.

Every child starts with an incomplete snapshot. Replay the exact script set and checkpoint height through `register(scripts:fromHeight:)` before reading recovered accounting. A complete recovered generation can return a stale view directly on exact registration, without a peer connection. An incomplete generation requires explicit refresh. Adding scripts persists incomplete coverage and requires backfill. Removing scripts or replacing them with an unrelated set returns unsupported without accounting. Durable files contain watched public scripts and chain history, which disclose wallet activity. Keep them in a private store dedicated to this watch service.

Version 1 is the default and returns unsupported for a complete view that exceeds its atomic wire limits. Pass `protocolVersion: .version2` with a trusted executable that implements version 2 to read such a durable view. The adapter checks every page's identity, sequence, counts, and metadata under the original request deadline, then validates and returns the complete stale view through the same `WatchedChainReader` methods. If page assembly fails, the adapter discards the rows and retires the child.

The slice covers bounded confirmed-chain reads. Mempool, subscriptions, arbitrary history floors, raw transactions and inclusion proofs, CashTokens and NFT metadata, RPA and Cash Code, and transaction relay are separate capabilities. Existing Fulcrum readers and Wallet transport selection retain their existing roles.

## Adapter regression checks

Run the owning offline suite from the OpalBase checkout.

```sh
scripts/validate.sh focused OlivineWatchClientTests
```

The tests use a disposable child to exercise framed reply validation, typed outcomes, cancellation during a sent request, repeated child retirement, and explicit durable launch and scope replay. Olivine owns durable recovery, BCH accounting, peer acquisition, and fork verification through its executable tests.
