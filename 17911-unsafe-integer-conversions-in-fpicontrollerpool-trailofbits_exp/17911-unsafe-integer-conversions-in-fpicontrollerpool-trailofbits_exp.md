# FPIControllerPool casts a full-width FRAX amount to -1000e18 and mints 10,001,000 FPI

> **Vulnerability classes:** vuln/arithmetic/overflow · vuln/logic/missing-check · vuln/logic/fee-calculation
>
> **Reproduction:** self-contained synthetic Foundry reduction; see [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/17911-unsafe-integer-conversions-in-fpicontrollerpool-trailofbits.md -->
<!-- date: 2022-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 10,001,000 FPI minted. True FRAX moved is 2^256 - 1000e18. The cast stores -1000e18 |
| **Vulnerable contract** | `FPIControllerPool.giveFRAXToAMO` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2022-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Unsafe `uint256` to `int256` conversion |

## TL;DR

`giveFRAXToAMO` does `int256 frax_amount_i256 = int256(frax_amount)` and then checks that value against `frax_borrow_cap`. The input `2^256 - 1000e18` (`115792089237316195423570985008687907853269984665640564038457584007913129639936`) becomes `-1000e18`. The 10,000,000e18 cap still passes, the AMO receives the full-width FRAX, and `mintFPI` treats the negative debt as spare capacity. It mints `10,001,000e18` FPI. Keeping the amount in `uint256` records the true width and mints 0.

## Background

Trail of Bits reviewed FraxSwap, FPIController, and FraxLend from 25 April to 5 May 2022 (Gustavo Grieco). The published PDF is dated 3 August 2022. `FPIControllerPool.giveFRAXToAMO` lends FRAX to an AMO and accounts the loan as an `int256` so the borrow cap can be a signed sum. Solidity's `int256(uint256)` does not revert. Any value above `2^255 - 1` is a negative `int256`. The current `frax-solidity` master adds `require(frax_amount <= (2**255 - 1))` before the cast. This reduction is the pre-check body quoted in the report.

## The vulnerable code

```solidity
int256 frax_amount_i256 = int256(frax_amount);
require((frax_borrowed_sum + frax_amount_i256) <= frax_borrow_cap, "Borrow cap");
frax_borrowed_balances[destination_amo] += frax_amount_i256;
frax_borrowed_sum += frax_amount_i256;
frax.transfer(destination_amo, frax_amount);
```

`mintFPI` then mints `uint256(frax_borrow_cap - frax_borrowed_sum)`.

## Root cause

The cast keeps 256 bits but interprets the high bit as a sign. `2^256 - 1000e18` and `-1000e18` are the same bit pattern. The cap check and the later mint use the signed reading. The token transfer uses the original `uint256`.

## Preconditions

- The caller is an approved AMO. The report's caller is governance; the cast is what defeats the cap.
- `frax_borrow_cap` is `10_000_000e18`, matching the contract's initial cap.
- The pool holds the full-width FRAX balance so the transfer can succeed.

## Attack walkthrough

1. The true amount is `type(uint256).max - 1000 ether + 1` = `115792089237316195423570985008687907853269984665640564038457584007913129639936` ([output.txt](output.txt)).
2. `giveFRAXToAMO` casts it. `truncatedCast` is `-1000 ether` (`-1000000000000000000000`).
3. `0 + (-1000e18) <= 10_000_000e18`, so the cap require passes.
4. `borrowed_sum` is stored as `-1000e18`. `transfer` still moves the true amount to the AMO.
5. `mintFPI` computes `10_000_000e18 - (-1000e18) = 10_001_000e18` and mints that FPI (`10001000000000000000000000` wei).
6. Control `giveFullWidth` records the same integer as a `uint256`. It is above the cap, so the mint is 0 and the FRAX stays in the pool.

## Diagrams

```mermaid
flowchart TD
    Fund["Pool holds 2^256 minus 1000e18 FRAX"] --> Cast["int256 cast reads that amount as -1000e18"]
    Cast --> Cap["Borrow cap of 10000000e18 still passes"]
    Cap --> Send["AMO receives the full-width FRAX"]
    Send --> Mint["mintFPI issues 10001000 FPI of spare"]
    Mint --> Keep["uint256 control records the true width and mints 0"]
```

## Impact

The AMO receives the true FRAX amount and also 10,001,000 FPI. The truncated accounting entry is -1,000 FRAX, not the true width. A full-width cap check mints 0 FPI and does not release the FRAX.

## Remediation

Require `frax_amount <= uint256(type(int256).max)` before the cast, which is the check now present on `frax-solidity` master. Apply the same bound in `receiveFRAXFromAMO` and in `price_info` before `int256(...)`.

## Fix

**Reject FRAX amounts above 2^255 - 1 before the int256 cast.** `giveFRAXToAMO` now requires
`frax_amount <= (2**255 - 1)` before `int256(frax_amount)`. This is the check Frax shipped after
the review ([frax-solidity commit d59e7b6](https://github.com/FraxFinance/frax-solidity/commit/d59e7b61ca9adf8d169aa0f7024d985410a013db)).
The new line replaces the comment above the cast, so no line numbers move. The storage layout and
the interface do not change.

```diff
     function giveFRAXToAMO(address destination_amo, uint256 frax_amount) external {
         require(amos[destination_amo], "Invalid AMO");
-        // @> VULN: int256(frax_amount) wraps above 2^255-1, so a full-width transfer is accounted as a small negative
+        require(frax_amount <= (2**255 - 1), "int256 overflow"); // FIX: reject amounts the int256 cast would wrap
         int256 frax_amount_i256 = int256(frax_amount);
         require((frax_borrowed_sum + frax_amount_i256) <= frax_borrow_cap, "Borrow cap");
         frax_borrowed_balances[destination_amo] += frax_amount_i256;
```

**Why it stops the exploit.** The attack needs `int256(frax_amount)` to turn `2^256 - 1000e18`
into `-1000e18`, so the borrow cap passes and `mintFPI` sees 10,001,000e18 of spare capacity.
The amount is above `2^255 - 1`, so the call now reverts with `int256 overflow` before the cast.
The revert unwinds the whole `run()`. No debt is booked, the AMO receives no FRAX, `mintFPI` never
runs, and the FPI total supply stays 0 instead of 10,001,000e18. Every amount that fits in an
`int256` behaves as before, and the borrow cap still stops it.

**Provenance.** Trail of Bits (TOB-FRAXFPI-4) recommended checking the result of each explicit
integer conversion. Frax commit d59e7b6 (11 May 2022) added the same
`require(frax_amount <= (2**255 - 1), "int256 overflow")` to `giveFRAXToAMO` and
`receiveFRAXFromAMO`, and range checks on the new cap in `setFraxBorrowCap`. This PoC's pool has
only `giveFRAXToAMO`, so the patch adopts that one line. The Remediation section above also lists
`price_info`. That commit did not change `price_info`, and the current master still has the
unchecked casts there.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/17911-unsafe-integer-conversions-in-fpicontrollerpool-trailofbits.sol](patch/src/test/17911-unsafe-integer-conversions-in-fpicontrollerpool-trailofbits.sol);
[test/17911-unsafe-integer-conversions-in-fpicontrollerpool-trailofbits_patch.sol](test/17911-unsafe-integer-conversions-in-fpicontrollerpool-trailofbits_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_truncated_cast_mints_spare_fpi` (control, original code) | PASS: cast is -1000e18, 10,001,000e18 FPI minted, AMO holds the full-width FRAX |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `int256 overflow`; FPI total supply 0, borrowed sum 0, AMO holds no FRAX |
| `test_patched_honestLoanAndMintStillWork` (functionality) | PASS: a 1,000 FRAX loan books +1000e18 of debt and `mintFPI` mints 9,999,000e18 FPI |
| `test_patched_boundaryAtInt256Max` (functionality) | PASS: `2^255 - 1` passes the new check and is stopped by `Borrow cap`; `2^255` reverts with `int256 overflow` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pool. "Go to the fix" stops on the new bound check in `giveFRAXToAMO`, which reverts.

## Sources

- AuditVault finding: [17911-unsafe-integer-conversions-in-fpicontrollerpool-trailofbits](https://github.com/Auditware/AuditVault/blob/main/findings/17911-unsafe-integer-conversions-in-fpicontrollerpool-trailofbits.md)
- Trail of Bits, Frax Finance Security Assessment, 3 August 2022: https://github.com/trailofbits/publications/blob/master/reviews/FraxQ22022.pdf
- `FraxFinance/frax-solidity` `src/hardhat/contracts/FPI/FPIControllerPool.sol` `giveFRAXToAMO`. Master already contains the `int256 overflow` require; the reduction uses the unchecked cast quoted in the report.
