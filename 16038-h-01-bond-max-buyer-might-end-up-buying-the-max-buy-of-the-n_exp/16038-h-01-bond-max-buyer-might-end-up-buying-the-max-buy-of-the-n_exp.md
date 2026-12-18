# Mute.Io — Bond max-buyer might end up buying the max buy of the next epoch

> **Reproduction:** self-contained Foundry PoC (forge-std only) — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/16038-h-01-bond-max-buyer-might-end-up-buying-the-max-buy-of-the-n.md -->
<!-- date: 2023-03 -->

**AuditVault taxonomy:** lang/solidity · platform/code4rena · severity/high · sector/dex · genome: wrong-condition · direct-drain

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — max_buy after epoch flip purchases full next-epoch allocation at worse price |
| **Protocol** | Mute.Io |
| **Bug class** | `max_buy` uses live `maxPurchaseAmount()` with no epoch pin |
| **Finding** | Code4rena 2023-03-mute H-01 · #16038 |
| **Report** | https://code4rena.com/reports/2023-03-mute |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/16038-h-01-bond-max-buyer-might-end-up-buying-the-max-buy-of-the-n.md) |
| **Status** | Audit finding — reproduced as a standalone local synthetic |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

`deposit(..., max_buy=true)` ignores the caller's intended epoch and always takes the current epoch's remaining max. If the epoch rolls before inclusion, the buyer silently purchases the entire next epoch.

**HARM:** victim intended 1 wad remainder, received full 100 wad next-epoch max payout.

---

## Root cause

No epoch-id check on the max_buy path.

## Preconditions

Near-exhausted epoch; concurrent fill or frontrun rolls epoch before victim's max_buy lands.

## Attack walkthrough

Seed 99% filled → attacker max_buy exhausts remainder → victim max_buy takes full next epoch.

## Diagrams

```mermaid
flowchart TD
    A["Epoch 0: 1 wad left"] --> B["Victim intends max_buy of 1"]
    A --> C["Attacker max_buy exhausts epoch"]
    C --> D["Epoch 1 starts full"]
    B --> E["Victim max_buy lands"]
    D --> E
    E --> F["Buys full 100 wad next epoch"]
```

## Impact

Users over-purchase bonds at worse pricing than intended when epochs roll mid-flight.

## Fix

**Pin a max buy to the epoch the buyer expects.** With `max_buy = true`, `deposit()` now reads
`value` as the epoch the caller expects to buy from and reverts with `Epoch changed` if the
bond has moved on. The max-buy branch used to overwrite `value` without reading it, so the
external interface stays the same. The normal-buy path and the storage layout do not change.

```diff
-     *  @param value uint
+     *  @param value uint (max_buy: the epoch the caller expects to buy from)
      *  @param _depositor address
      *  @param max_buy bool
      */
     function deposit(uint256 value, address _depositor, bool max_buy) external returns (uint256) {
         // amount of mute tokens
         uint256 payout = payoutFor(value);
         if (max_buy == true) {
-            value = maxPurchaseAmount(); // @> VULN: no epoch pin — silently uses whatever the current epoch's remaining max is
-            payout = maxDeposit(); // FIX: require(userEpoch == epoch) or pass expectedEpoch
+            require(value == epoch, "Epoch changed"); // FIX: a max buy is pinned to the epoch the caller saw
+            value = maxPurchaseAmount();
+            payout = maxDeposit();
         } else {
```

**Why it stops the exploit.** The victim's max buy was meant for the last 1 wad of epoch 0
and passes `value = 0`. The frontrunning max buy also names epoch 0, so its check passes. It
buys the 1 wad remainder and rolls the bond to epoch 1. When the victim's call lands, `epoch`
is 1, `require(value == epoch)` fails, and the call reverts with `Epoch changed`. It never
reaches the 100 wad `maxPurchaseAmount()` of epoch 1. In the PoC both purchases run inside one
`run()`, so the revert unwinds the whole call: nothing is bought and the bond stays in epoch 0.
Run as separate transactions, the frontrunner keeps its 1 wad, the victim keeps all its LP and
epoch 1 stays untouched.

**Provenance.** The Code4rena report's recommendation: require the caller to name the epoch on
a max buy, and revert if it no longer matches the current epoch. Mute confirmed the finding
([findings #25](https://github.com/code-423n4/2023-03-mute-findings/issues/25)). The thread
links no fix commit, and the `muteio/mute-switch-core` repository is not publicly reachable,
so this patch implements the recommendation itself. The report also suggests splitting
`deposit()` into separate normal-buy and max-buy functions, with the epoch as an argument of
the max-buy one. The patch passes the epoch in the existing `value` argument instead, which
keeps the external interface. Both versions refuse a stale max buy in the same way.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/16038-h-01-bond-max-buyer-might-end-up-buying-the-max-buy-of-the-n.sol](patch/src/test/16038-h-01-bond-max-buyer-might-end-up-buying-the-max-buy-of-the-n.sol);
[test/16038-h-01-bond-max-buyer-might-end-up-buying-the-max-buy-of-the-n_patch.sol](test/16038-h-01-bond-max-buyer-might-end-up-buying-the-max-buy-of-the-n_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the victim's max buy pays out 100 wad of epoch 1 instead of the intended 1 wad |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Epoch changed`; no MUTE minted, bond still in epoch 0 |
| `test_patched_staleMaxBuyRevertsAfterEpochRoll` | PASS: frontrunner buys the 1 wad remainder (epoch rolls to 1); the victim's epoch-0 max buy reverts, the victim keeps its 100 LP, epoch 1 keeps its full 100 wad |
| `test_patched_maxBuyForCurrentEpochWorks` | PASS: a max buy naming epoch 0 buys exactly 1 wad; one naming epoch 1 then buys 100 wad |
| `test_patched_normalBuyStillWorks` | PASS: a 5 LP normal buy pays 5 MUTE; a buy below the minimum still reverts with `Bond too small` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed bond. "Go to the fix" stops on the epoch check that rejects the
victim's late max buy.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/16038-h-01-bond-max-buyer-might-end-up-buying-the-max-buy-of-the-n.md)
- Report: https://code4rena.com/reports/2023-03-mute
- Reduced source provenance: github.com/code-423n4/2023-03-mute@4d8b13a contracts/bonds/MuteBond.sol
