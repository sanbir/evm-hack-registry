# Harmonix Finance: Anyone front-runs finalizeSettlement() by directly transferring 1 wei of purchaseToken to 

> **Vulnerability classes:** vuln/locked-funds
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63977-h-02-the-finalizesettlement-can-be-dossed-leading-to-refund.md -->

## Root cause

Anyone front-runs finalizeSettlement() by directly transferring 1 wei of purchaseToken to the sale; the strict equality on the live balance never holds again, so settlement can never finalize and the entire ~600,000 purchaseToken refund pool (gated on finalization) is permanently frozen in the contract.

```solidity
        uint256 curBalance = purchaseToken.balanceOf(address(this));
        uint256 safetyBuffer = 1000;
        uint256 totalRefund = totalCommitted - totalAccepted;
        require(curBalance + safetyBuffer == totalRefund, "Settlement: total refund not matched"); // @> strict equality on the LIVE token balance: any unsolicited dust transfer to the contract makes curBalance != totalRefund - safetyBuffer, so settlement reverts forever
    }
    // ============================================================================
```

## Why it's exploitable here

Anyone front-runs finalizeSettlement() by directly transferring 1 wei of purchaseToken to the sale; the strict equality on the live balance never holds again, so settlement can never finalize and the entire ~600,000 purchaseToken refund pool (gated on finalization) is permanently frozen in the contract.

## Attack path

```mermaid
flowchart TD
  S0["Owner configures sale totals"]
  S1["Store total accepted amount"]
  S2["Enforce settlement start time"]
  S3["Block double finalization attempt"]
  S4["Read live contract token balance"]
  H["Anyone front-runs finalizeSettlement() by directly transferring 1 wei "]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L105** — Owner configures sale totals: Setup: owner sets committed and accepted totals used to derive the expected refund pool.
2. **L107** — Store total accepted amount: Setup: records the accepted total that feeds the refund-matching equation checked at finalization.
3. **L121** — Enforce settlement start time: `finalizeSettlement` may only run after `settleTime`, giving an attacker a known window to front-run it.
4. **L122** — Block double finalization attempt: Guards against finalizing twice; moot once the balance check below can never pass again.
5. **L125** — Read live contract token balance: Reads the contract's live `purchaseToken` balance — an externally manipulable value, since anyone can transfer tokens in.
6. **L128** — Strict equality on live balance: Root-cause bug: strict `==` on the live balance means a 1-wei donation makes it never equal `totalRefund`, freezing finalization forever.
7. **L133** — Refund path gated on finalization: The refund claim depends on settlement finalizing; with finalize permanently DoSed, the whole refund pool stays locked.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 63977-h-02-the-finalizesettlement-can-be-dossed-leading-to-refund_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **Anyone front-runs finalizeSettlement() by directly transferring 1 wei of purchaseToken to the sale; the strict equality on the live balance **. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Require at least the refund pool at settlement instead of an exact balance match.** The check
in `finalizeSettlement()` changes from `==` to `>=`; the error message, the 1000-wei buffer, the
storage layout and the interface stay the same. It is a one-line change.

```diff
         uint256 curBalance = purchaseToken.balanceOf(address(this));
         uint256 safetyBuffer = 1000;
         uint256 totalRefund = totalCommitted - totalAccepted;
-        require(curBalance + safetyBuffer == totalRefund, "Settlement: total refund not matched"); // @> strict equality on the LIVE token balance: any unsolicited dust transfer to the contract makes curBalance != totalRefund - safetyBuffer, so settlement reverts forever
+        require(curBalance + safetyBuffer >= totalRefund, "Settlement: total refund not matched"); // FIX: require at least the refund pool (less the buffer), not an exact match: unsolicited dust can no longer break settlement
     }
```

**Why it stops the exploit.** The attack donates 1 wei of `purchaseToken` to the sale just before
the owner calls `finalizeSettlement()`, so the live balance is 600,000 PUR - 999 wei instead of the
expected 600,000 PUR - 1000 wei. With `==` that one extra wei made the check fail on every retry.
With `>=` it passes: 600,000 PUR - 999 wei + 1000 wei = 600,000 PUR + 1 wei, which is at least the
600,000 PUR refund pool. Settlement is finalized and `claimRefund()` pays out. In the PoC's run the
owner's call no longer reverts, so `run()` fails its own `require(finalizeReverted, "expected
finalizeSettlement DoS")` and is rolled back: 0 LOCKED-PUR is marked as frozen. Donations only add
surplus; they cannot bring the balance below the pool, so the check still blocks an underfunded
sale.

**Provenance.** Shieldify's recommendation (H-02) is to replace the strict equality with `>=`. The
team answered "Fixed." (the report lists fixes review commit 67d060f), but no fix commit is linked
and `harmonixfi/core-contracts` is not publicly reachable, so the shipped change cannot be checked.
The report's sample diff writes `curBalance >= totalRefund + safetyBuffer` (with a different error
message, apparently from an earlier version of the function). That puts the buffer on the other
side of the audited expression `curBalance + safetyBuffer == totalRefund` and would reject the
exactly funded sale the code is meant to accept, so the patch keeps the audited arrangement and
changes only `==` to `>=`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63977-h-02-the-finalizesettlement-can-be-dossed-leading-to-refund.sol](patch/src/test/63977-h-02-the-finalizesettlement-can-be-dossed-leading-to-refund.sol);
[test/63977-h-02-the-finalizesettlement-can-be-dossed-leading-to-refund_patch.sol](test/63977-h-02-the-finalizesettlement-can-be-dossed-leading-to-refund_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_dustTransfer_dossesFinalization_freezesRefunds` (control, original code) | PASS: `finalizeSettlement()` reverts with `Settlement: total refund not matched`; 599,999.999999999999999001 PUR stays frozen and the user gets no refund |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `expected finalizeSettlement DoS`; with the same 1-wei donation the sale finalizes and the user is refunded 100,000 PUR |
| `test_patched_settlementStillRequiresRefundPool` (functionality) | PASS: a sale short by buffer + 1 wei still reverts; exact funding and a 1,000 PUR surplus finalize; a second call and a non-owner call revert |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed sale. "Go to the fix" stops on the `>=` check, which now passes with
the attacker's extra wei in the balance.
