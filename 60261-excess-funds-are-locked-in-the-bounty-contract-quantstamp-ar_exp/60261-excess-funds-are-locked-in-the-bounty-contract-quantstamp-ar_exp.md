# Arkham bounty: 900 of 1,000 excess tokens stay locked after close

> **Vulnerability classes:** vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/60261-excess-funds-are-locked-in-the-bounty-contract-quantstamp-ar.md -->
<!-- date: 2024-06 -->


The bounty comment says excess funding from rejected submissions is accrued as fees. `closeBounty` only does `_accruedFees += fee(excessAccrued, true)`. `fee` returns 10% of the excess. A bounty with 1,000 initial funding and 1,000 excess therefore accrues 100, refunds the funder 1,000, and lets the owner withdraw 100. The other 900 remains in the contract with no withdrawal path.

```solidity
excessAccrued = _bounties[bounty].amount - _bounties[bounty].initialAmount;
_accruedFees += fee(excessAccrued, true); // @> VULN: 100 of 1,000
_bounties[bounty].amount = _bounties[bounty].initialAmount;
```

## Diagrams

```mermaid
flowchart TD
    A["Bounty holds 1,000 initial plus 1,000 excess"] --> B["closeBounty measures excess of 1,000"]
    B --> C["Only the 10 percent fee, 100, is accrued"]
    C --> D["Funder is refunded the initial 1,000"]
    D --> E["Owner withdraws the 100 fee"]
    E --> F["900 tokens remain in the contract"]
```

## Impact

After close and `burnAndWithdraw`, the bounty contract still holds 900 tokens. The funder has 1,000 and the owner has 100. The fixed close accrues the entire excess, so the owner withdraws 1,000 and the contract balance is 0.

## PoC

```bash
cd 60261-excess-funds-are-locked-in-the-bounty-contract-quantstamp-ar_exp
forge test -vv
```

## Fix

**Accrue the whole excess as fees when a bounty is closed.** `closeBounty` adds the full
`excessAccrued` to `_accruedFees` instead of `fee(excessAccrued, true)`. That is the only change:
`fee()`, the refund to the funder, the storage layout and the interface are as before.

```diff
         uint256 excessAccrued;
         if (_bounties[bounty].amount > _bounties[bounty].initialAmount) {
             excessAccrued = _bounties[bounty].amount - _bounties[bounty].initialAmount;
-            // @> VULN:
-            _accruedFees += fee(excessAccrued, true);
+            // FIX: the whole excess is accrued, not just fee(excess)
+            _accruedFees += excessAccrued;
             _bounties[bounty].amount = _bounties[bounty].initialAmount;
         }
```

**Why it stops the exploit.** The 900 got stuck because `closeBounty` cut the bounty back to its
initial 1,000 but booked only 100 of the 1,000 excess as fees. With the fix `_accruedFees` grows by
the whole 1,000, the funder is still refunded 1,000, and `burnAndWithdraw` pays the owner 1,000. The
bounty contract ends with a balance of 0. The run's check that 900 is locked
(`require(locked == 900 ether)`) reverts with `locked` and the run is rolled back.

**Provenance.** Quantstamp's recommendation: add the entire `excessAccrued` to `_accruedFees`
([report](https://certificate.quantstamp.com/full/arkham-intel-exchange-bounty-contract/f86ecee0-d44f-48c3-80e9-e8570e2abadb/index.html)).
Arkham marked the finding Fixed in commit `07eed4ef` ("the full excess funds are now withdrawable
by the owner"). The Arkham repository is not public, so the patch implements the recommendation
rather than copying that commit.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/60261-excess-funds-are-locked-in-the-bounty-contract-quantstamp-ar.sol](patch/src/test/60261-excess-funds-are-locked-in-the-bounty-contract-quantstamp-ar.sol);
[test/60261-excess-funds-are-locked-in-the-bounty-contract-quantstamp-ar_patch.sol](test/60261-excess-funds-are-locked-in-the-bounty-contract-quantstamp-ar_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_900_excess_locked` (control, original code) | PASS: 900 locked in the bounty, owner withdrew 100, funder refunded 1,000 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `locked`; the same steps leave 0 in the bounty, owner withdraws 1,000, funder refunded 1,000 |
| `test_patched_closeRefundsAndAccruesOnlyExcess` (functionality) | PASS: a bounty with no excess refunds 500 and accrues 0; a 1,000 + 300 bounty refunds 1,000 and accrues 300; the other bounty is untouched; withdrawal stays owner-only and empties the contract |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed `BountyV1`. "Go to the fix" stops on the line that now accrues the whole
excess.
