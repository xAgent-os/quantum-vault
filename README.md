# xagent Quantum Vault

The on-chain vault of [xagent](https://xagent.alayer.fun): a smart-contract wallet whose only key is a tree of one-time, hash-based signatures. No elliptic-curve key controls
it, so a future quantum computer that can recover private keys from public keys gains nothing against it.
**Every leaf signs once.**

> **X Layer only.** The vault targets X Layer mainnet (chain id 196, gas in OKB) and nothing else for now.
>
> **Not yet deployed.** No factory exists on X Layer yet; there are no official addresses. Anything claiming to be
> the xagent Quantum Vault factory before an address is published here is not it.
>
> **Beta, unaudited.** This code has not had an external audit yet. Use small amounts only: we recommend keeping no
> more than the equivalent of **$500 per vault** until an audit is published. See [Threat model](#threat-model).

- `src/LeafVerifier.sol`: WOTS+ over keccak256 and the Merkle path check (a library, pure functions).
- `src/QuantumVault.sol`: the wallet. Holds the native coin, ERC-20, ERC-721 and ERC-1155 tokens. No owner, no admin, no
  upgrade.
- `src/QuantumVaultFactory.sol`: deploys vaults as ERC-1167 clones at addresses known before deployment.
- `model/leaf.py`: the Python reference model; `test/vectors/*.json` are generated from it.
- `js/`: a dependency-free JavaScript signer (ESM) that matches the vectors.

Parameters and their gas costs: [GAS.md](GAS.md). Deployment and verification: [Deploying on X Layer](#deploying-on-x-layer)
(one CREATE2 transaction; this repository holds no keys, no RPC URLs and no addresses).

## Why hash-based signatures are post-quantum

Ordinary wallets are controlled by an elliptic-curve key (secp256k1 ECDSA). A large enough quantum computer running
Shor's algorithm could compute such a private key from its public key, and every account that has ever sent a
transaction has published its public key. Hash-based signatures do not rely on any number-theoretic problem: a WOTS+
signature is just a set of values partway along chains of keccak256 hashes, and forging one means inverting or
finding collisions in keccak256. The best known quantum attack on a hash (Grover's search) only gives a square-root
speed-up, so 32-byte hashes keep about 128-bit security against quantum attackers. This is the same family as
SPHINCS+ / SLH-DSA (FIPS 205) and XMSS / LMS (NIST SP 800-208). The trade-off is that each one-time key may sign only
once, which is why the vault holds a Merkle tree of 4,096 of them and counts the leaves it has used.

## How it works

A vault stores one 32-byte Merkle root. Each of the tree's 4,096 leaves is the public key of a WOTS+ one-time
signature. To spend, the owner's app signs a batch of calls with the next unused leaf and attaches the leaf's
authentication path. The vault recomputes the leaf from the signature, hashes it up to the root, compares, marks the
leaf used, and runs the calls.

- **One leaf, one signature.** A WOTS+ key that signs two different messages leaks enough to forge a third. The vault
  refuses any leaf below its counter (`nextLeaf`), and the app must never sign twice with one leaf (see
  [Key handling](#key-handling)).
- **Skip forward.** Any unused leaf above the counter may sign; the counter then jumps past it. After restoring from a
  seed, the app skips a safety gap of leaves it might have signed before.
- **Reserved leaves.** The last 16 leaves (4080 to 4095) can only sign calls to the vault's own `setRoot`,
  `setGuardian` and `cancelRecovery`, without value. They keep the vault manageable even when the normal leaves run out
  or leak. They have their own counter (`nextReserved`), so using one does not burn normal leaves.
- **Regrow.** `setRoot` installs a fresh tree; the vault's epoch goes up by one and both counters restart. Keys are
  bound to their epoch, so a signature made for an older tree never verifies again, even if that old root were
  installed a second time.
- **Relayers.** Every EVM transaction still needs a gas-paying sender with an ordinary key. Anyone can submit a signed
  batch; the vault repays that sender's gas in the native coin, never more than the `maxRelayFee` the owner signed. The
  relayer's key only ever holds gas money. Nobody is locked in: you can relay your own batches.
- **Guardian (optional, off by default).** A second tree, for example a paper backup, that can propose a new main root.
  The proposal can be installed by anyone after **7 days**, unless the main tree cancels it first (`cancelRecovery`,
  `setGuardian` or `setRoot` all cancel). Recovery without any curve key.
- **Counterfactual.** The vault address follows from `(firstRoot, salt)`. Funds can be sent to it before it exists; the
  first spend deploys it (`deployAndExecute`) and anyone may deploy it early: the address fixes the root, so a third
  party can only create exactly the vault its owner expects.

## Scheme

All parameters are fixed: n = 32 bytes, w = 16, 67 chains (64 message digits, 3 checksum digits), tree height 12.

**Tweakable hash.** Every hash is `H(pubSeed, adrs, data) = keccak256(pubSeed || adrs || data)` where `adrs` is one
32-byte big-endian word:

```
adrs = type << 248 | kind << 240 | epoch << 208 | a << 176 | b << 160 | c << 144
  type 0  chain step   a = leaf, b = chain (0..66), c = step (0..14)
  type 1  leaf         a = leaf                      data = the 67 chain ends
  type 2  tree node    a = node index at its height, b = height (1..12)     data = left || right
  kind    0 = main tree, 1 = guardian tree
  epoch   the tree's number (main: the vault's epoch; guardian: the guardian epoch)
```

**Keys from a 32-byte seed.** The labels are fixed forever:

```
pubSeed  = keccak256(seed || "xagent/qvault/v1/pubseed")            (also the factory salt)
leafKey  = keccak256(seed || "xagent/qvault/v1/<tree>/<leaf>")      tree = "<epoch>" main, "g<epoch>" guardian
sk_i     = keccak256(leafKey || uint256(i))                              i = 0..66
```

A 24-word recovery phrase carries exactly 32 bytes of entropy; apps use that entropy as the seed. One seed belongs to
one vault: the labels do not include the vault, so the same seed must not back two vaults.

**Signing.** The 32-byte digest is split into 64 base-16 digits (high nibble first), followed by the 3 base-16 digits of
the checksum `sum(15 - digit)`. Signature value i is chain i walked `digit_i` steps from `sk_i`. The leaf is
`H(pubSeed, adrs(type 1), pk_0 || ... || pk_66)` where `pk_i` is chain i walked to step 15.

**Digests.**

```
callHash   = keccak256(abi.encode(keccak256("xagent/qvault/v1/call"), target, value, keccak256(data)))
callsHash  = keccak256(callHash_0 || callHash_1 || ...)
execute    = keccak256(abi.encode(keccak256("xagent/qvault/v1/execute"),
                                  chainId, vault, epoch, leafIndex, callsHash, maxRelayFee, deadline))
recover    = keccak256(abi.encode(keccak256("xagent/qvault/v1/recover"),
                                  chainId, vault, guardianEpoch, leafIndex, newRoot, maxRelayFee, deadline))
```

The chain id and the vault address stop a signature from being replayed on another chain or another vault; the epoch
and leaf index stop it from being replayed on the same vault.

A guardian tree is built for `guardianEpoch() + 1` (the epoch `setGuardian` will assign); a regrown tree for
`epoch() + 1`; a tree proposed by the guardian also for `epoch() + 1`.

## Contracts

`QuantumVault`

| Function | Who | What |
|---|---|---|
| `execute(bytes32[67] sig, uint256 leafIndex, bytes32[12] authPath, Call[] calls, uint256 maxRelayFee, uint256 deadline)` | anyone (relayer) | Run a batch signed by a main-tree leaf; repay the caller's gas, capped |
| `proposeRecovery(bytes32[67] sig, uint256 leafIndex, bytes32[12] authPath, bytes32 newRoot, uint256 maxRelayFee, uint256 deadline)` | anyone | A guardian-tree leaf proposes a new main root; starts the 7-day delay |
| `executeRecovery()` | anyone | Install the proposed root after the delay |
| `setRoot(bytes32)`, `setGuardian(bytes32)`, `cancelRecovery()` | the vault itself, inside a signed batch | Regrow, set or remove the guardian, cancel a recovery |
| `executeDigest(...)`, `recoverDigest(...)`, `hashCalls(...)` | view | The digests to sign |

`Call` is `(address target, uint256 value, bytes data)`. Calls run in order; if one reverts, the whole batch reverts.

`QuantumVaultFactory`: `predict(firstRoot, salt)`, `deploy(firstRoot, salt)` (idempotent), `deployAndExecute(firstRoot,
salt, ...execute arguments)`, `isVault(address)`, `implementation()`.

**Events** (ABI in `abi/`):

```
QuantumVaultFactory  VaultCreated(address indexed vault, bytes32 indexed firstRoot, bytes32 salt)
QuantumVault         Executed(uint32 indexed epoch, uint256 indexed leafIndex, address indexed relayer, bytes32 digest, uint256 callCount, uint256 relayFee)
QuantumVault         RootRotated(bytes32 indexed oldRoot, bytes32 indexed newRoot, uint32 epoch, bool byGuardian)
QuantumVault         GuardianSet(bytes32 indexed guardianRoot, uint32 guardianEpoch)
QuantumVault         GuardianProposed(bytes32 indexed newRoot, uint64 readyAt, uint256 guardianLeafIndex, address indexed relayer, uint256 relayFee)
QuantumVault         GuardianExecuted(bytes32 indexed newRoot, uint32 epoch)
QuantumVault         GuardianCancelled(bytes32 indexed pendingRoot)
```

Vault events come from each vault's own address. An indexer should only trust them from addresses the factory
created (`VaultCreated` or `isVault`).

## Threat model

**What the vault protects against**

- **A quantum computer that breaks elliptic curves.** Shor's algorithm would recover secp256k1 private keys from
  public keys. The vault has no such key: its signatures rest on keccak256 alone. For hash functions the known quantum
  speed-up (Grover) roughly halves the security level: about 128-bit against quantum attackers at n = 32. This is
  **quantum-resistant**, not "quantum-proof": it rests on keccak256 behaving as a good hash function, as every
  Ethereum contract already does.
- **Replay** across chains, vaults, epochs and leaves (the digest binds all of them), **tampering** with the calls,
  fee or deadline (any change gives another digest), **reuse** of a spent leaf (the counters), and **reentrancy**
  (`execute`, `proposeRecovery` and `executeRecovery` share one guard, the self-only setters run only inside a guarded
  batch, and the leaf is marked used before any call).
- **A relayer** can only submit exactly what was signed, take at most the signed fee, or not submit at all. A relayer
  that copies a signed batch from the mempool only redirects the capped gas refund to itself.

**What it does not protect against**

- **The chain itself.** X Layer, like every other EVM chain, still uses elliptic-curve signatures for
  validators, bridges and the accounts that pay gas. A vault is as safe as the chain it lives on. Today no quantum
  computer can break these keys; published estimates for secp256k1 need on the order of a thousand error-corrected
  logical qubits, far beyond current machines.
- **Leaf reuse by the owner's software.** Signing two different messages with one leaf leaks key material. A
  transaction that reverts or is never mined has still published its signature. The contract cannot see signatures
  that never reached it; the app must follow the rules below.
- **A stolen seed.** Whoever holds the seed holds the vault. The guardian can take the vault back after 7 days, but a
  thief holding the main seed can cancel the recovery: the guardian protects against loss, not against theft of the
  main seed.
- **Calls you sign.** The vault runs whatever the signed batch says. Approvals given to a malicious contract are
  dangerous here as anywhere.
- **Bugs.** The code is unaudited. Tests are extensive (below) but are not an audit.

**Known limits**

- A vault sends tokens like any contract wallet, but it cannot produce ERC-1271 signatures (off-chain "permit"
  approvals): signing arbitrary messages off-chain would spend leaves outside the counter's view.
- Contracts that send native coin with a 2,300-gas stipend (`transfer`/`send`) may fail to pay a clone wallet, because
  the clone must load its implementation; senders that use `call` work.
- A vault transaction costs roughly 180,000 to 250,000 gas (see GAS.md): a few millionths of an OKB on X Layer at
  0.02 gwei.
- After 4,080 normal signatures the tree must be regrown (16 reserved leaves remain for that).

## Key handling

Rules every signer must follow (the reference signer in `js/` is stateless; the app keeps the ledger):

1. **Write ahead.** Record "leaf N used" durably (disk and keychain) **before** a signature made with leaf N is shown
   to anything: a relayer, a log, the clipboard.
2. **Never sign twice with one leaf**, even if the first signature was never sent. If a transaction fails, either
   resubmit the exact same signed batch or sign the new batch with a new leaf.
3. **Restoring from a seed:** read `nextLeaf()` and `nextReserved()` from the chain and skip at least 32 leaves past
   them before signing.
4. **One device per tree.** A second device gets its own tree through a regrow.
5. **Seeds stay on the device** (for example in the macOS Keychain) or on paper. No web page should ever see one.

## Deploying on X Layer

**X Layer mainnet only**: chain id **196**, gas in **OKB**. `script/Deploy.s.sol` refuses any other chain id and
`script/deploy-xlayer.sh` refuses any RPC that does not report 196.

| | |
|---|---|
| Network | X Layer mainnet, chain id 196 |
| Gas coin | OKB (18 decimals) |
| WOKB | `0xe538905cf8410324e03A5A23C1c177a474D59b2b` (the vault does not depend on it) |
| CREATE2 deployer | `0x4e59b44847b379578588920ca78fbf26c0b4956c` (present on X Layer mainnet) |
| CREATE2 salt | `keccak256("xagent/qvault/factory/v1")` |
| Compiler | solc 0.8.26, optimizer 200 runs, EVM cancun |

The factory and implementation addresses follow from the exact build: the dry run prints them. Any change to `src/`
moves them.

**Bring your own RPC.** No RPC URL is shipped, not even a public default. Use your own X Layer mainnet endpoint (your
node or a provider account; HTTPS for deployment, WSS as well for apps that subscribe to events). Keep the key in your
shell session or a secrets manager, never in a file:

```sh
export XLAYER_RPC_URL=https://<your X Layer mainnet RPC>
export DEPLOYER_PRIVATE_KEY=0x<deployer key>     # broadcast step only
export OKLINK_API_KEY=<your OKLink API key>      # OKLink verification only
```

```sh
script/rehearse.sh                     # 1. local rehearsal: anvil --chain-id 196, factory + one vault + signed moves
script/deploy-xlayer.sh                # 2. dry run against your RPC: prints the addresses, sends nothing
script/deploy-xlayer.sh --broadcast    # 3. deploy (fund the deployer with OKB first); writes deployments/196.json
script/verify-xlayer.sh                # 4. a minute or two later: Sourcify, plus OKLink when OKLINK_API_KEY is set
unset DEPLOYER_PRIVATE_KEY
```

The verify step runs (`<factory>` and `<implementation>` from `deployments/196.json`):

```sh
# Sourcify (X Layer Mainnet, chain 196, is a supported chain)
forge verify-contract <factory> src/QuantumVaultFactory.sol:QuantumVaultFactory --chain 196 --verifier sourcify --watch
forge verify-contract <implementation> src/QuantumVault.sol:QuantumVault --chain 196 --verifier sourcify --watch \
  --constructor-args $(cast abi-encode "constructor(address)" <factory>)

# OKLink X Layer explorer
forge verify-contract <factory> src/QuantumVaultFactory.sol:QuantumVaultFactory --chain 196 \
  --verifier oklink \
  --verifier-url https://www.oklink.com/api/v5/explorer/contract/verify-source-code-plugin/XLAYER \
  --verifier-api-key "$OKLINK_API_KEY" --watch
forge verify-contract <implementation> src/QuantumVault.sol:QuantumVault --chain 196 \
  --verifier oklink \
  --verifier-url https://www.oklink.com/api/v5/explorer/contract/verify-source-code-plugin/XLAYER \
  --verifier-api-key "$OKLINK_API_KEY" --watch \
  --constructor-args $(cast abi-encode "constructor(address)" <factory>)
```

The OKLink endpoint is the one X Layer's developer docs give for verification plugins (`XLAYER` for mainnet). If it
is refused, use the OKLink web form with `forge flatten` output or the standard JSON input
(`forge verify-contract ... --show-standard-json-input`) and the compiler settings above.

**Gas**, measured by the local rehearsal at an assumed **0.02 gwei** (what X Layer mainnet quoted on 2027-01-01;
re-run with `GAS_PRICE_WEI=<wei> script/rehearse.sh` for another price):

| | Gas | OKB at 0.02 gwei |
|---|---|---|
| Deploy factory + implementation (once) | 2,129,587 | 0.0000426 |
| First spend (deploys the vault + OKB transfer) | 340,303 | 0.0000068 |
| OKB transfer | 176,897 to 189,895 | about 0.0000036 |
| WOKB transfer | 212,100 | 0.0000042 |

Anvil charges no L1 data / data-availability fee; if X Layer adds one on top of execution gas, real costs are somewhat
higher. Full table in [GAS.md](GAS.md).

## Building and testing

Requires [Foundry](https://getfoundry.sh) (forge, anvil), Python 3.9+ with `pycryptodome`, Node 18+.

The two dependencies are git submodules in `lib/`, pinned in `.gitmodules` (the remappings in `foundry.toml` expect
these paths): forge-std v1.16.2 and OpenZeppelin Contracts v5.7.0.

```sh
git clone https://github.com/xAgent-os/quantum-vault && cd quantum-vault
git submodule update --init                            # lib/forge-std, lib/openzeppelin-contracts
```

Without the submodules (for example from a source archive), install the same versions with Foundry:

```sh
forge install foundry-rs/forge-std@v1.16.2 --no-git
forge install OpenZeppelin/openzeppelin-contracts@v5.7.0 --no-git
```

```sh
forge build
forge test                                             # unit, attack, fuzz (1,000 runs), invariants, vectors, gas
FOUNDRY_PROFILE=deep forge test                        # fuzz 100,000 runs, deeper invariants
QVAULT_DIFF=true FOUNDRY_PROFILE=diff forge test --match-contract Differential   # against model/leaf.py via ffi
node --test js/test.mjs                                # JS signer vs the vectors (FULL=1: full 4,096-leaf tree)
python3 model/leaf.py vectors test/vectors             # regenerate the vectors (about a minute)
script/rehearse.sh                                     # local X Layer rehearsal (anvil --chain-id 196, no RPC; needs jq)
```

What the suites cover:

- **Vectors:** the Solidity verifier, the Solidity test signer, the Python model and the JS signer agree byte for byte,
  including a signature from a full 4,096-leaf tree executed by a real vault.
- **Attacks:** reused leaves, wrong chain id, replay across vaults, tampered calls, fee, deadline, signature and path,
  the chain-advance forgery the checksum exists to stop, reserved-leaf misuse, guardian timelock bypass, reentrancy from
  call targets and from the relayer refund, fee gouging.
- **Invariants:** leaf counters only move forward; no reused leaf is ever accepted; funds only move with a valid
  signature (balance = deposits − signed transfers − refunds); the refund never exceeds its cap; honest batches are
  always accepted.
- **Local X Layer rehearsal** (anvil with chain id 196, a WOKB stand-in at the WOKB address): deploy the factory,
  deposit OKB to a counterfactual vault, first spend, OKB transfer, wrap into WOKB and WOKB transfer, skip-forward,
  guardian, regrow, guardian recovery, all relayed by a separate account, with gas and OKB cost per transaction
  (written to `deployments/rehearsal/`, not committed).

## Licence

MIT. See [LICENSE](LICENSE).
