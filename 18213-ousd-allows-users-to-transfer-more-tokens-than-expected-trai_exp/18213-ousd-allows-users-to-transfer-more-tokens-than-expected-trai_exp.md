# OUSD can transfer more than the displayed balance — rounding/precision loss

> **Vulnerability classes:** vuln/arithmetic/rounding · vuln/arithmetic/precision-loss · vuln/logic/missing-check
>
> **Reproduction:** self-contained synthetic Foundry reduction; see [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/18213-ousd-allows-users-to-transfer-more-tokens-than-expected-trai.md -->
<!-- date: 2021-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | A holder can transfer one token more than `balanceOf` reports |
| **Vulnerable contract** | `OUSD._executeTransfer` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `OUSD` via `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2021-01 |
| **Compiler** | `solc 0.8.24` (synthetic) |
| **Bug class** | Rounded credit deduction without a pre-balance check |

## TL;DR

Rebasing credits can make the token-facing balance larger than the credit deduction for a transfer. Flooring `creditsDeducted` before validating the token amount lets a three-token transfer succeed when only two tokens are visible.

## Background

The AuditVault sequence changes supply and mints across users before exercising the transfer invariant. This local reduction uses the same credit/token rounding relationship without claiming a live exploit.

## The vulnerable code

```solidity
uint256 creditsDeducted = value * creditsPerToken / 1e18; // @> floors first
creditBalances[msg.sender] -= creditsDeducted;
```

## Root cause

The implementation validates only the rounded credit amount, not the exact token balance that users and integrations observe.

## Preconditions

- `creditsPerToken` is fractional due to rebasing.
- The caller can transfer through the credit-based ERC-20 path.

## Attack walkthrough

1. The synthetic state gives the attacker one credit at `0.5` credits/token, displaying two tokens.
2. `transfer` sends three tokens while deducting one credit.
3. The `Proof` event at [output.txt:377](output.txt) captures the over-balance transfer.

## Diagrams

```mermaid
flowchart TD
    A[Fractional creditsPerToken] --> B[balanceOf floors to 2]
    B --> C[transfer three tokens]
    C --> D[creditsDeducted floors to 1]
    D --> E[Invariant violated]
```

## Remediation

Check the exact token balance before credit arithmetic, use a rounding direction that cannot undercharge, and test transfer invariants with property-based fuzzing.

## Fix

**Check the visible token balance before deducting credits.** `transfer` gains one line,
`require(value <= balanceOf(msg.sender), "Transfer greater than balance")`, in place of the
comment above the credit arithmetic. Nothing else changes: the storage layout, the interface
and the credit arithmetic are as before. This is the fix Origin shipped
([origin-dollar PR #412](https://github.com/OriginProtocol/origin-dollar/pull/412), "Add balance check on transfer").

```diff
     function transfer(address to, uint256 value) external returns (bool) {
-        // @> creditsDeducted rounds down instead of checking the token balance first.
+        require(value <= balanceOf(msg.sender), "Transfer greater than balance"); // FIX: check the visible balance first
         uint256 creditsDeducted = value * creditsPerToken / 1e18;
         creditBalances[msg.sender] -= creditsDeducted;
         emit Transfer(msg.sender, to, value);
```

**Why it stops the exploit.** The exploit holds 1 credit at 0.5 credits per token, so
`balanceOf` shows 2 tokens, and it transfers 3. On the original code the floored deduction
(3 × 0.5 = 1.5 → 1 credit) fits the credit balance and the transfer succeeds. With the fix the
transfer first compares 3 with the visible balance of 2 and reverts with
`Transfer greater than balance`; `run()` reverts with it and the holder keeps its 1 credit.

**Provenance.** Trail of Bits recommended checking the balance before the credit arithmetic.
Origin's PR #412 (commit `b948a88`, merged 2020-12-08) added this check to `OUSD.transfer` and
the same check on `_from` to `transferFrom`. The PR does not cite the Trail of Bits finding;
it matches it by content and date. The PoC's `OUSD` has no `transferFrom`, so only the
`transfer` check applies. As in Origin's fix, `creditsDeducted` still rounds down: the check
bounds every transfer by the visible balance, it does not change the rounding direction.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/18213-ousd-allows-users-to-transfer-more-tokens-than-expected-trai.sol](patch/src/test/18213-ousd-allows-users-to-transfer-more-tokens-than-expected-trai.sol);
[test/18213-ousd-allows-users-to-transfer-more-tokens-than-expected-trai_patch.sol](test/18213-ousd-allows-users-to-transfer-more-tokens-than-expected-trai_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: visible balance 2, 3 tokens transferred, 0 credits left |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Transfer greater than balance`; on the same state the holder keeps its 1 credit and a balance of 2 |
| `test_patched_transferUpToBalanceWorks` (functionality) | PASS: 200e18 visible at 0.5 credits/token; 50e18 then 150e18 transfer (25e18 and 75e18 credits deducted), one more token reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed token. "Go to the fix" stops on the three-token transfer that now reverts; the changed `require` is line 19 of the same file (in `OUSD.transfer`), marked in the diff, because the
`OUSD` that `run()` creates has no source view of its own.

## How to reproduce

```bash
cd evm-hack-registry/18213-ousd-allows-users-to-transfer-more-tokens-than-expected-trai_exp
forge test -vvvvv
```

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/18213-ousd-allows-users-to-transfer-more-tokens-than-expected-trai.md)
- [Trail of Bits Origin Dollar review](https://github.com/trailofbits/publications/blob/master/reviews/OriginDollar.pdf)
- [Synthetic test](test/18213-ousd-allows-users-to-transfer-more-tokens-than-expected-trai.sol)

*Reference: https://github.com/trailofbits/publications/blob/master/reviews/OriginDollar.pdf*
