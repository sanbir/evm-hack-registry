# DeGate: a fee-on-transfer deposit is credited in full

> **Vulnerability classes:** `vuln/logic/fee-calculation` · `vuln/access-control/missing-auth`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/17856-token-management-diculties-caused-by-the-addition-of-arbitra.md -->
<!-- date: 2022-11 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Bob is credited 1000 and can withdraw only 800. His full withdrawal reverts |
| **Vulnerable contract** | `DefaultDepositContract.deposit` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · local · 2022-11 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | `needCheckBalance` left false for a permissionlessly registered token |

## TL;DR

Anyone can register a token, and `needCheckBalance` stays false until the owner calls `setCheckBalance`. A 10 percent fee-on-transfer deposit is then credited for the full amount. Alice withdraws that credit. The exchange is left holding 800 against Bob's credit of 1000, so Bob's withdrawal reverts.

## Background

Trail of Bits' DeGate review, November 2022, by Shaun Mirani. The report covers `ExchangeV3.registerToken`, `ExchangeDeposits.deposit`, and `DefaultDepositContract.deposit`. The owner cannot reliably front-run every new token to enable the balance check.

## The vulnerable code

```solidity
bool checkBalance = needCheckBalance[token];
uint256 balanceBefore = checkBalance ? FeeToken(token).balanceOf(address(this)) : 0;
FeeToken(token).transferFrom(from, address(this), uint256(amount));
uint256 balanceAfter = checkBalance ? FeeToken(token).balanceOf(address(this)) : amount; // @> VULN: credits `amount` when the fee token delivered less
```

```diff
- uint256 balanceAfter = checkBalance ? FeeToken(token).balanceOf(address(this)) : amount;
+ uint256 balanceAfter = FeeToken(token).balanceOf(address(this));
```

## Root cause

When the flag is false, `balanceAfter` is the requested amount and `balanceBefore` is 0, so the credit equals `amount` no matter what the token actually delivered.

## Preconditions

- The token takes a 10 percent fee on `transferFrom` and is not on `needCheckBalance`.
- Bob has already deposited 1000 and was credited 1000 while only 900 arrived.
- Alice deposits 1000 and then withdraws her credit.

## Attack walkthrough

1. Bob's earlier deposit left the exchange with 900 tokens and a 1000 credit.
2. Alice deposits 1000. The token burns 100 and delivers 900. She is credited 1000.
3. Alice withdraws 1000. The exchange pays it and has 800 left.
4. Bob's withdrawal of his 1000 credit reverts. Alice is back to the 1000 she started with.

## Diagrams

```mermaid
flowchart TD
    A["Bob deposited 1000 and was credited 1000"] --> B["Alice deposits 1000 of the fee token"]
    B --> C["Token delivers 900 and burns 100"]
    C --> D["VULN balanceAfter equals the requested amount"]
    D --> E["Alice withdraws the credited 1000"]
    E --> F["Exchange holds 800 and Bob's withdrawal reverts"]
```

## Impact

Bob's 1000 credit cannot be paid. The exchange holds 800 of the fee token after Alice's withdrawal. With `setCheckBalance` enabled, the same deposit credits only the 900 that arrived.

## Remediation

Credit the measured balance delta for every token, or refuse tokens that have not been explicitly reviewed and flagged.

## Fix

**Measure the balance change on every deposit, not only on flagged tokens.** `deposit` now reads
`balanceOf(address(this))` before and after `transferFrom` for every token and credits the
difference. Before, it credited the requested `amount` whenever `needCheckBalance` was false.
`needCheckBalance` and `setCheckBalance` stay in place, so the storage layout and the interface
are unchanged.

```diff
         if (!registered[token]) {
             registerToken(token); // permissionless, including via a first deposit
         }
-        bool checkBalance = needCheckBalance[token]; // STORY2
-        uint256 balanceBefore = checkBalance ? FeeToken(token).balanceOf(address(this)) : 0;
+        // FIX: measure every deposit; needCheckBalance cannot be set in time for a token anyone can register
+        uint256 balanceBefore = FeeToken(token).balanceOf(address(this));
         FeeToken(token).transferFrom(from, address(this), uint256(amount)); // STORY3
-        uint256 balanceAfter = checkBalance ? FeeToken(token).balanceOf(address(this)) : amount; // @> VULN: credits `amount` when the fee token delivered less
+        uint256 balanceAfter = FeeToken(token).balanceOf(address(this)); // FIX: credit only what actually arrived
```

**Why it stops the exploit.** The harm comes from credits that exceed the tokens the exchange
holds. With the fix, Bob's deposit made in the exploit's constructor is credited the 900 that
arrived. In `run()`, Alice's 1000 deposit moves the exchange from 900 to 1800, so she is credited
900, not 1000. The run requires the full 1000 credit (`require(credited == CHUNK)`), so it reverts
with `overcredit` and is rolled back. Alice keeps her 1000 and has no credit. The exchange still
holds Bob's 900, and Bob withdraws all of it, which leaves the exchange at 0.

**Provenance.** There is no protocol fix to adopt. Trail of Bits (TOB-DeGate-4) recommends
warning users about the limitation or disallowing arbitrary tokens. DeGate accepted the risk:
the report's Fix Log quotes "We will add a warning about this limitation on front-end". The
`DefaultDepositContract` on the `degate_mainnet` branch of
[degatedev/protocols](https://github.com/degatedev/protocols/blob/degate_mainnet/packages/loopring_v3/contracts/core/impl/DefaultDepositContract.sol)
still credits `amount` when `needCheckBalance` is false. Disallowing arbitrary tokens (an
owner-only `registerToken`) would also block the honest first deposit that registers a token.
The patch therefore removes the root cause: the balance-delta path that the contract already
uses for flagged tokens now runs for every token. This matches the first option under
Remediation above. Note that the one-line diff under "The vulnerable code" above is not enough
on its own. It changes only `balanceAfter`, and with the flag off `balanceBefore` stays 0, so the
whole pool balance (1800) would be credited. Both reads have to change.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/17856-token-management-diculties-caused-by-the-addition-of-arbitra.sol](patch/src/test/17856-token-management-diculties-caused-by-the-addition-of-arbitra.sol).
[test/17856-token-management-diculties-caused-by-the-addition-of-arbitra_patch.sol](test/17856-token-management-diculties-caused-by-the-addition-of-arbitra_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_overcredit_lets_alice_strand_bob` (control, original code) | PASS: exchange holds 800, Bob still credited 1000, his withdrawal reverts |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `overcredit`; Alice has no credit and keeps 1000; Bob withdraws his full 900 credit and the exchange ends at 0 |
| `test_patched_feeTokenDepositsStaySolvent` (functionality) | PASS: an unflagged fee token credits 900 for 1000 sent; Alice cannot withdraw 1000, withdraws her 900, and Bob is paid 900 |
| `test_patched_standardAndFlaggedTokensStillWork` (functionality) | PASS: a fee-free token is credited the full 500 and withdrawn; a token flagged with `setCheckBalance` still credits 900 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed deposit contract. "Go to the fix" stops on the `balanceAfter` read
that now measures what arrived.

## How to reproduce

```bash
cd 17856-token-management-diculties-caused-by-the-addition-of-arbitra_exp
forge test -vv
```

`test_exploit_overcredit_lets_alice_strand_bob` asserts an 800 balance, Bob's 1000 credit, and a reverted withdrawal. `test_control_check_balance_credits_only_what_arrived` asserts a 900 credit. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/17856-token-management-diculties-caused-by-the-addition-of-arbitra.md
- Trail of Bits report: https://github.com/trailofbits/publications/blob/master/reviews/DeGate.pdf
