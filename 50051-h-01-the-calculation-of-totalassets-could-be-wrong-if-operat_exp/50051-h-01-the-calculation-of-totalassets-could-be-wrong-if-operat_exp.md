# Liquid Ron — totalAssets wrong when operatorFeeAmount > 0

> **Vulnerability classes:** fee-accounting · arithmetic/precision-loss · data-corruption/accounting-error · loss-of-funds/indirect-loss

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork.
> Full trace: [output.txt](output.txt). PoC:
> [test/50051-h-01-the-calculation-of-totalassets-could-be-wrong-if-operat_exp.sol](test/50051-h-01-the-calculation-of-totalassets-could-be-wrong-if-operat_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/50051-h-01-the-calculation-of-totalassets-could-be-wrong-if-operat.md -->
<!-- date: 2025-01 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — new depositors mint against inflated assets including operator fee; redeem less after fee withdrawal |
| **Protocol** | Liquid Ron — `LiquidRon.totalAssets` |
| **Vulnerable code** | `totalAssets()` = balance + staked + rewards **without** subtracting `operatorFeeAmount` |
| **Bug class** | Fee included in ERC-4626 asset base |
| **Finding** | Code4rena 2025-01-liquid-ron · #50051 · H-01 · reporter **0xvd** |
| **Report** | [code4rena.com/reports/2025-01-liquid-ron](https://code4rena.com/reports/2025-01-liquid-ron) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/50051-h-01-the-calculation-of-totalassets-could-be-wrong-if-operat.md) |
| **Status** | Confirmed and mitigated (subtract `operatorFeeAmount`). |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Operator fee sits in the vault balance and is tracked in `operatorFeeAmount`.
2. `totalAssets()` still counts that fee toward share pricing.
3. New depositor mints fewer shares (priced against inflated assets).
4. Operator `fetchOperatorFee` removes the fee from the vault → `totalAssets` drops.
5. Depositor redeems less than `previewRedeem` at deposit time — loss.

---

## The vulnerable code

```solidity
function totalAssets() public view override returns (uint256) {
    // @> VULN: operator fee included in asset base
    return super.totalAssets() + getTotalStaked() + getTotalRewards();
    // FIX: … - operatorFeeAmount;
}
```

---

## Root cause

Operator fee is an accounting liability (claimable by operator) but is treated as user-backing assets in the 4626 `totalAssets` formula.

---

## Preconditions

- `operatorFeeAmount > 0` (after harvest).
- New user deposits, then operator claims fee before user redeems.

---

## Attack walkthrough

1. User1 deposits 100 ETH.
2. Harvest books 10 ETH operator fee (balance still holds it).
3. User2 deposits 100 ETH while `totalAssets` includes the 10 fee.
4. Operator fetches fee.
5. User2 redeems → receives strictly less than pre-fee preview.

---

## Diagrams

```mermaid
sequenceDiagram
    participant U1 as User1
    participant U2 as User2
    participant V as LiquidRon
    participant Op as Operator
    U1->>V: deposit 100
    Op->>V: harvest fee=10
    Note over V: totalAssets includes fee
    U2->>V: deposit 100 underpriced shares
    Op->>V: fetchOperatorFee
    Note over V: totalAssets drops by 10
    U2->>V: redeem
    V-->>U2: less than previewed assets
```

---

## Impact

Consistent dilution of deposits whenever a non-zero operator fee is outstanding; can also make fee irredeemable if vault is emptied.

---

## Taxonomy

- `genome: fee-accounting`, `arithmetic/precision-loss`, `data-corruption/accounting-error`, `loss-of-funds/indirect-loss`
- `severity/high` · `sector/vault` · `platform/code4rena`

---

## Fix

**Subtract the booked operator fee from totalAssets.** `totalAssets()` gains one term,
`- operatorFeeAmount`. Nothing else changes: the storage layout, the interface, `deposit`,
`redeem`, `harvest` and `fetchOperatorFee` are as before. This is the fix Liquid Ron shipped
([commit c30c35b](https://github.com/OwlOfMoistness/liquid_ron/commit/c30c35b1b5a4adcc46f1d20506a9816f1fec275c)).

```diff
-    /// @dev Vulnerable totalAssets — does NOT subtract operatorFeeAmount.
+    /// @dev Patched totalAssets — subtracts operatorFeeAmount (Liquid Ron mitigation c30c35b).
     function totalAssets() public view returns (uint256) {
-        // @> VULN: operator fee is included in the asset base used for share pricing
-        return address(this).balance + totalStaked + totalRewards;
-        // FIX: return address(this).balance + totalStaked + totalRewards - operatorFeeAmount;
+        // FIX: the booked operator fee is owed to the operator, not part of the depositors' asset base
+        return address(this).balance + totalStaked + totalRewards - operatorFeeAmount;
+        // (was: address(this).balance + totalStaked + totalRewards, which priced shares against the fee)
     }
```

**Why it stops the exploit.** The loss comes from the fee being priced into shares while it sits
in the vault and then leaving it: on the original code User2 is shown a `previewRedeem` of
67.74 ETH, the operator takes its 10 ETH, and User2 redeems 64.52 ETH (3.23 ETH less). With the
fix, once the 10 ETH fee is booked `totalAssets()` reports 100 ETH instead of 110. The run's check
that the fee is counted (`require(ta == 110 ether, "ta includes fee")`) reverts and the whole run
is rolled back. Replaying the same steps without that check, `fetchOperatorFee` no longer moves
`totalAssets`, User2 redeems exactly its preview (66.67 ETH = 66.67 ETH) and the operator still
collects its 10 ETH. (In this reduction `deposit()` prices shares with `msg.value` already in the
balance, so User2's 100 ETH buys fewer shares on both versions; that simplification is not part
of this finding and the patch leaves it alone.)

**Provenance.** Liquid Ron's mitigation of this finding, listed in the
[mitigation review](https://github.com/code-423n4/2025-02-liquid-ron-mitigation) and confirmed by
its wardens: commit c30c35b changes `totalAssets()` to
`super.totalAssets() + getTotalStaked() + getTotalRewards() - operatorFeeAmount`, the same as the
report's recommendation. The patch applies that change to the PoC's reduced formula.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/50051-h-01-the-calculation-of-totalassets-could-be-wrong-if-operat.sol](patch/src/test/50051-h-01-the-calculation-of-totalassets-could-be-wrong-if-operat.sol);
[test/50051-h-01-the-calculation-of-totalassets-could-be-wrong-if-operat_patch.sol](test/50051-h-01-the-calculation-of-totalassets-could-be-wrong-if-operat_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_totalAssetsFeeDilution` (control, original code) | PASS: User2 previewed 67.74 ETH, redeemed 64.52 ETH after the fee fetch (loss 3.23 ETH) |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `ta includes fee`; replayed by hand, User2 redeems its full 66.67 ETH preview and the operator gets 10 ETH |
| `test_patched_feeFetchDoesNotMovePrice` (functionality) | PASS: booked fee leaves `totalAssets` at 100 ETH, fetching it pays the operator 10 ETH without moving the price, 20 ETH of rewards still accrue (User1 redeems 120 ETH), vault empties to 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed vault. "Go to the fix" stops on `totalAssets()` returning 100 ETH with
the fee subtracted.

---

## Sources

- [AuditVault finding #50051](https://github.com/Auditware/AuditVault/blob/main/findings/50051-h-01-the-calculation-of-totalassets-could-be-wrong-if-operat.md)
- [Code4rena report 2025-01-liquid-ron](https://code4rena.com/reports/2025-01-liquid-ron)
- Repo@commit: [code-423n4/2025-01-liquid-ron@e4b0b7c](https://github.com/code-423n4/2025-01-liquid-ron/blob/e4b0b7c256bb2fe73b4a9c945415c3dcc935b61d/src/LiquidRon.sol) L293–L295
