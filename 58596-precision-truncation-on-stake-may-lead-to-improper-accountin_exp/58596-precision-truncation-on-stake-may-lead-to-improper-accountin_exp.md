# Kinetiq LST — precision truncation on stake causes accounting insolvency

> **Vulnerability classes:** vuln/accounting/precision-loss · vuln/loss-of-funds/insolvency · vuln/math/truncation

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/58596-precision-truncation-on-stake-may-lead-to-improper-accountin_exp.sol](test/58596-precision-truncation-on-stake-may-lead-to-improper-accountin_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58596-precision-truncation-on-stake-may-lead-to-improper-accountin.md -->
<!-- date: 2025-03 -->

**AuditVault taxonomy:** `severity/high` · `sector/liquid-staking` · `sector/staking` · `platform/spearbit` · `precision-loss` · `integer-bounds` · `direct-drain`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — L1 only credits 1e10-aligned HYPE, but kHYPE is minted for the full amount → unbacked shares / failed exits |
| **Protocol** | Kinetiq LST — StakingManager on HyperEVM |
| **Vulnerable code** | `_distributeStake` / `recordStake` records full `amount` while only `truncatedAmount` is sent to L1 |
| **Bug class** | Truncation vs full-amount accounting mismatch |
| **Finding** | Spearbit Kinetiq Mar 2025 · #58596 · reporter **Rvierdiiev** |
| **Report** | [Kinetiq Spearbit Security Review March 2025](https://github.com/spearbit/portfolio/blob/master/pdfs/Kinetiq-Spearbit-Security-Review-March-2025.pdf) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/58596-precision-truncation-on-stake-may-lead-to-improper-accountin.md) |
| **Status** | Audit finding — fixed in e2bac5c. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. HyperCore books HYPE with 8 decimals → transfers must be multiples of `1e10` wei.
2. `_distributeStake` sends `truncatedAmount = amount / 1e10 * 1e10` but `recordStake` mints kHYPE for full `amount`.
3. Residual dust is unrecoverable; cumulative over-mint makes the vault insolvent.
4. Full unstake reverts when claimed shares exceed L1 credit. Fix: record only `truncatedAmount` (and track dust in buffer).

---

## The vulnerable code

```solidity
uint256 truncatedAmount = (amount / FACTOR) * FACTOR;
(bool success,) = payable(l1).call{value: truncatedAmount}("");
// FIX: _recordStake(truncatedAmount);
_recordStake(msg.sender, amount); // @> VULN
```

---

## Root cause

Two different quantities are treated as one: the **economic** amount the user intended to stake, and the **quantum** actually accepted by L1. Minting shares against the former while L1 only holds the latter creates permanent unbacked kHYPE equal to `Σ (a_i mod 1e10)`.

## Preconditions

- Stake amounts (or post-buffer `amountToStake`) not divisible by `1e10`.
- Often surfaces after withdrawals leave a misaligned buffer (report PoC).

## Attack walkthrough

1. User stakes `1.5e10` wei HYPE.
2. L1 is credited `1e10`; manager mints `1.5e10` kHYPE; `0.5e10` dust is lost to accounting.
3. Full unstake of `1.5e10` reverts (L1 insolvent).
4. Redeeming the backed `1e10` succeeds; remaining `0.5e10` shares are permanently unbacked.

## Diagrams

```mermaid
flowchart TD
    A["Stake 1.5e10 wei"] --> B["truncatedAmount = 1e10"]
    B --> C["Send 1e10 to L1"]
    B --> D["recordStake full 1.5e10"]
    D --> E["kHYPE minted 1.5e10"]
    C --> F["L1 credited 1e10"]
    E --> G["Full unstake reverts"]
    F --> G
```

## Impact

Silent HYPE loss on every unaligned stake; incorrect `totalStaked`; users cannot fully exit; protocol-wide dilution if fees mask the gap temporarily. Loss accumulates as `Σ (a_i mod 10^10)`.

## Fix

**Keep the truncated stake remainder in a buffer that pays withdrawals.** `stake()` still sends
only the 1e10-aligned `truncatedAmount` to L1 and still mints kHYPE for the full amount, but the
remainder L1 cannot book (`amount - truncatedAmount`) is now added to a new `hypeBuffer` held by
the manager. `unstake` and `unstakeAs` pay through `_payOut`, which spends the buffer first and
pulls only the rest from L1. The new state variable is appended after the existing ones; the
external interface is unchanged apart from the `hypeBuffer()` getter. This is the fix Kinetiq
shipped (e2bac5c).

```diff
         if (truncatedAmount > 0) {
             (bool success,) = payable(l1).call{value: truncatedAmount}("");
             require(success, "L1 send");
         }
-        // Dust left on this contract is NOT tracked as buffer in the vulnerable path.
+        hypeBuffer += amount - truncatedAmount; // FIX: keep the sub-1e10 remainder here as exit liquidity
 
-        // FIX: _recordStake(truncatedAmount);
-        _recordStake(msg.sender, amount); // @> VULN: records full amount / mints full kHYPE while only truncatedAmount reached L1 — over-mint creates latent insolvency
+        // kHYPE is still minted for the full amount: L1 backs truncatedAmount, hypeBuffer backs the rest.
+        _recordStake(msg.sender, amount);
     }
     ...
     function unstake(uint256 amount) external {
         ...
         totalStaked -= amount;
-        // Pull from L1 — fails when total recorded stake exceeded actual L1 credit.
-        L1Hype(payable(l1)).pull(msg.sender, amount);
+        // Pay from hypeBuffer first, pull only the rest from L1.
+        _payOut(msg.sender, amount); // FIX: was L1Hype(payable(l1)).pull(msg.sender, amount)
     }
     ...
     function unstakeAs(address user, uint256 amount) external {
         ...
         totalStaked -= amount;
-        L1Hype(payable(l1)).pull(user, amount);
+        _payOut(user, amount); // FIX: was L1Hype(payable(l1)).pull(user, amount)
     }
 
+    uint256 public hypeBuffer; // FIX: stake remainders L1 cannot book, held here as exit liquidity
+
+    /// @dev FIX: withdrawals draw on hypeBuffer first; only the rest is pulled from L1.
+    function _payOut(address to, uint256 amount) internal {
+        uint256 fromBuffer = amount < hypeBuffer ? amount : hypeBuffer;
+        hypeBuffer -= fromBuffer;
+        if (amount > fromBuffer) L1Hype(payable(l1)).pull(to, amount - fromBuffer);
+        if (fromBuffer > 0) {
+            (bool ok,) = to.call{value: fromBuffer}("");
+            require(ok, "buffer");
+        }
+    }
```

**Why it stops the exploit.** The harm is a full exit that L1 cannot cover: 1.5e10 of kHYPE is
minted while L1 books only 1e10. With the fix the 0.5e10 remainder stays on the manager as
`hypeBuffer`, so L1 credit plus buffer equals `totalStaked` (1e10 + 0.5e10 = 1.5e10). The full
1.5e10 unstake now succeeds (0.5e10 from the buffer, 1e10 pulled from L1) and the user gets all
1.5e10 back. The run's check that the full exit fails (`require(unstakeFailed, "should be
insolvent")`) reverts and the run is rolled back; no kHYPE is left unbacked.

**Provenance.** Kinetiq fixed the finding in e2bac5c (Spearbit/Cantina report: the fix computes
the amount that would be lost and stores it in the buffer as withdrawal liquidity; an event was
added in 3c1ec31). The post-fix `StakingManager._distributeStake` in the
[Code4rena Kinetiq repository](https://github.com/code-423n4/2025-04-kinetiq/blob/main/src/StakingManager.sol)
adds the non-1e10 remainder to `hypeBuffer` ("providing exit liquidity"), and user withdrawals
draw on `hypeBuffer` before L1. The PoC's reduced manager has no buffer, so the patch adds one
with the same behaviour. The report's first recommendation, minting only for `truncatedAmount`
(the `FIX:` comment in the vulnerable code and the TL;DR above), is not what Kinetiq shipped: kHYPE
is still minted for the full amount, and the remainder is backed by the buffer instead. Cantina
notes the shipped fix assumes users withdraw through the same `StakingManager` they staked with,
since each manager has its own buffer.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58596-precision-truncation-on-stake-may-lead-to-improper-accountin.sol](patch/src/test/58596-precision-truncation-on-stake-may-lead-to-improper-accountin.sol);
[test/58596-precision-truncation-on-stake-may-lead-to-improper-accountin_patch.sol](test/58596-precision-truncation-on-stake-may-lead-to-improper-accountin_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_truncationInsolvency` (control, original code) | PASS: 1.5e10 kHYPE minted, L1 credited 1e10, full exit fails, 0.5e10 kHYPE left unredeemable |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `should be insolvent`; the same stake leaves 0.5e10 in `hypeBuffer`, and the full 1.5e10 exit pays the user 1.5e10 with 0 shares, 0 L1 credit and 0 HYPE left on the manager |
| `test_patched_unalignedStakesFullyRedeemable` (functionality) | PASS: two users, unaligned and aligned stakes, a partial exit larger than the buffer, then full exits; each user is paid exactly what they staked and L1 + buffer always equals `totalStaked` |
| `test_patched_alignedStakeUnchanged` (functionality) | PASS: a 1e10 stake goes to L1 in full, the buffer stays 0, the exit pays 1e10 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed manager. "Go to the fix" stops on the line that keeps the 0.5e10
remainder in `hypeBuffer`.

## Sources

- [AuditVault finding #58596](https://github.com/Auditware/AuditVault/blob/main/findings/58596-precision-truncation-on-stake-may-lead-to-improper-accountin.md)
- [Spearbit Kinetiq review (Mar 2025)](https://github.com/spearbit/portfolio/blob/master/pdfs/Kinetiq-Spearbit-Security-Review-March-2025.pdf)
- Reduced source: Kinetiq `StakingManager._distributeStake` / `recordStake` (fixed in e2bac5c)
