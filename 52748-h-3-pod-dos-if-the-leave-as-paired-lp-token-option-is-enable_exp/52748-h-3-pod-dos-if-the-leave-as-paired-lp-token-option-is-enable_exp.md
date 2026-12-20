# Peapods: leave-as-paired fees revert debond and lock the bonded PEAS

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/wrong-condition

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/52748-h-3-pod-dos-if-the-leave-as-paired-lp-token-option-is-enable.md -->
<!-- date: 2025-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 100 PEAS stuck in the pod |
| **Vulnerable contract** | `TokenRewards._depositRewards` |
| **Attacker EOA** | `0x5274800000000000000000000000000000000001` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Paired-token deposit reverts with "R" when `totalShares` is 0 |

## TL;DR

`LEAVE_AS_PAIRED_LP_TOKEN` makes `depositFromPairedLpToken` deposit DAI instead of swapping it for the rewards token. `_depositRewards` then requires the token to be the rewards token whenever nobody has staked. `debond` calls that path once the pod has fees and the pool has liquidity, so the call reverts and the bonded PEAS never move. Burning the paired token when `totalShares` is 0 lets debond return the 100 PEAS.

## Background

Sherlock's January 2025 Peapods Finance contest, issue 175, reported by fibonacci and TessKimy. Staking and debonding both run the fee path, and a Uniswap V2 pool keeps a dust balance after the first mint, so the revert does not clear itself.

## The vulnerable code

```solidity
if (LEAVE_AS_PAIRED_LP_TOKEN) {
    _depositRewards(PAIRED_LP_TOKEN, _amountTkn);
    return;
}
if (totalShares == 0) {
    if (!burnWhenNoStakers) {
        // @> VULN: paired-lp fees revert while nobody is staked, so debond cannot finish
        require(_token == rewardsToken, "R");
    }
}
```

## Root cause

The leave-as-paired branch deposits a token that is not `rewardsToken`, and the zero-staker branch only accepts `rewardsToken`.

## Preconditions

- `LEAVE_AS_PAIRED_LP_TOKEN` is true and the paired token is not the rewards token.
- `totalShares` is 0.
- The pod holds fee tokens and the pool's paired balance is nonzero.

## Attack walkthrough

1. Bond 100 PEAS. The pod holds them.
2. The pool receives 1 DAI and the pod receives 10 DAI of fees.
3. `debond` sees the option, the pool balance, and the fees, and calls `depositFromPairedLpToken`.
4. `_depositRewards` hits `require(_token == rewardsToken)` and reverts with "R".
5. The bond record and the 100 PEAS stay on the pod.
6. The control burns the paired token instead of reverting. `debond` returns the 100 PEAS.

## Diagrams

```mermaid
flowchart TD
    A["100 PEAS is bonded"] --> B["Fees and pool liquidity are present"]
    B --> C["debond deposits the paired token"]
    C --> D["VULN require reverts because nobody is staked"]
    D --> E["The bond is not cleared"]
    E --> F["100 PEAS stays in the pod"]
```

## Fix

**Burn any reward token when nobody is staked.** `_depositRewards` no longer requires
`_token == rewardsToken` when `totalShares` is 0. A leave-as-paired DAI deposit is sent to
`0xdead` instead of reverting with `R`. Storage layout and the external interface are unchanged.
The PoC's `burnWhenNoStakers` constructor flag is left in place so `Exploit` still deploys, and
is no longer consulted. This is the fix Peapods shipped
([commit b78912e](https://github.com/peapodsfinance/contracts/commit/b78912e67cb6a6e99221be33964e59d0429c1d7d)).

```diff
         if (totalShares == 0) {
-            if (!burnWhenNoStakers) {
-                // @> VULN: paired-lp fees revert while nobody is staked, so debond cannot finish
-                require(_token == rewardsToken, "R");
-            }
+            // FIX: burn any token when nobody is staked (Peapods dropped require(_token == rewardsToken, "R"))
             if (_token == rewardsToken) {
                 _burnRewards(_amountTotal);
             } else {
```

**Why it stops the exploit.** `debond` still deposits the pod's 10 DAI of fees while
`totalShares` is 0. The old `require(_token == rewardsToken)` is gone, so those 10 DAI go to
`0xdead` and `_depositRewards` returns. `debond` then clears the bond and transfers the 100 PEAS
back. The exploit's `require(debondReverted)` fails with `debond`, `run()` reverts, and the
Playground profit is 0. Replaying the same bond, fee, and debond steps on the patched contracts
returns the 100 PEAS, leaves the pod empty, and burns the 10 DAI.

**Provenance.** Sherlock issue 175 recommended requiring stakers before the deposit, or burning
`PAIRED_LP_TOKEN` the way `rewardsToken` deposits already were. Peapods shipped the burn in
commit b78912e (PR #47): `_depositRewards` drops the `rewardsToken` check and burns whatever
token was deposited when `totalShares == 0`. The same commit also sends unburnable tokens to the
protocol owner instead of `0xdead`; this patch adopts only the zero-staker change that removes
the revert.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/52748-h-3-pod-dos-if-the-leave-as-paired-lp-token-option-is-enable.sol](patch/src/test/52748-h-3-pod-dos-if-the-leave-as-paired-lp-token-option-is-enable.sol);
[test/52748-h-3-pod-dos-if-the-leave-as-paired-lp-token-option-is-enable_patch.sol](test/52748-h-3-pod-dos-if-the-leave-as-paired-lp-token-option-is-enable_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_debond_reverts_and_peas_stay_in_the_pod` (control, original code) | PASS: `debond` reverts, 100 PEAS stay on the pod, bond record remains |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `debond`; replay returns 100 PEAS, pod holds 0, 10 DAI burned |
| `test_patched_debondReturnsPeasWhenNobodyIsStaked` (functionality) | PASS: bond and debond succeed with nobody staked; 100 PEAS returned, 10 DAI burned |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed `TokenRewards`. "Go to the fix" stops on the transfer that burns the
paired DAI when nobody is staked.
