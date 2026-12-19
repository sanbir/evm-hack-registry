# Cork: repurchase pulls RA and does not lock it

> **Vulnerability classes:** `vuln/logic/state-update` · `vuln/dos/frozen-funds`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41479-h-5-incoming-redemption-assets-not-being-tracked-when-repurc.md -->
<!-- date: 2024-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 RA stuck in the PSM. The CT redemption pays 0 |
| **Vulnerable contract** | `Psm.repurchase` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Incoming RA transferred without increasing locked |

## TL;DR

Deposit uses `lockFrom`, which increases `locked` and pulls RA. Repurchase uses `lockUnchecked`, which only pulls RA. After a DS plus PA redeem has brought `locked` back to 0, a 1000 RA repurchase leaves the tokens in the contract and `locked` at 0. At expiry, `separateLiquidity` archives 0. Redeeming the cover token pays nothing. Calling `lockFrom` from repurchase archives the 1000 RA and pays it to the CT holder.

## Background

Sherlock's August 2024 Cork contest, issue 126, reported by dimulski and several others. `PsmLib.repurchase` transfers redemption assets with `lockUnchecked` instead of `lockFrom`. After expiry, `_separateLiquidity` archives `convertAllToFree()`, which only knows about `locked`. The team fixed it in Cork-Technology/Depeg-swap pull 77.

## The vulnerable code

```solidity
function lockUnchecked(uint256 amount, address from) internal {
    ra.transferFrom(from, address(this), amount); // @> VULN: locked is not increased
}
```

`lockFrom` does `locked += amount` and then the same transfer. `_separateLiquidity` stores `convertAllToFree()` and resets the balances.

## Root cause

The repurchase inflow is a token transfer with no matching write to the variable expiry later treats as the whole RA inventory.

## Preconditions

- A deposit has minted CT and a DS plus PA redeem has returned `locked` to 0 while the CT supply remains.
- The market expiry is this block, so `separateLiquidity` is allowed.
- The user repurchases with 1000 RA.

## Attack walkthrough

1. Deposit locks 1000 RA, mints 1000 CT and 1000 DS.
2. Redeeming DS plus PA unlocks the RA and leaves the CT in place.
3. Repurchase pulls 1000 RA through `lockUnchecked`. `locked` stays 0.
4. `separateLiquidity` archives 0.
5. `redeemWithCt` pays 0. The PSM still holds 1000 RA.

## Diagrams

```mermaid
flowchart TD
    A["Deposit locks 1000 RA and mints CT"] --> B["DS plus PA redeem unlocks the RA"]
    B --> C["VULN repurchase transfers RA and does not lock it"]
    C --> D["Expiry archives locked which is 0"]
    D --> E["CT redemption pays 0"]
    E --> F["1000 RA is stuck in the PSM"]
```

## Impact

The cover-token holder receives none of the RA that was paid in at repurchase. 1000 RA remains in the PSM and is absent from the archive, so no later CT redemption can claim it. The `lockFrom` control archives 1000 RA, pays it out, and leaves the PSM empty.

## Fix

**Lock the RA that repurchase pulls in.** `repurchase` calls `lockFrom` instead of `lockUnchecked`, so the incoming RA is added to `locked` before the transfer. The storage layout and the external interface are unchanged. This is the `lockFrom` call from the fix Cork shipped ([PR 77](https://github.com/Cork-Technology/Depeg-swap/pull/77)). That PR also subtracts a repurchase fee from `locked` when one is charged; this model has no fee, so that subtraction is not in the patch.

```diff
     function repurchase(uint256 amount) external {
-        lockUnchecked(amount, msg.sender);
+        lockFrom(amount, msg.sender); // FIX: incoming RA is added to locked
         require(pa.transfer(msg.sender, amount), "pa out");
         ds.mint(msg.sender, amount);
```

**Why it stops the exploit.** The attack uses a DS plus PA redeem to bring `locked` back to 0, then `repurchase` pulls 1000 RA. Expiry archives only `locked`, so the archive stays 0, `redeemWithCt` pays 0, and the 1000 RA remains in the PSM. With the fix, `locked` is 1000 again, `separateLiquidity` archives 1000 RA, and `redeemWithCt` pays 1000 RA. The run then requires the archive to still be 0 and reverts with `archive missed the repurchase`. The revert rolls the run back: the PSM holds 0 RA and the caller still has the 1000 RA.

**Provenance.** Sherlock issue 126 recommends `lockFrom` instead of `lockUnchecked`. Cork's [PR 77](https://github.com/Cork-Technology/Depeg-swap/pull/77) is the cited fix: `repurchase` calls `lockFrom(amount, buyer)`, then `decLocked(fee)` when a fee is taken, because that fee is spent as AMM liquidity rather than reserved for CT redemption (issue 155). This model charges no fee and has no AMM leg, so the patch is only the `lockFrom` call. `repurchaseFixed` already used that call and is unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/41479-h-5-incoming-redemption-assets-not-being-tracked-when-repurc.sol](patch/src/test/41479-h-5-incoming-redemption-assets-not-being-tracked-when-repurc.sol);
[test/41479-h-5-incoming-redemption-assets-not-being-tracked-when-repurc_patch.sol](test/41479-h-5-incoming-redemption-assets-not-being-tracked-when-repurc_patch.sol)
runs the same `Exploit` against it.

```bash
cd 41479-h-5-incoming-redemption-assets-not-being-tracked-when-repurc_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_ra_stuck` (control, original code) | PASS: archive 0, CT payout 0, 1000 RA stuck in the PSM |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `archive missed the repurchase`; PSM holds 0 RA, caller still has 1000 RA |
| `test_patched_repurchaseLocksRaForCtRedemption` (functionality) | PASS: `repurchase` sets `locked` to 1000, the archive is 1000 RA, the CT redemption pays 1000 RA, and the PSM ends empty |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed PSM. "Go to the fix" stops on `locked += amount` inside `lockFrom`, the addition `repurchase` now reaches.

## How to reproduce

```bash
cd 41479-h-5-incoming-redemption-assets-not-being-tracked-when-repurc_exp
forge test -vv
```

`test_exploit_ra_stuck` asserts a 0 archive, a 0 CT payout, and 1000 RA stuck. `test_control_lockFrom_archives_ra` asserts the full payout. Output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/41479-h-5-incoming-redemption-assets-not-being-tracked-when-repurc.md
- Sherlock issue 126: https://github.com/sherlock-audit/2024-08-cork-protocol-judging/issues/126
- PsmLib repurchase: https://github.com/sherlock-audit/2024-08-cork-protocol/blob/main/Depeg-swap/contracts/libraries/PsmLib.sol
- Fix: https://github.com/Cork-Technology/Depeg-swap/pull/77
