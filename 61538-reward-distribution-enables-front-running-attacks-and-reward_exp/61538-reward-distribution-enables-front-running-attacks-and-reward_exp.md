# CAP Labs — a same-block delegation takes 750 of 1000 RWD

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/missing-check

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/61538-reward-distribution-enables-front-running-attacks-and-reward_exp.sol](test/61538-reward-distribution-enables-front-running-attacks-and-reward_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61538-reward-distribution-enables-front-running-attacks-and-reward.md -->
<!-- date: 2025-05 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — vault B delegates in the repayment block and takes **750 of 1000 RWD** from vault A |
| **Protocol** | CAP Labs `Delegation` |
| **Vulnerable code** | `distribute` pays `pot * delegated[vault] / total` with no time weight |
| **Bug class** | Reward share ignores how long the stake has been delegated |
| **Finding** | Trail of Bits (Benjamin Samuels) — CAP Labs, May 2025 · id 61538 |
| **Report** | [Trail of Bits CAP Labs review](https://github.com/trailofbits/publications/blob/master/reviews/2025-05-caplabs-coveredagentprotocol-securityreview.pdf) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/61538-reward-distribution-enables-front-running-attacks-and-reward.md) |
| **Status** | Reproduced as a local delegation pot. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

Vault A already delegates **100** behind an agent. The repayment interest, **1000 RWD**, sits on the delegation contract.

Vault B delegates **300** and calls `distribute` in the same transaction. The pot is split by current delegation: A receives **250 RWD** and B receives **750 RWD**. B provided none of the backing before this block.

The control locks eligibility after A's deposit. B's later delegation is ignored. A receives the full **1000 RWD** and B receives **0**.

## The vulnerable code

```solidity
// @> VULN: the share uses delegation at distribute time, including this block
uint256 pay = pot * delegated[vault] / base;
if (pay != 0) reward.transfer(vault, pay);
```

## Preconditions

- Vault A is already delegated for **100**.
- **1000 RWD** of interest is ready to distribute.
- Vault B can delegate before `distribute` in the same block. No warp is required.

## Attack walkthrough

1. Vault B delegates **300**. Total delegation becomes **400**.
2. `distribute` reads the **1000 RWD** balance.
3. A is paid `1000 * 100 / 400 = 250`.
4. B is paid `1000 * 300 / 400 = 750`.

Control: eligibility is frozen at A's **100** before B delegates. `distributeTo(A)` transfers **1000 RWD**. B's balance stays 0.

## Diagrams

```mermaid
flowchart TD
  A["Vault A already delegates 100"] --> B["1000 RWD of interest is ready"]
  B --> C["Vault B delegates 300 in this block"]
  C --> D["distribute splits by the new total of 400"]
  D --> E["A receives 250 RWD"]
  E --> F["B receives 750 RWD"]
```

## Impact

Vault A, the existing backer, receives **250 RWD** instead of the **1000 RWD** interest. Vault B takes the other **750 RWD** without having backed the loan before the repayment.

## Remediation

Exclude collateral delegated in the current epoch from the distribution, or pay from a checkpoint of delegation taken before the repayment.

## Sources

- [AuditVault finding 61538](https://github.com/Auditware/AuditVault/blob/main/findings/61538-reward-distribution-enables-front-running-attacks-and-reward.md)
- [Trail of Bits CAP Labs review, May 2025](https://github.com/trailofbits/publications/blob/master/reviews/2025-05-caplabs-coveredagentprotocol-securityreview.pdf)

### Taxonomy

- `severity/high`
- `vuln/logic/reward-calculation` · `vuln/logic/missing-check`

## Fix

**Pay rewards only from delegation that predates the current epoch.** `distribute` now
weights each vault by `eligible(vault)`: live `delegated` minus stake added in the current
1-day epoch (`block.timestamp / 1 days`). That duration matches the audit-time
`Delegation.initialize(..., 1 days)` argument in the Trail of Bits report. Live
`delegated` and `total` still update on `delegate`. Existing storage slots are unchanged;
`lastEpoch` and `addedInEpoch` are appended. The constructor signature is unchanged.

```diff
     uint256 public total;
+    // FIX: audit-time CAP Delegation used 1-day epochs; current-epoch stake is not yet eligible.
+    uint256 public constant EPOCH_DURATION = 1 days;
+    mapping(address => uint256) public lastEpoch;
+    mapping(address => uint256) public addedInEpoch;
 
     constructor(Token _reward) {
         reward = _reward;
     }
 
+    function epoch() public view returns (uint256) {
+        return block.timestamp / EPOCH_DURATION;
+    }
+
+    function eligible(address vault) public view returns (uint256) {
+        uint256 live = delegated[vault];
+        if (lastEpoch[vault] != epoch()) return live;
+        return live - addedInEpoch[vault];
+    }
+
     function delegate(address vault, uint256 amount) external {
         if (delegated[vault] == 0) vaults.push(vault);
+        uint256 e = epoch();
+        if (lastEpoch[vault] != e) {
+            addedInEpoch[vault] = 0;
+            lastEpoch[vault] = e;
+        }
+        addedInEpoch[vault] += amount;
         delegated[vault] += amount;
         total += amount;
     }
 
     function distribute() external {
         uint256 pot = reward.balanceOf(address(this));
-        uint256 base = total;
+        uint256 base;
         for (uint256 i; i < vaults.length; i++) {
+            base += eligible(vaults[i]);
+        }
+        if (base == 0) return;
+        for (uint256 i; i < vaults.length; i++) {
             address vault = vaults[i];
-            // @> VULN: the share uses delegation at distribute time, including this block
-            uint256 pay = pot * delegated[vault] / base;
+            // FIX: the share uses only delegation that predates the current epoch
+            uint256 pay = pot * eligible(vault) / base;
             if (pay != 0) reward.transfer(vault, pay);
         }
     }
```

**Why it stops the exploit.** Vault B still delegates 300 beside A's 100, so live total is
400. Both deposits fall in the Playground's timestamp-1 epoch, so `eligible(A)` and
`eligible(B)` are 0. `distribute` sees `base == 0` and returns without paying. `paidB` is 0,
`require(paidB == 750 ether, "B share")` reverts, and `run()` rolls back B's delegate. The
1000 RWD stays on Delegation; B's RWD balance stays 0.

**Provenance.** Trail of Bits TOB-CAP-15
([CAP Labs review, May 2025](https://github.com/trailofbits/publications/blob/master/reviews/2025-05-caplabs-coveredagentprotocol-securityreview.pdf))
recommends excluding collateral added in the current epoch from reward eligibility. The
April 2025 fix review records that CAP Labs would rely on a single delegator-to-agent
policy and shipped no enforcing code, so this patch implements the audit recommendation.
The reduced `Delegation` had no epoch clock; the patch adds a 1-day epoch matching the
audit-time `Delegation.initialize(..., 1 days)` call, plus the `eligible` accounting.
TOB-CAP-15 names the current epoch and does not specify a duration. Current CAP docs
list a 3-day Delegation epoch and a 7-day Symbiotic vault epoch; this reduced model uses
the May 2025 initialize argument. `DelegationFixed` in the original file is left unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/61538-reward-distribution-enables-front-running-attacks-and-reward.sol](patch/src/test/61538-reward-distribution-enables-front-running-attacks-and-reward.sol);
[test/61538-reward-distribution-enables-front-running-attacks-and-reward_patch.sol](test/61538-reward-distribution-enables-front-running-attacks-and-reward_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_b_takes_750_of_1000` (control, original code) | PASS: B receives 750 RWD, A receives 250 RWD |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `B share`; B holds 0, the pot of 1000 RWD stays on Delegation, A's live stake stays 100 |
| `test_patched_priorEpochStakeStillPaid` (functionality) | PASS: after an epoch roll A receives 1000 and a same-epoch B receives 0; the next epoch a second 1000 pot pays A 250 and B 750 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Delegation. "Go to the fix" stops on the `base == 0` return
that leaves the 1000 RWD unpaid.
