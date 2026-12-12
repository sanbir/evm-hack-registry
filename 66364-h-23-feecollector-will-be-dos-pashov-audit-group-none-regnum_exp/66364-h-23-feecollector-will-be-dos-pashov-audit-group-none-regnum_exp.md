# Regnum Aurum: a fake NFT target books 500 RAAC of fees and traps the real 100

> **Vulnerability classes:** `vuln/dos/frozen-funds` · `vuln/logic/fee-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66364-h-23-feecollector-will-be-dos-pashov-audit-group-none-regnum.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 100 RAAC stuck in `FeeCollector` |
| **Vulnerable contract** | `FeeCollector.claimNFTUnderlying` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Fee buckets credited from an unchecked target call |

## TL;DR

`claimNFTUnderlying` calls `target.withdrawUnderlying` and, if the call does not revert, adds `amount` to the fee buckets. A fake pool returns success and sends no tokens. A 1000 RAAC claim books 500 RAAC for the treasury. The collector only holds 100 real RAAC, so `distribute` reverts and those 100 cannot leave. The control requires the balance to rise by `amount`, rejects the fake target, and pays the 100 out.

## Background

Pashov Audit Group's Regnum Aurum review of 2025-05-06, finding H-23. `claimNFTUnderlying` is permissionless aside from the pause and reentrancy guards. The low-level call ignores return data. Fee shares are 50 percent treasury, 20 percent repair, 10 percent burn, 10 percent veRAAC, 5 percent corp, and 5 percent other.

## The vulnerable code

```solidity
(bool success,) = target.call(
    abi.encodeWithSelector(bytes4(keccak256("withdrawUnderlying(address,address,uint256)")), token, address(this), amount)
);
if (!success) revert ClaimCollectorUnderlyingFailed();
// @> VULN: treasuryAmount is credited even though the target transferred no tokens
collectedFee.treasuryAmount += treasuryAmount;
```

## Root cause

Success of the call is treated as delivery of `amount`. A contract that implements the selector and transfers nothing still inflates every fee bucket. Distribution then asks for more tokens than the contract holds.

## Preconditions

- The token is supported and the lending fee type sums to 100 percent.
- 100 RAAC of real fees have been pulled into the collector.
- Anyone can pass an arbitrary `target` and a non-zero `amount`.

## Attack walkthrough

1. 100 RAAC is minted and approved to the collector.
2. `receiveFees` pulls that 100. The books are still zero.
3. `claimNFTUnderlying` aims 1000 RAAC at the fake pool.
4. The fake pool returns true. The RAAC balance stays 100.
5. `treasuryAmount` becomes 500.
6. `distribute` tries to send 500 and reverts.
7. The 100 RAAC is still on the collector.

## Diagrams

```mermaid
flowchart TD
    A["100 real RAAC sits on FeeCollector"] --> B["claimNFTUnderlying targets a fake pool for 1000"]
    B --> C["Fake withdrawUnderlying returns success and sends 0"]
    C --> D["VULN credits treasuryAmount by 500"]
    D --> E["distribute asks for 500 and reverts"]
    E --> F["The 100 RAAC cannot leave"]
    B --> G["Control requires the balance to rise by amount"]
    G --> H["Control pays the 100 out"]
```

## Impact

FeeCollector holds 100 RAAC and a treasury payable of 500 RAAC. The payout reverts, so the real fees are frozen. The control rejects the fake claim and transfers the 100 RAAC to the treasury.

## Remediation

After the call, require `balanceOf(address(this))` to increase by `amount`, and allow only known pool targets. Do not credit a bucket for tokens that did not arrive.

## Fix

**Book claimed fees only after the tokens have arrived.** `claimNFTUnderlying` reads the
collector's token balance before calling `target` and reverts with the existing
`ClaimCollectorUnderlyingFailed` error unless the balance rose by at least `amount`. Two blank
lines become these two statements, so no other line moves; the storage layout, the interface and
the errors are unchanged.

```diff
         if (!isTokenSupported[token]) revert TokenNotSupported();
         if (amount == 0) revert InvalidFeeAmount();
-
+        uint256 balanceBefore = Token(token).balanceOf(address(this)); // FIX: measure what the target really sends
         (bool success,) = target.call(
             abi.encodeWithSelector(bytes4(keccak256("withdrawUnderlying(address,address,uint256)")), token, address(this), amount)
         );
 
         if (!success) revert ClaimCollectorUnderlyingFailed();
-
+        if (Token(token).balanceOf(address(this)) < balanceBefore + amount) revert ClaimCollectorUnderlyingFailed(); // FIX: book only tokens that arrived
         _updateCollectedFees(token, feeType, amount);
```

**Why it stops the exploit.** The attack relies on the fake pool's empty success being taken as
delivery of 1000 RAAC. With the fix the collector sees its balance still at 100 after the call,
short of 1100, so the claim reverts before `_updateCollectedFees` books 500 RAAC for the treasury.
`run()` reverts with `ClaimCollectorUnderlyingFailed`: no fee bucket is inflated and the
collector never owes more than it holds. Repeating the call to push a bucket toward overflow (the
finding's other impact) fails the same way, since every credit now needs real tokens.

**Provenance.** Pashov's recommendation for H-23 is a sanity check on the input `target`; no fix
commit or fix log is published for this finding. The patch checks what the target actually did,
which is what the Remediation above and the PoC's own `FeeCollectorFixed` control describe. A
target allowlist was not used: in this PoC the `Exploit` deploys the `FeeCollector`, so a
deployer-managed list would be managed by the attacker, and the balance check holds no matter who
deploys the collector.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66364-h-23-feecollector-will-be-dos-pashov-audit-group-none-regnum.sol](patch/src/test/66364-h-23-feecollector-will-be-dos-pashov-audit-group-none-regnum.sol);
[test/66364-h-23-feecollector-will-be-dos-pashov-audit-group-none-regnum_patch.sol](test/66364-h-23-feecollector-will-be-dos-pashov-audit-group-none-regnum_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_inflated_fees_lock_100_raac` (control, original code) | PASS: collector holds 100 RAAC, treasury booked 500, `distribute` reverts |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `ClaimCollectorUnderlyingFailed`; treasury book 0, nothing stuck |
| `test_patched_fakeClaimRefusedRealFeesFlow` (functionality) | PASS: with 100 real RAAC held, the 1000 fake claim is refused and books 0; an honest 100 RAAC claim then books 50 for the treasury and `distribute` pays it |
| `test_patched_honestPoolClaimsShortPoolRefused` (functionality) | PASS: a pool sending a tenth of 1000 is refused; an honest pool's 1000 RAAC claim books 500 and `distribute` pays 500 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the balance check that refuses the
fake pool's claim.

## How to reproduce

```bash
cd 66364-h-23-feecollector-will-be-dos-pashov-audit-group-none-regnum_exp
forge test -vv
```

`test_exploit_inflated_fees_lock_100_raac` asserts a 100 RAAC balance, a 500 treasury book, and a reverted distribute. `test_control_balance_check_lets_real_fees_distribute` asserts the fake claim reverts and the 100 is paid. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66364-h-23-feecollector-will-be-dos-pashov-audit-group-none-regnum.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-05-06.md
