# DIA — a 100 percent principal share cannot unstake, because WDIA rejects a zero transfer

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/input-validation/boundary

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/57917-wdia-prohibits-zero-transfers-which-will-block-rewards-distr_exp.sol](test/57917-wdia-prohibits-zero-transfers-which-will-block-rewards-distr_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57917-wdia-prohibits-zero-transfers-which-will-block-rewards-distr.md -->
<!-- date: 2025-06 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — unstake reverts and **1,100 WDIA** stays in the pool |
| **Protocol** | DIA `WDIA` and `DIAExternalStaking` |
| **Vulnerable code** | `if (wad == 0) revert ZeroTransferAmount()` on the beneficiary transfer |
| **Bug class** | A zero beneficiary amount reverts the whole unstake |
| **Finding** | MixBytes — DIA Lumina Staking, June 2025 · id 57917 |
| **Report** | [Lumina Staking](https://github.com/mixbytes/audits_public/blob/master/DIA/Lumina%20Staking/README.md#5-wdia-prohibits-zero-transfers-which-will-block-rewards-distribution-to-beneficiary-address-if-100-goes-to-principal-unstaker) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/57917-wdia-prohibits-zero-transfers-which-will-block-rewards-distr.md) |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

A stake with `principalWalletShareBps = 10000` assigns every reward to the principal wallet. Unstaking 1,100 (1,000 principal plus 100 reward) therefore sets `requestedUnstakeRewardAmount` to **0**.

`unstake` still calls `WDIA.transfer` for that 0. WDIA reverts with `ZeroTransferAmount`. The whole call rolls back. The request flag stays set, so the user cannot request again, and the next unstake hits the same zero transfer. **1,100 WDIA** remains in the pool.

`unstakingDuration` is 0, so the request and the unstake are the same block. `run()` does not warp.

## The vulnerable code

```solidity
function transferFrom(address src, address dst, uint256 wad) public returns (bool) {
    // @> VULN: if (wad == 0) revert ZeroTransferAmount()
    if (wad == 0) revert ZeroTransferAmount();
    ...
}

STAKING_TOKEN.transfer(currentStore.beneficiary, currentStore.requestedUnstakeRewardAmount);
```

The principal-wallet reward transfer is guarded with `> 0`. The beneficiary transfer is not. At a 100 percent principal share that amount is 0.

## Root cause

A 100 percent principal share is a configured, valid split. It produces a zero transfer, and the token treats zero as an error instead of a no-op. The staking contract does not skip it.

## Preconditions

- `principalWalletShareBps` is 10,000.
- The position has a non-zero reward, here 100 WDIA on 1,000 of principal, so the unstake amount is 1,100 and the beneficiary slice is 0.
- WDIA reverts on `wad == 0`.

## Attack walkthrough

1. Stake 1,000 at 10,000 bps and add 100 of rewards.
2. Request unstake of 1,100. The beneficiary amount reads back as 0.
3. `unstake` transfers the principal amounts and then transfers 0 to the beneficiary.
4. WDIA reverts. The call returns false.
5. The pool still holds 1,100. The user holds 0.

Control: skip any transfer whose amount is 0. The user receives the full 1,100 and the pool is empty.

## Diagrams

```mermaid
flowchart TD
  A["Share bps is 10000"] --> B["Beneficiary amount is 0"]
  B --> C["WDIA reverts on a zero wad"]
  C --> D["unstake rolls back"]
  D --> E["1100 WDIA stays in the pool"]
```

## Impact

The staker cannot finish the unstake. **1,100 WDIA** is stuck: 1,000 of their principal and 100 of rewards. A second request is rejected because the first request was stored, and repeating `unstake` hits the same revert.

## Remediation

Do not call `transfer` when `requestedUnstakeRewardAmount` or the principal amount is 0. The token may also accept a zero wad.

## Fix

**Skip zero-amount payouts in unstake and let WDIA accept a zero transfer.** `unstake` now
transfers the principal amount and the beneficiary amount only when each is above 0, and WDIA's
`transferFrom` no longer reverts with `ZeroTransferAmount` on a zero `wad`. Nothing else changes:
the storage layout, the interfaces and the reward split are as before. This is the fix DIA
shipped, in two commits: [67dfcff](https://github.com/diadata-org/lumina-staking/commit/67dfcff7826f20b8c3d660dc1e09c816b61443e5)
(the `> 0` checks in `unstake`) and [08833b8](https://github.com/diadata-org/lumina-staking/commit/08833b8e1407ac984799284c2334a10617879714)
(WDIA allows a zero amount).

```diff
     function transferFrom(address src, address dst, uint256 wad) public returns (bool) {
-        // @> VULN: if (wad == 0) revert ZeroTransferAmount()
-        if (wad == 0) revert ZeroTransferAmount();
+        // FIX: a zero wad is a no-op transfer, not an error (the ZeroTransferAmount check is removed)
+
         if (src != msg.sender) {
```

```diff
-        STAKING_TOKEN.transfer(currentStore.principalPayoutWallet, currentStore.requestedUnstakePrincipalAmount);
-        STAKING_TOKEN.transfer(currentStore.beneficiary, currentStore.requestedUnstakeRewardAmount);
+        if (currentStore.requestedUnstakePrincipalAmount > 0) STAKING_TOKEN.transfer(currentStore.principalPayoutWallet, currentStore.requestedUnstakePrincipalAmount); // FIX: skip a zero amount
+        if (currentStore.requestedUnstakeRewardAmount > 0) STAKING_TOKEN.transfer(currentStore.beneficiary, currentStore.requestedUnstakeRewardAmount); // FIX: skip a zero amount
     }
```

**Why it stops the exploit.** At a 100 percent principal share the beneficiary amount is still 0,
but the beneficiary transfer is now skipped instead of calling WDIA with a zero `wad` (and WDIA
would accept it anyway). `unstake` completes: the staker receives the 100 WDIA reward, then the
1,000 of principal, and the pool holds 0. The PoC's `run()` requires the unstake to have reverted;
it did not, so `run()` reverts with `zero transfer reverts` and the lock never happens. Replaying
the same stake, reward and request directly pays out all 1,100 WDIA.

**Provenance.** MixBytes recommended skipping the beneficiary and principal transfers when the
amount is 0 and considering allowing zero transfers in WDIA. DIA's response in the report:
it allowed zero transfers in WDIA and added a check that skips a transfer of 0. The patch applies
both commits to this PoC's synthetic contracts. To keep the line numbers stable, the guards sit on
the transfer lines (DIA wrapped each `safeTransfer` in an `if` block) and the removed WDIA check is
replaced by a comment line; the now-unused `ZeroTransferAmount` error declaration is left in place.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57917-wdia-prohibits-zero-transfers-which-will-block-rewards-distr.sol](patch/src/test/57917-wdia-prohibits-zero-transfers-which-will-block-rewards-distr.sol);
[test/57917-wdia-prohibits-zero-transfers-which-will-block-rewards-distr_patch.sol](test/57917-wdia-prohibits-zero-transfers-which-will-block-rewards-distr_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_full_principal_share_cannot_unstake` (control, original code) | PASS: beneficiary amount 0, `unstake` reverts, 1,100 WDIA stays in the pool, staker holds 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `zero transfer reverts`; the same calls replayed pay out 1,100 WDIA and leave the pool at 0 |
| `test_patched_splitShareAndZeroTransfer` (functionality) | PASS: at a 40 percent principal share the beneficiary gets 60 of the 100 reward and the pool empties; a zero WDIA transfer succeeds and moves nothing; an unfunded transfer still reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed code. "Go to the fix" stops on the guarded beneficiary transfer, which
is skipped because the amount is 0.

## Sources

- [AuditVault finding 57917](https://github.com/Auditware/AuditVault/blob/main/findings/57917-wdia-prohibits-zero-transfers-which-will-block-rewards-distr.md)
- [MixBytes DIA Lumina Staking, June 2025](https://github.com/mixbytes/audits_public/blob/master/DIA/Lumina%20Staking/README.md#5-wdia-prohibits-zero-transfers-which-will-block-rewards-distribution-to-beneficiary-address-if-100-goes-to-principal-unstaker)
- [WDIA.sol at dfd0bb6](https://github.com/diadata-org/lumina-staking/blob/dfd0bb6dc60735ed6983ee2aa4b10c7fac875ff6/contracts/WDIA.sol)

### Taxonomy

- `vuln/dos/frozen-funds` · `vuln/input-validation/boundary`
