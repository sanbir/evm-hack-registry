# NFTMirror — lzReceive for releaseOnEid results in OOG

> **Vulnerability classes:** dos-resistance · unbounded-loop · known-pattern

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork.
> Full trace: [output.txt](output.txt). PoC:
> [test/50038-h-02-lzreceive-call-for-releaseoneid-results-in-oog-error-pa_exp.sol](test/50038-h-02-lzreceive-call-for-releaseoneid-results-in-oog-error-pa_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/50038-h-02-lzreceive-call-for-releaseoneid-results-in-oog-error-pa.md -->
<!-- date: 2024-12 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — destination `lzReceive` always OOGs under protocol gas options; messages stuck for costly retry |
| **Protocol** | NFTMirror — `NFTShadow.getSendOptions` / LayerZero path |
| **Vulnerable code** | `getSendOptions`: `80_000 + 20_000 * n` underestimates mint (~46.7k+) per token |
| **Bug class** | Underfunded cross-chain execution gas / DoS |
| **Finding** | Pashov Audit Group · NFTMirror-security-review 2024-12-30 · H-02 |
| **Report** | [pashov/audits NFTMirror](https://github.com/pashov/audits/blob/master/team/md/NFTMirror-security-review_2024-12-30.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/50038-h-02-lzreceive-call-for-releaseoneid-results-in-oog-error-pa.md) |
| **Status** | Audit finding. Sample+extrapolate gas measurement in synthetic. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `releaseOnEid` builds LZ options via `getSendOptions(tokenIds)`.
2. Budget = `80_000 + 20_000 * length` — too low for destination mint/transfer (and worse with transfer validators).
3. DVN `lzReceive` with that stipend OOGs; payload stored for retry.
4. Every release path needs manual higher-gas retry.

---

## The vulnerable code

```solidity
uint128 totalGasRequired =
    _BASE_OWNERSHIP_UPDATE_COST + (_INCREMENTAL_OWNERSHIP_UPDATE_COST * uint128(tokenIds.length));
// @> VULN: 20k/token << real mint/transfer cost (~46.7k+)
```

**Fix:** raise constants; allow user override of lzReceive gas.

---

## Root cause

Hard-coded gas options ignore real destination work (mint, transfer, optional `validateTransfer`).

---

## Preconditions

- User releases shadow NFT(s) to another eid via `releaseOnEid`.
- Destination handler performs mint/transfer under the computed stipend.

---

## Attack walkthrough / PoC

1. Compute budget for 1 token → `100_000`.
2. Measure full-gas unlock cost for 1 token → **exceeds** budget.
3. Call `lzReceive` with budget → fails / OOG; `payloadHashes != 0` (retry queue).

---

## Diagrams

```mermaid
flowchart LR
    A["getSendOptions N=1"] --> B["budget = 100k"]
    C["Real mint cost"] --> D["sample >> 100k"]
    B --> E["lzReceive with budget"]
    D --> E
    E --> F["OOG / fail"]
    F --> G["payloadHashes stored for retry"]
```

---

## Impact

Cross-chain release is non-functional under default options; every message needs a higher-gas retry (cost + latency DoS).

---

## Taxonomy

- `genome: dos-resistance`, `unbounded-loop`, `known-pattern`
- `severity/high` · `sector/bridge` · `sector/nft`

---

## Fix

**Raise the per-token lzReceive gas in getSendOptions to the real destination cost.**
`_INCREMENTAL_OWNERSHIP_UPDATE_COST` goes from 20,000 to 600,000 gas per token. The formula,
the 80,000 base, the storage layout and the interface are unchanged.

```diff
 contract NFTShadow {
     uint128 private constant _BASE_OWNERSHIP_UPDATE_COST = 80_000;
-    uint128 private constant _INCREMENTAL_OWNERSHIP_UPDATE_COST = 20_000;
+    uint128 private constant _INCREMENTAL_OWNERSHIP_UPDATE_COST = 600_000; // FIX: was 20_000; covers one destination mint (~426k here)
 
     function getSendOptions(uint256[] calldata tokenIds) public view returns (uint128 totalGasRequired) {
         // Keep as view (not pure) so the playground recorder attributes PCs to this contract.
-        // @> VULN: incremental 20k/token is far below real mint/transfer cost (~46.7k+)
+        // FIX: the per-token cost now covers one destination unlock/mint (constant above)
         totalGasRequired = _BASE_OWNERSHIP_UPDATE_COST
-            + (_INCREMENTAL_OWNERSHIP_UPDATE_COST * uint128(tokenIds.length)); // @> VULN
+            + (_INCREMENTAL_OWNERSHIP_UPDATE_COST * uint128(tokenIds.length));
```

**Why it stops the exploit.** The harm is a release whose default options cannot pay for the
destination work: in this model one `unlockTokens` mint costs 425,808 gas, while the vulnerable
options give 100,000, so `lzReceive` runs out of gas and the message is stored for retry. With
the fix a one-token release is budgeted 680,000 gas. The PoC's check that it got the vulnerable
100,000 (`require(budget == 100_000)`) now reverts with `budget formula` and nothing is stored.
Delivered with the patched budget, the same message (token 8903 to `0xCAFE`) executes, mints the
token and leaves no payload for retry. A ten-token release is budgeted 6,080,000 gas against a
measured 5,014,772.

**Provenance.** Pashov Audit Group's recommendation for H-02: increase the amounts in the
`getSendOptions` gas formula, and let users raise the `lzReceive` gas in `releaseOnEid`. The
report lists a fixes-review commit (`yuga-labs/NFTMIrror@4929802`), but that repository is
private and the report does not say what changed for H-02, so the values Yuga shipped could not
be checked. The patch applies the first recommendation. The per-token value is sized from what
this model's destination handler costs: the PoC's mint stand-in burns about 426k gas per token
(the report measured ~46.7k for a real shadow mint and ~27.3k for a transfer, more with a
transfer validator), so on the real contract the same fix means a constant above those costs.
The 80,000 base already covers the ~8k fixed overhead of the modelled `lzReceive`. The user
override is not modelled because the PoC has no `releaseOnEid`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/50038-h-02-lzreceive-call-for-releaseoneid-results-in-oog-error-pa.sol](patch/src/test/50038-h-02-lzreceive-call-for-releaseoneid-results-in-oog-error-pa.sol);
[test/50038-h-02-lzreceive-call-for-releaseoneid-results-in-oog-error-pa_patch.sol](test/50038-h-02-lzreceive-call-for-releaseoneid-results-in-oog-error-pa_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_lzReceiveOOG` (control, original code) | PASS: budget 100,000, measured mint 425,808; the budgeted `lzReceive` fails, token 8903 not minted, payload stored for retry |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `budget formula`; with the patched 680,000 budget `lzReceive` succeeds, token 8903 minted to `0xCAFE`, nothing stored for retry |
| `test_patched_budgetCoversMultiTokenRelease` (functionality) | PASS: releases of 1 to 10 tokens all execute within `80,000 + 600,000 * n` (10 tokens: 5,014,772 of 6,080,000); the full-gas unlock still mints |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed contract. "Go to the fix" stops on the formula, which now returns
680,000 gas for one token.

## Sources

- [AuditVault finding #50038](https://github.com/Auditware/AuditVault/blob/main/findings/50038-h-02-lzreceive-call-for-releaseoneid-results-in-oog-error-pa.md)
- [Pashov NFTMirror security review 2024-12-30](https://github.com/pashov/audits/blob/master/team/md/NFTMirror-security-review_2024-12-30.md)


## References

- https://x.com/blockaid_/status/2091084691491164602 (@blockaid_ secondary analysis)
