# Hanji: a partial bid claim returns the unfilled fee and still counts it

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55151-double-counted-fees-in-partial-bid-claims-mixbytes-none-hanj.md -->
<!-- date: 2025-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 60 quote tokens withdrawn from another LP. The returned unfilled fee stayed in reserves |
| **Vulnerable contract** | `ProxyLOB._claimOrder` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-06 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Reserve decrease uses the filled notional while the unfilled fee is paid back |

## TL;DR

A bid locks `quantity * price` plus the passive fee in `lobReservesByTokenId`. On a partial fill with `only_claim = false`, the unfilled fee is transferred back to the LP manager, but the reserve decrease uses `executedShares * price`. A 1,000-share bid at 1 token with a 10% fee locks 100 of fee. Filling 400 removes 40 of fee and returns 60. Reserves still show that 60, and withdrawing them takes 60 from another LP. Removing the fee on all claimed shares leaves reserves at 0 and that 60 untouched.

## Background

MixBytes' Hanji Liquidity Vault review, section 4. The same wording was published again for XPress. The recommended change replaces `executedShares * price` with `totalClaimedShares * price` before `mulWadUp(passiveCommissionRate)`.

## The vulnerable code

```solidity
uint256 executedValue = executedShares * price;
// @> VULN: the fee removed from lobReservesByTokenId uses executed shares, not the shares whose fee is returned
uint256 passiveFee = _mulWadUp(executedValue, passiveCommissionRate);
```

`_mulWadUp` is `(x * y + 1e18 - 1) / 1e18`. On 400 tokens at 10% the fee is 40. On the full 1,000 it is 100. The 60 difference leaves the contract and stays in the reserve figure.

## Root cause

The cash movement on cancel uses every share whose fee is being released. The reserve movement uses only the filled shares. After the claim, reserves exceed the cash that still belongs to this order by exactly the returned fee, and the next reserve withdrawal spends someone else's balance.

## Preconditions

- Passive commission is 10%. Price is 1 quote token per share.
- The bid is 1,000 shares. 400 fill. `claimOrder` is called with `only_claim = false`.
- Another LP has 60 quote tokens sitting in the book.

## Attack walkthrough

1. The other LP's 60 is already in the book.
2. The bid transfers 1,100 and records 1,100 of reserves.
3. The claim returns the 600 unfilled principal and the 60 unfilled fee to the manager.
4. Reserves drop by 400 + 40 + 600 and still show 60.
5. `withdrawReserves` pays that 60 to the caller. The book is empty.
6. The control subtracts the 100 fee on all 1,000 shares. Reserves end at 0 and the other LP keeps 60.

## Diagrams

```mermaid
flowchart TD
    A["Bid locks 1000 principal and 100 fee. Another LP has 60"] --> B["400 shares fill and the bid is cancelled"]
    B --> C["VULN removes only the 40 fee on filled shares"]
    C --> D["60 unfilled fee is paid back and reserves still show 60"]
    D --> E["withdrawReserves takes the other LP 60"]
    B --> F["Control removes the fee on all 1000 claimed shares"]
    F --> G["Reserves hit 0 and the other LP keeps 60"]
```

## Impact

The caller receives 60 quote tokens that belonged to the other LP. Those 60 were already paid back as the unfilled fee, then withdrawn again because `lobReservesByTokenId` still counted them. The book balance is 0. The control leaves the other LP's 60 in the contract.

## Remediation

Compute the passive fee on `totalClaimedShares * price`, and subtract that fee from `lobReservesByTokenId` when the unfilled fee is returned.

## Fix

**Subtract the returned unfilled fee from reserves.** `_claimOrder` still pays the fee recipient the fee on the filled shares and still transfers the unfilled fee back to the caller. The reserve decrease now includes that returned fee as well. Storage layout and the external interface stay as they are. `ProxyLOBFixed` is unchanged.

```diff
     function _claimOrder(uint256 executedShares, uint256 totalClaimedShares, uint256 price) internal {
         uint256 executedValue = executedShares * price;
-        // @> VULN: the fee removed from lobReservesByTokenId uses executed shares, not the shares whose fee is returned
+        // Fee paid on the filled shares. The unfilled fee is returned and leaves reserves with it.
         uint256 passiveFee = _mulWadUp(executedValue, passiveCommissionRate);
         uint256 returnedValue = totalClaimedShares * price;
         uint256 feeOnClaim = _mulWadUp(returnedValue, passiveCommissionRate);
         uint256 unfilledValue = returnedValue - executedValue;
         uint256 unfilledFee = feeOnClaim - passiveFee;
         passiveFeeRemoved = passiveFee;
         feeReturned = unfilledFee;
-        lobReservesByTokenId -= executedValue + passiveFee + unfilledValue;
+        lobReservesByTokenId -= executedValue + passiveFee + unfilledValue + unfilledFee;
         quote.transfer(address(uint160(1)), executedValue);
         quote.transfer(address(uint160(2)), passiveFee);
         quote.transfer(msg.sender, unfilledValue + unfilledFee);
         phantom = lobReservesByTokenId;
     }
```

**Why it stops the exploit.** A 1,000-share bid at 1 quote token with a 10% fee locks 1,100. Filling 400 still returns 600 of principal and 60 of fee, and still pays 40 to the fee recipient. Reserves now fall by 400 + 40 + 600 + 60, so `lobReservesByTokenId` is 0 and `phantom` is 0. `withdrawReserves` transfers 0, and the other LP's 60 stays in the book. `run()` still requires `stolen == 60 ether` and reverts with `phantom`, so the call rolls back: the caller holds 0, the book holds 0, and reserves are 0. A claim that is allowed to finish returns 660 to the caller, pays a filled fee of 40, leaves reserves at 0, and leaves the other LP's 60 in the book.

**Provenance.** MixBytes marks finding 4 Fixed in [derivatives-engine `2b64cbc`](https://github.com/longgammalabs/derivatives-engine/commit/2b64cbc74e87a4c5204bd436614071d5731cac41) ([report](https://github.com/mixbytes/audits_public/blob/master/Hanji/Liquidity%20Vault/README.md#4-double-counted-fees-in-partial-bid-claims)). That repository is not public, so this patch follows the published recommendation: take the unclaimed fee out of `lobReservesByTokenId` when it is returned. The sample rebases `passiveFee` onto `totalClaimedShares * price`. In this model `passiveFee` is also the amount transferred to the fee recipient, so that sample would send the unfilled fee to the recipient. The patch subtracts `unfilledFee` instead. That amount is the fee on the claimed notional minus the fee on the filled notional, and the transfers stay as they are.

**Verified with Foundry.** The patched copy is [patch/src/test/55151-double-counted-fees-in-partial-bid-claims-mixbytes-none-hanj.sol](patch/src/test/55151-double-counted-fees-in-partial-bid-claims-mixbytes-none-hanj.sol). [test/55151-double-counted-fees-in-partial-bid-claims-mixbytes-none-hanj_patch.sol](test/55151-double-counted-fees-in-partial-bid-claims-mixbytes-none-hanj_patch.sol) runs the same `Exploit` against it.

```bash
cd 55151-double-counted-fees-in-partial-bid-claims-mixbytes-none-hanj_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_unfilled_fee_taken_from_other_lp` (control, original code) | PASS: 40 removed from reserves, 60 fee returned, caller receives 60, book balance 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `phantom`; caller 0, book 0, reserves 0 |
| `test_patched_partialClaimLeavesOtherLp` (functionality) | PASS: caller receives 660, filled fee is 40, reserves 0, other LP keeps 60, `withdrawReserves` sends 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed book. "Go to the fix" stops on the reserve decrease that now includes the returned fee.

## How to reproduce

```bash
cd 55151-double-counted-fees-in-partial-bid-claims-mixbytes-none-hanj_exp
forge test -vv
```

`test_exploit_unfilled_fee_taken_from_other_lp` asserts a 40 fee removed, a 60 fee returned, a 60 withdrawal, and an empty book. `test_control_full_fee_leaves_reserves` asserts reserves of 0 and 60 left for the other LP. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/55151-double-counted-fees-in-partial-bid-claims-mixbytes-none-hanj.md
- MixBytes Hanji Liquidity Vault: https://github.com/mixbytes/audits_public/blob/master/Hanji/Liquidity%20Vault/README.md#4-double-counted-fees-in-partial-bid-claims
