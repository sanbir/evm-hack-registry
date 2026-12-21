# Blueberry HyperliquidEscrow — tvl() omits in-flight USDC

> **Vulnerability classes:** vuln/logic/wrong-state · impact/loss-of-funds/direct-drain · frozen-funds

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC:
> [test/61494-h-01-escrowtvl-does-not-add-in-flight-usdc-amount-pashov-aud_exp.sol](test/61494-h-01-escrowtvl-does-not-add-in-flight-usdc-amount-pashov-aud_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61494-h-01-escrowtvl-does-not-add-in-flight-usdc-amount-pashov-aud.md -->
<!-- date: 2025-05 -->

**AuditVault taxonomy:** `severity/high` · `sector/bridge` · `sector/lending` · `platform/pashov` · `locked-funds` · `oracle-freshness`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — understated TVL during USDC bridge → excess shares → drain honest LPs |
| **Protocol** | Blueberry HyperliquidEscrow |
| **Vulnerable code** | `tvl()` USDC branch skips in-flight bridge amount |
| **Bug class** | Incomplete TVL / share-price accounting |
| **Finding** | Pashov Audit Group Blueberry 2025-05-16 · #61494 · **H-01** |
| **Report** | [Blueberry-security-review_2025-05-16](https://github.com/pashov/audits/blob/master/team/md/Blueberry-security-review_2025-05-16.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/61494-h-01-escrowtvl-does-not-add-in-flight-usdc-amount-pashov-aud.md) |
| **Status** | Audit finding. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Non-USDC assets add same-block in-flight bridge amounts into TVL.
2. The USDC branch only counts `balanceOf` and skips in-flight.
3. Deposit against understated TVL mints 2× shares; redeem after settle steals 250 USDC.

---

## The vulnerable code

```solidity
if (assetIndex == USDC_SPOT_INDEX) {
    tvl_ += IERC20(assetAddr).balanceOf(address(this)) * evmScaling; // @> VULN
    // FIX: also add inFlightBridge[USDC].amount when same block
}
```

---

## Root cause

USDC bridging reduces EVM balance while the value remains protocol-owned in-flight. Omitting that amount understates TVL and share price for same-block depositors/redeemers.

## Attack walkthrough

1. Seed 1000 USDC → TVL 1000e18.
2. Bridge 500 USDC → buggy TVL 500e18 (correct 1000e18).
3. Deposit 500 USDC → 1000e18 shares (fair 500e18).
4. Settle bridge; redeem → 750 USDC out; profit 250 USDC.

## Diagrams

```mermaid
sequenceDiagram
    participant LP
    participant Escrow as HyperliquidEscrow
    participant Attacker
    LP->>Escrow: seed 1000 USDC
    Escrow->>Escrow: bridgeUsdcToL1 500
    Note over Escrow: buggy TVL 500 vs correct 1000
    Attacker->>Escrow: deposit 500 against low TVL
    Escrow->>Escrow: settleBridge 500
    Attacker->>Escrow: redeem excess shares
    Escrow-->>Attacker: 750 USDC
```

## Impact

Same-block USDC bridge + deposit yields excess shares and extracts value from honest LPs. Symmetric redeem-at-low-TVL can also strand depositors.

## Sources

- [AuditVault finding #61494](https://github.com/Auditware/AuditVault/blob/main/findings/61494-h-01-escrowtvl-does-not-add-in-flight-usdc-amount-pashov-aud.md)
- [Pashov Blueberry security review 2025-05-16](https://github.com/pashov/audits/blob/master/team/md/Blueberry-security-review_2025-05-16.md)
- Reduced source: HyperliquidEscrow.tvl USDC branch (Pashov Blueberry 2025-05-16)

## Fix

**Add same-block in-flight USDC to tvl().** The USDC branch still adds `balanceOf * evmScaling`, and now also adds `inFlightUsdc.amount * evmScaling` when `block.number` equals the last bridge block, matching the non-USDC branch. Storage layout and the external interface are unchanged. This is the fix Blueberry shipped ([commit 18abb506](https://github.com/Blueberryfi/blueberry-v2-contracts/commit/18abb506d9d6b9782d1d4b3d19855a6a9166947a)).

```diff
         if (assetIndex == USDC_SPOT_INDEX) {
-            // USDC path does NOT add in-flight bridge amount (non-USDC path does)
-            tvl_ += MockERC20(assetAddr).balanceOf(address(this)) * evmScaling; // @> VULN: omits in-flight USDC
-            // FIX: if (block.number == inFlightUsdc.blockNumber) {
-            //          tvl_ += inFlightUsdc.amount * evmScaling;
-            //      }
+            // USDC path: EVM balance plus same-block in-flight amount
+            tvl_ += MockERC20(assetAddr).balanceOf(address(this)) * evmScaling;
+            // If we are still in the L1 bridge period (same EVM block as last bridge action took place), we need to add the in-flight bridge amounts
+            if (block.number == inFlightUsdc.blockNumber) {
+                tvl_ += inFlightUsdc.amount * evmScaling;
+            }
         } else {
```

**Why it stops the exploit.** After the honest seed of 1000 USDC, bridging 500 USDC leaves 500e6 on the escrow and 500e6 in-flight. `tvl()` now returns 1000e18 instead of 500e18. The exploit's `require(tvlBuggyDuringBridge == 500e18, "buggy tvl")` reverts, so the later deposit never mints 1000e18 shares and the 250 USDC extraction does not happen. A same-block deposit of 500 USDC mints the fair 500e18 shares.

**Provenance.** Pashov recommended adding in-flight USDC to `tvl()` in the current block, like other assets. Blueberry first added that amount in [commit ee093769](https://github.com/Blueberryfi/blueberry-v2-contracts/commit/ee0937699677aa3ceeda375a30dbda99588c3fd6), but that version multiplied the already-scaled USDC balance by `evmScaling` a second time. [Commit 18abb506](https://github.com/Blueberryfi/blueberry-v2-contracts/commit/18abb506d9d6b9782d1d4b3d19855a6a9166947a) is the shipped correction: keep `tvl_ += balanceOf * evmScaling`, then add `inFlightBridge[USDC].amount * evmScaling` in the same block. This patch applies that USDC-branch logic to the reduced escrow.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61494-h-01-escrowtvl-does-not-add-in-flight-usdc-amount-pashov-aud.sol](patch/src/test/61494-h-01-escrowtvl-does-not-add-in-flight-usdc-amount-pashov-aud.sol); [test/61494-h-01-escrowtvl-does-not-add-in-flight-usdc-amount-pashov-aud_patch.sol](test/61494-h-01-escrowtvl-does-not-add-in-flight-usdc-amount-pashov-aud_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: TVL 500e18 during the bridge, 1000e18 shares minted, 250 USDC profit |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `buggy tvl`; escrow empty, no shares, profit 0 |
| `test_patched_sameBlockBridgeKeepsFairSharePrice` (honest seed, bridge, deposit, redeem) | PASS: TVL stays 1000e18 during the bridge; 500 USDC deposits mint 500e18 shares and redeem 500 USDC |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed escrow. "Go to the fix" stops on the same-block add of in-flight USDC.
