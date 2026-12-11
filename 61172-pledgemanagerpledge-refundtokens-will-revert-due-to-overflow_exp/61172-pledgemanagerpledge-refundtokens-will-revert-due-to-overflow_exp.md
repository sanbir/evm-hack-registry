# Remora Pledge: uint32 multiplication reverts every pledge above about 4294 dollars

> **Vulnerability classes:** `vuln/arithmetic/decimal-mismatch` · `vuln/arithmetic/underflow`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61172-pledgemanagerpledge-refundtokens-will-revert-due-to-overflow.md -->
<!-- date: 2025-07 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | A 5000 USDC pledge reverts. The user still holds 5e9 units and the matching refund reverts too |
| **Vulnerable contract** | `PledgeManager.pledge` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-07 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | uint32 times uint32 overflows before the uint256 assignment |

## TL;DR

`pledge` writes `uint256 stablecoinAmount = pricePerToken * numTokens` while both operands are `uint32`. Solidity multiplies in `uint32` first. At 6 decimals, `type(uint32).max` is about $4,294.96. A $1 price times 5,000 tokens is `5e9` and the call panics. `refundTokens` does the same multiply. The contract is not upgradeable.

## The vulnerable code

```solidity
uint256 stablecoinAmount = pricePerToken * numTokens; // @> VULN: uint32 product reverts above 4294967295
uint256 refundAmount = numTokens * pricePerToken; // @> VULN: same uint32 product
```

```diff
- uint256 stablecoinAmount = pricePerToken * numTokens;
+ uint256 stablecoinAmount = uint256(pricePerToken) * numTokens;
```

## Root cause

The widening to `uint256` happens after the product is evaluated. Checked arithmetic in 0.8 reverts instead of wrapping, so the pledge cannot be stored and cannot be refunded. A 4-token pledge at the same price fits and succeeds, which shows the approval and transfer path are fine.

## Preconditions

- `pricePerToken` is `1_000_000` (one dollar at 6 decimals).
- `numTokens` for the denied pledge is `5000`.
- The user has approved the manager and holds the `5e9` stablecoin units.

## Attack walkthrough

1. A 4-token pledge at $1 succeeds. The product is `4e6`, under the uint32 cap.
2. `pledge(1e6, 5000)` hits the multiply and reverts.
3. `refundTokens` with the same inputs reverts on `numTokens * pricePerToken`.
4. The user still holds `5e9` units.
5. The control casts one operand to `uint256` and custodies the full `5,000` USDC.

## Diagrams

```mermaid
flowchart TD
    A["User pledges 5000 tokens at 1 dollar"] --> B["pledge multiplies two uint32 values"]
    B --> C["VULN product 5e9 exceeds 4294967295"]
    C --> D["Call reverts before transferFrom"]
    D --> E["refundTokens reverts on the same multiply"]
    E --> F["User still holds 5000 USDC"]
    B --> G["Control casts one operand to uint256"]
    G --> H["Control pledge custodies 5000 USDC"]
```

## Impact

Any pledge whose 6-decimal notional exceeds about $4,294 reverts, and so does the refund of that size. Ordinary users cannot pledge 5,000 tokens at $1. Because the contract is not upgradeable, the cap is permanent.

## Fix

**Widen one operand to uint256 before multiplying in pledge and refundTokens.** Both
multiplications cast one `uint32` operand to `uint256`, so the product is evaluated in `uint256`.
Those two lines are the only change: the `uint32` parameters, the interface and the storage layout
are as before.

```diff
     function pledge(address pledger, uint32 pricePerToken, uint32 numTokens) external returns (uint256) {
-        uint256 stablecoinAmount = pricePerToken * numTokens; // @> VULN: S3 uint32 product reverts above 4294967295
+        uint256 stablecoinAmount = uint256(pricePerToken) * numTokens; // FIX: widen before multiplying, no uint32 cap
         stablecoin.transferFrom(pledger, address(this), stablecoinAmount);
         pledgedOf[pledger] += stablecoinAmount;
         return stablecoinAmount;
     }
 
     function refundTokens(address pledger, uint32 pricePerToken, uint32 numTokens) external returns (uint256) {
-        uint256 refundAmount = numTokens * pricePerToken; // @> VULN: S5 TODO overflow check, same uint32 product
+        uint256 refundAmount = uint256(numTokens) * pricePerToken; // FIX: same widening in the refund
         pledgedOf[pledger] -= refundAmount;
         stablecoin.transfer(pledger, refundAmount);
         return refundAmount;
```

**Why it stops the exploit.** The harm is the denial: `pledge(1e6, 5000)` panics because
`1000000 * 5000 = 5e9` does not fit in `uint32`, and the matching refund panics the same way. With
the fix both compute `5000000000` in `uint256`; the pledge moves the 5,000 USDC into the manager
and the refund pays it back. The run's own check that the large pledge reverted
(`require(largeReverted)`) then fails with `large pledge must revert` and the run is rolled back.
On the same patched manager a fresh user pledges 5,000 tokens at $1 (5e9 units custodied) and
refunds them in full. Small pledges compute the same amount as before (4 tokens at $1 = 4e6).

**Provenance.** Cyfrin's recommendation (Remora Pledge v2.0, July 2025): cast one operand to
`uint256` instead of multiplying two `uint32` values. Its sample diff covers `pledge`; the finding
names `refundTokens` too, so the patch applies the same cast there. Remora reports the issue fixed
in commits a0b277f and ced21ba and Cyfrin marked it verified, but the
`remora-projects/remora-smart-contracts` repository is not public and Cyfrin's published PDF is an
abbreviated summary without finding text, so the shipped diff could not be checked. Cyfrin's other
suggestion, widening the parameters to `uint128`, would change the interface and is not needed to
remove the `uint32` product.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/61172-pledgemanagerpledge-refundtokens-will-revert-due-to-overflow.sol](patch/src/test/61172-pledgemanagerpledge-refundtokens-will-revert-due-to-overflow.sol);
[test/61172-pledgemanagerpledge-refundtokens-will-revert-due-to-overflow_patch.sol](test/61172-pledgemanagerpledge-refundtokens-will-revert-due-to-overflow_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_large_pledge_and_refund_revert` (control, original code) | PASS: the 5,000-token pledge and its refund both revert; the user still holds 5e9 units |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `large pledge must revert`; on the same manager a 5,000-token pledge custodies 5e9 (above `type(uint32).max`) and the refund returns all 5e9 |
| `test_patched_pledgeAndRefundAmountsExact` (functionality) | PASS: 4 tokens at $1 = 4e6 as before, 5e9 for 5,000 tokens, `type(uint32).max` squared fits, a 2,500-token partial refund returns 2.5e9, a refund with nothing pledged still underflows |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed manager. "Go to the fix" stops on the `pledge` multiply for the
5,000-token pledge, which now completes in `uint256`.

## How to reproduce

```bash
cd 61172-pledgemanagerpledge-refundtokens-will-revert-due-to-overflow_exp
forge test -vv
```

`output.txt` is the captured passing run. The control test checks the recommended fix.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/61172-pledgemanagerpledge-refundtokens-will-revert-due-to-overflow.md
- Report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-07-04-cyfrin-remora-pledge-v2.0.md
- Provenance: Cyfrin Remora Pledge v2.0, 2025-07-04, Dacian. Fixed in remora-projects/remora-smart-contracts commits a0b277f and ced21ba.
