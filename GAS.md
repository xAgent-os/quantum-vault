# Gas study and the chosen parameters

**Chosen: WOTS+ over keccak256 with n = 32 bytes and Winternitz w = 16 (67 chains of 15 steps), Merkle tree height
12 (4,096 leaves, the last 16 reserved).** A native transfer from a deployed vault costs about **177,000 to 196,000 gas
all in** (base fee, calldata, signature check, Merkle path, the transfer and the relayer refund), and at most about
250,000 gas for the least favourable digest. The target was under 350,000.

Everything below was measured, not estimated, unless a row says otherwise. Compiler: solc 0.8.26, optimizer 200 runs,
EVM cancun.

## 1. What a signature costs

WOTS+ verification walks every chain from the signed digit to its end, so the work depends on the digest:
for w = 16 the verifier hashes `sum(15 - digit)` times over 67 chains, about 510 hashes for a random digest, 45 at
best, 990 at worst.

Calibration (`test/gas/Step.t.sol`, production verifier): **124 gas per chain step** (one 96-byte keccak plus the loop),
about 30,000 gas of fixed work per signature (checksum, 67 chain starts, leaf compression, external-call overhead),
and about 2,900 gas for the 12-level Merkle path.

## 2. Winternitz parameter (n = 32): the production verifier built three ways

`script/gas-variants.py` rewrites the constants of `src/LeafVerifier.sol` for w = 4 and w = 256
(`test/gas/variants/`); the same code then runs over real calldata in `test/gas/Gas.t.sol` (`test_gas_realVariants`,
32 random digests and leaves each, the signature checked against an independently computed root every time).

| w | chains | verify gas (leaf + 12-level path) mean / min / max | signature + path calldata | calldata gas (16/4 per byte) | verify + calldata, mean |
|---|---|---|---|---|---|
| 4 | 133 | 82,952 / 73,790 / 92,696 | 4,640 bytes | 74,033 | ~157,000 |
| **16** | **67** | **99,720 / 87,961 / 108,777** | **2,528 bytes** | **40,335** | **~140,000** |
| 256 | 34 | 585,392 / 499,182 / 656,684 | 1,472 bytes | 23,480 | ~609,000 |

- w = 256 fails the target on its own (and its worst case, 34 × 255 steps, is over 1,000,000 gas).
- w = 4 hashes less but sends twice the calldata; it loses to w = 16 by about 17,000 gas a transaction, and more on any
  chain that prices calldata higher (EIP-7623 floor pricing, rollups).
- w = 16 is the cheapest all in, and its worst case (990 steps, about 150,000 gas for verification) still fits.

## 3. Hash size: n = 32 or truncated n = 24

Measured with the parameterised model `test/gas/ParamWots.sol` (`test_gas_paramStudy`, same construction with every
value truncated to n bytes and the signature packed at n bytes a value). The model carries more overhead per call than
the production verifier, so compare rows of this table with each other only.

| n | w | chains | verify gas mean (model) | signature + path calldata | calldata gas |
|---|---|---|---|---|---|
| 32 | 16 | 67 | 142,419 | 2,528 bytes | 40,335 |
| 24 | 16 | 51 | 115,393 | 1,512 bytes | 24,129 |
| 32 | 256 | 34 | 672,755 | 1,472 bytes | 23,480 |
| 24 | 256 | 26 | 518,691 | 912 bytes | 14,550 |

Truncating to 24 bytes would save about 27,000 gas of hashing plus 16,000 of calldata: roughly 43,000 gas, a fifth of
a transfer. **We keep n = 32.** Reasons:

1. **Security margin.** With n = 24 a generic quantum attack (Grover) on the one-wayness of a chain costs about 2^96
   instead of 2^128. 2^96 is still far out of reach, and SPHINCS+-192 makes the same choice (NIST level 3), so n = 24 is
   defensible on its own.
2. **Message collisions.** The signed digest would be cut to 192 bits. A party that builds the batch for the user (a
   dApp, a compromised front end) could search for two batches with the same digest, one harmless, one draining, with
   about 2^96 classical work (or about 2^64 quantum with large quantum memory). Closing that needs a randomised message
   hash (SPHINCS+'s R value): more code and more calldata, eating part of the saving.
3. **Cost.** On X Layer, 43,000 gas is a fraction of a cent: at the assumed 0.02 gwei it is 0.00000086 OKB.
4. **Simplicity.** Full keccak words need no masking anywhere (verifier, signers, tests), which is less to get wrong in
   unaudited code.

## 4. The whole transaction on X Layer: rehearsal receipts

Real receipts from `script/rehearse.sh`: a local anvil started with `--chain-id 196` (X Layer mainnet's chain id; no
fork, no RPC), a WOKB stand-in (`test/utils/Mocks.sol:MockWOKB`) at the WOKB address, every vault transaction relayed
by a separate account. Gas used includes the 21,000 base fee and calldata.

**Gas price assumption: 0.02 gwei** (20,000,000 wei), the `eth_gasPrice` X Layer mainnet returned on 2027-01-01
(base fee 0.02 gwei). Costs scale linearly with the price: re-run with `GAS_PRICE_WEI=<wei> script/rehearse.sh`.
Anvil adds no L1 data / data-availability fee; if X Layer charges one on top of L2 execution gas, the real cost is
somewhat higher than the OKB column.

| Action | Gas | Cost at 0.02 gwei (OKB) |
|---|---|---|
| Deploy the factory + implementation (once, through the CREATE2 deployer) | 2,129,587 | 0.0000426 |
| Deposit 1 OKB to the counterfactual vault (ordinary transfer) | 21,000 | 0.00000042 |
| First spend: deploy the counterfactual vault + OKB transfer | 340,303 | 0.0000068 |
| OKB transfer | 176,897 | 0.0000035 |
| Wrap 0.2 OKB into WOKB (one call with value) | 236,764 | 0.0000047 |
| WOKB (ERC-20) transfer | 212,100 | 0.0000042 |
| OKB transfer after skipping forward 7 leaves | 195,423 | 0.0000039 |
| Set a guardian (reserved leaf) | 209,211 | 0.0000042 |
| Regrow: new tree (reserved leaf) | 192,608 | 0.0000039 |
| OKB transfer from the regrown tree | 189,895 | 0.0000038 |
| Guardian proposes a new root | 197,468 | 0.0000039 |
| Install the recovered root after 7 days | 38,884 | 0.00000078 |
| OKB transfer from the recovered tree | 189,883 | 0.0000038 |

Spread between transfers (177,000 to 196,000) is the digest: some digests need more chain steps than others. The worst
possible digest adds about 60,000 gas to the mean. The first spend is a transfer plus about 155,000 gas of deployment
(clone, initialisation, registry entry), paid once per vault.

For comparison: a plain native transfer from an ordinary wallet is 21,000 gas, an ERC-20 transfer about 50,000. A
vault transaction is roughly 4 to 9 times that, as expected for hash-based signatures. On X Layer that is still a few
millionths of an OKB.

## 5. Relayer refund accuracy

The vault repays `min(gas it measured + 33,000 + 16 × calldata bytes, signed cap) × tx.gasprice`. The constant covers
what the vault cannot measure from inside (base fee, the clone's delegatecall, the refund transfer and the event) and
was calibrated on rehearsal receipts. Every signed transaction of the X Layer rehearsal was repaid within 0.8% of its
real cost (deploy-and-execute +0.16%, plain transfers +0.44%, WOKB transfer +0.77%, guardian proposal −0.47%); the 16 gas a byte
calldata term counts zero bytes high, which is where the small surplus comes from. The refund never exceeds the signed
`maxRelayFee`. `executeRecovery` takes no signature and pays no refund (about 39,000 gas, anyone may send it).

A relayer whose address runs code when paid (for example an EIP-7702 delegated account) pays for that code itself.

## 6. Reproduce

```sh
forge test --match-contract "GasStudyTest|GasVaultTest|StepTest" -vv   # sections 1 to 3
python3 script/gas-variants.py                                          # regenerate the w = 4 / 256 variants
script/rehearse.sh                                                      # section 4 and 5 (needs anvil, jq, node 18+)
```
