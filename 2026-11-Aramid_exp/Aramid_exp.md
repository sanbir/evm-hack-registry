# Aramid — one signed bridge transfer is paid once for every way to cut its signed bytes into fields

> **Vulnerability classes:** vuln/bridge/claim-replay · vuln/auth/signature-replay
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this project folder](.). Full verbose trace: [output.txt](output.txt). The trace forks Base at block 60,542,657 and `[PASS] testExploit`.

---

## Key info

| | |
|---|---|
| **Loss** | **1,596,801,600 aVOI** released by submitting one authorized transfer 16 times. The signed recipient then sells it for **3,564.801457 USDC** |
| **Bridge** | Aramid proxy [`0xc7faa8f8c6d9dc05abf3c5aa741a38f9a6d1c263`](https://basescan.org/address/0xc7faa8f8c6d9dc05abf3c5aa741a38f9a6d1c263), implementation `Bridge` [`0xfc7cf290ede96621ee0d99f8000ee0fe868fd634`](https://basescan.org/address/0xfc7cf290ede96621ee0d99f8000ee0fe868fd634) |
| **Token** | aVOI [`0xb40c776253c4bbc18a9e635acc183359e5fa22f9`](https://basescan.org/address/0xb40C776253c4BbC18A9e635aCC183359e5fa22f9) |
| **Recipient** | [`0x99ed4bed57855bccdd1cf2127220c3119ec21ba4`](https://basescan.org/address/0x99Ed4BeD57855bCCDd1CF2127220C3119ec21Ba4) |
| **First release** | [`0x08f1a363ad7611801860c8b06638de4322c85970faf0a4b3cbd38fd2328d618b`](https://basescan.org/tx/0x08f1a363ad7611801860c8b06638de4322c85970faf0a4b3cbd38fd2328d618b) |
| **Chain / block / date** | Base / fork block **60,542,657** / 2026-11-21 |

## TL;DR

`releaseTokens` pays out a transfer that two validators signed. It takes the last valid block, the source transaction id, the source-chain data (`ExternalChainInfo`: chain id, token id, amount, address), the destination data (chain id, token, amount, recipient), a note and the signatures.

The signatures cover every field, but the source-chain fields are first joined with `abi.encodePacked`. That join keeps no field borders. The same 78 bytes can be cut into address, amount, chain id and token id in many ways, and all of them give the same signed hash.

The replay guard uses one of those cut fields: `transactions[sourceChainData.chainId][sourceTransactionId]`. Move the cut and `chainId` changes, so the guard sees a new transfer while the signatures still match. Each release pays 99,800,100 aVOI to the signed recipient.

Sixteen splits release 1,596,801,600 aVOI. Submitting the first split again reverts, so the guard is on; it is just keyed on a field the caller can change. The forge test then sells the recipient's aVOI into the Uniswap v3 pool for 3,564.801457 USDC.

## The vulnerable code

The implementation is not verified on Basescan. Its runtime matches the published artifact in [AramidFinance/aramid-bridge-fe-vue](https://github.com/AramidFinance/aramid-bridge-fe-vue), and that source shows both halves of the bug:

```solidity
// releaseTokens(): the replay key uses the decoded chainId
Transaction storage transaction = transactions[sourceChainData.chainId][
    sourceTransactionId
];
require(transaction.processed != true, "Transaction ID already processed");

// reconstructMessageHash(): the signed hash has no field borders
keccak256(
    abi.encodePacked(
        sourceChainData.addressId, // string
        sourceChainData.amount,    // uint256
        sourceChainData.chainId,   // uint32
        sourceChainData.tokenId    // string
    )
)
```

The attack changes only where the 78 bytes are cut:

```solidity
(bool ok,) = BRIDGE.call(_buildClaim(k)); // @> VULN: k moves the cut, the signed hash stays the same
```

## Diagrams

```mermaid
flowchart TD
    A["One transfer is signed by two validators"] --> B["The source fields are packed without borders before signing"]
    B --> C["VULN a new cut of the same bytes gives a new chainId, so a new replay key"]
    C --> D["releaseTokens pays 99800100 aVOI again"]
    D --> E["Sixteen cuts pay 1596801600 aVOI"]
    E --> F["The same cut a second time reverts"]
```

## Fix

**Consume the signed release hash so one transfer pays once.** `releaseTokens` now computes the hash the soldiers signed and sets `releasedBySignedHash[reconstructedHash]` before the old `transactions[sourceChainData.chainId][sourceTransactionId]` flag. The new mapping is the only storage added, appended after the inherited slots (slot 9). The function signature and `reconstructMessageHash` are unchanged, so the existing validator signatures still verify.

```diff
 contract Bridge is Pausable, BridgeGovernance {
+    // Replay key for releaseTokens. Appended after the inherited slots so the
+    // proxy's existing layout is unchanged. The soldiers sign an encodePacked
+    // hash, which is stable when ExternalChainInfo is re-encoded; the old
+    // transactions[chainId][sourceTransactionId] key is not.
+    mapping(bytes32 => bool) private releasedBySignedHash;
+
     // solves too many arguments error
```

```diff
         require(
             destinationChainData.chainId == thisChainId,
             "Destination Chain Id not equal to the Blockchain hosting this function call"
         );
+        // Reconstruct the hash that the soldiers signed using the function parameters.
+        // Record it before the chainId/sourceTransactionId key: a new carve of
+        // ExternalChainInfo changes that key and leaves this hash the same.
+        bytes32 reconstructedHash = reconstructMessageHash(
+            maxReleaseRound,
+            sourceTransactionId,
+            sourceChainData,
+            destinationChainData,
+            note
+        );
+        require(!releasedBySignedHash[reconstructedHash], "Transaction ID already processed");
+        releasedBySignedHash[reconstructedHash] = true;
+
         // Check that this transaction has never been processed before.
         Transaction storage transaction = transactions[sourceChainData.chainId][
             sourceTransactionId
         ];
         require(
             transaction.processed != true,
             "Transaction ID already processed"
         );
         transaction.processed = true;

-        // Reconstruct the hash that the soldiers signed using the function parameters.
-        bytes32 reconstructedHash = reconstructMessageHash(
-            maxReleaseRound,
-            sourceTransactionId,
-            sourceChainData,
-            destinationChainData,
-            note
-        );
         validateSignatures(reconstructedHash, signatures, transaction.signers);
```

**Why it stops the exploit.** The sixteen calls use selector `0xef78a1b6`, which is `releaseTokens`. Each call keeps the signed fields and changes only how `ExternalChainInfo` is carved. That carve changes `sourceChainData.chainId`, the old replay key, and leaves the signed `abi.encodePacked` hash the same. On the patched implementation the first carve (k = 10) still pays 99,800,100 aVOI. The other fifteen revert with `Transaction ID already processed`. The bridge and the recipient each move 99,800,100 aVOI.

**Provenance.** The Base implementation [`0xfc7cf290ede96621ee0d99f8000ee0fe868fd634`](https://basescan.org/address/0xfc7cf290ede96621ee0d99f8000ee0fe868fd634) is unverified. The same runtime is the published artifact in [AramidFinance/aramid-bridge-fe-vue](https://github.com/AramidFinance/aramid-bridge-fe-vue) (`holesky/Bridge.json` and `sepolia/Bridge.json`). Recompiling that source with solc 0.8.10, optimizer 200 runs, and `byzantium` matches the on-chain bytecode. [Aramid's incident page](https://incident.aramid.finance/) names auditor commit `3f5b8949`, which is not public, so this code change is ours. `reconstructMessageHash` is left as deployed because the live signatures were produced by it.

**Verified with Foundry.** [patch/src/contracts/Bridge.sol](patch/src/contracts/Bridge.sol) and [test/Aramid_patch.sol](test/Aramid_patch.sol). The Playground has no Patched mode for this page because that implementation has no verified source on Basescan, so no overlay can be built.

```bash
_shared/run_poc.sh 2026-11-Aramid_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_sixteenClaimsDrain` (control, original code) | PASS: 1,596,801,600 aVOI drained, then 3,564.801457 USDC from the pool |
| `test_patched_exploitBlocked` (same 16 carves, patched code) | PASS: 1 carve paid, 99,800,100 aVOI; the other 15 revert with `Transaction ID already processed` |
| `test_patched_canonicalReleasePaysOnce` (functionality) | PASS: the canonical release pays 99,800,100 aVOI once; repeating it and submitting k = 1 both revert; `thisChainId` stays 8453 and aVOI stays listed |

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-11-Aramid_exp -vv
```

`testExploit` asserts the bridge and the recipient both move 1,596,801,600 aVOI, the repeated carve reverts, and the pool swap returns USDC.
