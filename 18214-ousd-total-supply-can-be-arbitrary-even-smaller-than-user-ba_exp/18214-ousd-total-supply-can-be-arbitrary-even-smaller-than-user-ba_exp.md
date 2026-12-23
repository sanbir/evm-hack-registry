# OUSD total supply can fall below user balances — broken rebasing invariant

> **Vulnerability classes:** vuln/logic/wrong-condition · vuln/arithmetic/rounding
>
> **Reproduction:** self-contained synthetic Foundry reduction; see [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/18214-ousd-total-supply-can-be-arbitrary-even-smaller-than-user-ba.md -->
<!-- date: 2021-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | ERC-20 supply accounting becomes inconsistent and can understate claims |
| **Vulnerable contract** | `OUSD.changeSupply` / rebase opt-out accounting |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `OUSD` via `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2021-01 |
| **Compiler** | `solc 0.8.24` (synthetic) |
| **Bug class** | Supply update does not reconcile non-rebasing balances |

## TL;DR

An opted-out account keeps its balance while `changeSupply` lowers the aggregate total. The common `balanceOf(x) <= totalSupply()` invariant is immediately false.

## Background

OUSD exposes non-rebasing accounts. The report warns that global supply changes must account for these fixed balances; this PoC isolates the invariant break.

## The vulnerable code

```solidity
totalSupply = newSupply; // @> account balances are not reconciled
```

## Root cause

The supply setter permits an arbitrary lower value without checking the sum of opted-out balances.

## Preconditions

- An account has opted out of rebasing.
- A privileged supply change can lower total supply.

## Attack walkthrough

1. `Exploit` mints a 100-token fixed balance and opts out.
2. `changeSupply(1)` lowers global supply.
3. The `Proof` event at [output.txt:380](output.txt) shows balance `100` versus supply `1`.

## Diagrams

```mermaid
flowchart TD
    A[Opted-out balance is 100] --> B[change supply to one]
    B --> C[Balance remains 100]
    C --> D[totalSupply = 1]
```

## Remediation

Preserve the supply/balance invariant during rebases, explicitly account for non-rebasing balances, and reject any target supply below outstanding balances.

## Fix

**Track the opted-out supply and refuse a total supply below it.** The reduced OUSD gains
`nonRebasingSupply`, the total of the fixed balances of opted-out accounts. `rebaseOptOut` adds the
caller's balance to it (once per account), a mint to an opted-out account adds the minted amount, and
`changeSupply` requires the new supply to be at least that total. One storage variable is appended
after `totalSupply`; the rest of the layout is unchanged, and the only interface addition is the
`nonRebasingSupply` getter. This is the accounting OUSD itself uses, as of
[commit 153bd8a](https://github.com/OriginProtocol/origin-dollar/commit/153bd8a2dd3dc7b2ba6e0f48c075af3f78588152),
the change Trail of Bits' fix log lists for this finding.

```diff
     uint256 public totalSupply;
+    uint256 public nonRebasingSupply; // FIX: total of the fixed (opted-out) balances, as in OUSD
 
     function mint(address to, uint256 amount) external {
         balanceOf[to] += amount;
         totalSupply += amount;
+        if (nonRebasing[to]) nonRebasingSupply += amount; // FIX: minting to an opted-out account grows the fixed total
     }
 
-    function rebaseOptOut() external { nonRebasing[msg.sender] = true; }
+    function rebaseOptOut() external {
+        require(!nonRebasing[msg.sender], "Account has not opted in"); // FIX: count each balance once
+        nonRebasing[msg.sender] = true;
+        nonRebasingSupply += balanceOf[msg.sender]; // FIX: the opted-out balance is now fixed
+    }
 
     function changeSupply(uint256 newSupply) external {
-        // @> Supply changes without adjusting opted-out account balances.
+        // FIX: only the rebasing part (newSupply - nonRebasingSupply) can be rescaled, so the
+        // supply can never be set below the fixed balances of opted-out accounts.
+        require(newSupply >= nonRebasingSupply, "Supply below non-rebasing balances");
         totalSupply = newSupply;
     }
```

**Why it stops the exploit.** The run mints 100 tokens to itself, opts out, and calls
`changeSupply(1)`. With the fix, opting out records the 100 fixed tokens in `nonRebasingSupply`, so the
supply cut to 1 reverts with `Supply below non-rebasing balances`. The whole run is rolled back before
the `Proof` event. Replaying the same three steps on a patched token leaves `totalSupply` at 100 with
the opted-out balance at 100, so `balanceOf(x) <= totalSupply()` still holds.

**Provenance.** Trail of Bits' fix log marks TOB-OUSD-023 as *partially fixed* (commits 153bd8a and
[a0d61d3](https://github.com/OriginProtocol/origin-dollar/commit/a0d61d3eda486415d9a6901278f1a08e7379a8eb)).
In OUSD, `rebaseOptOut` and `_mint` keep `nonRebasingSupply` current, and `changeSupply` rescales
only `_totalSupply.sub(nonRebasingSupply)`, so SafeMath reverts when the new supply is below the
opted-out total. Commit 153bd8a also recomputes `_totalSupply` as the rebasing supply plus
`nonRebasingSupply`; a0d61d3 only adds a NatSpec note that the sum of balances can exceed
`totalSupply` (a rounding effect of the rebasing design). Trail of Bits accepted that as the remaining
risk. The PoC's reduced OUSD has no `nonRebasingSupply` at all, so the patch adds the counter as OUSD
maintains it, including OUSD's `Account has not opted in` check so a balance is counted only once. The
SafeMath underflow becomes an explicit `require` with a reason string. OUSD's recomputation step has no
effect in this model: it stores balances directly and does not rescale rebasing accounts.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/18214-ousd-total-supply-can-be-arbitrary-even-smaller-than-user-ba.sol](patch/src/test/18214-ousd-total-supply-can-be-arbitrary-even-smaller-than-user-ba.sol);
[test/18214-ousd-total-supply-can-be-arbitrary-even-smaller-than-user-ba_patch.sol](test/18214-ousd-total-supply-can-be-arbitrary-even-smaller-than-user-ba_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `Proof` shows an opted-out balance of 100 against a total supply of 1 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `Supply below non-rebasing balances`; replayed on a patched token, `changeSupply(1)` reverts and `totalSupply` stays 100 with the balance at 100 |
| `test_patched_supplyChangesAboveFixedBalancesStillWork` (functionality) | PASS: supply raised to 300 with no opted-out accounts; opt-out records 100 and a second opt-out reverts; a mint of 20 to the opted-out account brings the fixed total to 120; the supply can be cut to exactly 120 but not to 119, then raised to 500 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed token. "Go to the fix" stops on the `changeSupply(1)` call that now reverts. The token that `run()`
creates has no source view of its own, so the new check is the `require` on line 25 of the same file,
marked as added in the Source pane above that call.

## How to reproduce

```bash
cd evm-hack-registry/18214-ousd-total-supply-can-be-arbitrary-even-smaller-than-user-ba_exp
forge test -vvvvv
```

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/18214-ousd-total-supply-can-be-arbitrary-even-smaller-than-user-ba.md)
- [Trail of Bits Origin Dollar review](https://github.com/trailofbits/publications/blob/master/reviews/OriginDollar.pdf)
- [Synthetic test](test/18214-ousd-total-supply-can-be-arbitrary-even-smaller-than-user-ba.sol)

*Reference: https://github.com/trailofbits/publications/blob/master/reviews/OriginDollar.pdf*
