# Euler HookTargetStakeDelegator double-counts the migrated stake

> **Vulnerability classes:** vuln/logic/accounting-error · vuln/defi/reward-accounting · vuln/dos/fund-lock
>
> **Reproduction:** the test deploys the REAL audited `HookTargetStakeDelegator`
> (+ its `ERC20ShareRepresentation`) from evk-periphery at the audited commit,
> with only the opaque Berachain RewardVault / EVault / EVC boundaries represented
> by faithful minimal doubles. A stake migration is triggered and the concrete
> double-count is proven with numbers, alongside a negative control that applies
> the MixBytes fix.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55523-double-counting-of-the-migrated-stake-mixbytes-none-euler-ma.md -->
<!-- date: 2025 -->

## Root cause

`HookTargetStakeDelegator` mirrors EVault share balances into Berachain's
Proof-of-Liquidity reward vault. Stake is always delegated to an account's EVC
*owner*. When a sub-account first receives shares its owner may not yet be
registered, so the stake is temporarily delegated directly to the sub-account.
Once the owner registers, the next operation must *migrate* that stake to the
owner. `_migrateStake` performs the migration itself:

```solidity
function _migrateStake(address owner, address account) internal returns (uint256) {
    uint256 stake;
    if (owner != address(0) && owner != account) {
        stake = rewardVault.getDelegateStake(account, address(this));
        if (stake > 0) {
            rewardVault.delegateWithdraw(account, stake);
            rewardVault.delegateStake(owner, stake);   // <-- migrated stake ALREADY staked to owner
        }
    }
    return stake;
}
```

The bug is in how `_delegateStake` consumes that return value
([`HookTargetStakeDelegator.sol#L283`](src/HookTarget/HookTargetStakeDelegator.sol)):

```solidity
function _delegateStake(address account, uint256 amount) internal {
    address owner = evc.getAccountOwner(account);
    // @> VULN: _migrateStake already delegate-staked `stake` to `owner`.
    // @> Adding its return value to `amount` stakes that migrated amount AGAIN.
    rewardVault.delegateStake(owner == address(0) ? account : owner, amount + _migrateStake(owner, account));
}
```

The migrated stake `S` is delegated to the owner **twice**: once inside
`_migrateStake` and again in the outer `delegateStake(owner, amount + S)`. The
owner is credited `amount + 2·S` instead of `amount + S`.

Because the real Berachain `RewardVault.delegateStake` **pulls the stake token**
(`stakeToken.safeTransferFrom(msg.sender, …)`, via `StakingRewards._stake`), the
hook only ever holds exactly the share-representation tokens it just minted for
the new `amount`. The double count therefore tries to move `amount + S` tokens
while only `amount` exist — so the outer `delegateStake` **reverts**, which
reverts the whole `checkVaultStatus` / EVC batch. Any user whose sub-account
stake must be migrated (a normal lifecycle: fund a sub-account before its owner
is registered, then fund it again afterwards) has that operation permanently
bricked.

```mermaid
sequenceDiagram
    participant EV as EVault (checkVaultStatus)
    participant H as HookTargetStakeDelegator
    participant RV as Berachain RewardVault
    Note over RV: before: stake[ACCOUNT]=S, stake[OWNER]=0
    EV->>H: _delegateStake(ACCOUNT, A)  (A new shares, S to migrate)
    H->>RV: _migrateStake: delegateWithdraw(ACCOUNT, S)
    H->>RV: _migrateStake: delegateStake(OWNER, S)   ✅ owner now has S
    H->>RV: delegateStake(OWNER, A + S)  ❌ needs A+S tokens, hook has only A
    RV-->>H: revert ERC20InsufficientBalance(hook, A, A+S)
    Note over EV,RV: whole operation reverts → migration deposit permanently DoS'd
```

The audited source is vendored byte-identically at
[`src/HookTarget/HookTargetStakeDelegator.sol`](src/HookTarget/HookTargetStakeDelegator.sol);
its real OZ / evk / evc import closure is under `src/dep/`. The client fixed it
in [PR #270](https://github.com/euler-xyz/evk-periphery/pull/270/files).

## Reproduction

The test funds a sub-account `ACCOUNT` with `S = 100` shares while its EVC owner
is unregistered (stake delegated directly to `ACCOUNT`), registers the owner,
then deposits `A = 40` more shares to trigger the migration.

- `test_DoubleCountMigratedStake_reverts_migration_deposit` — the migration
  deposit reverts with **`ERC20InsufficientBalance(hook, 40e18, 140e18)`**: the
  buggy hook tries to stake `A + S = 140` share tokens to the owner (on top of
  the `S` the migration already staked, i.e. `A + 2S`) while only `A = 40` exist.
- `test_Fix_removes_double_count_and_operation_succeeds` — the same scenario with
  only the MixBytes fix applied completes and credits the owner **exactly
  `A + S = 140`**, with `ACCOUNT` migrated to `0` and total delegated stake equal
  to total shares.

```bash
cd 55523-double-counting-of-the-migrated-stake-mixbytes-none-euler-ma_exp
forge test -vvv
```

Expected result: `2 passed`.

## Sources

- [AuditVault finding #55523](https://github.com/Auditware/AuditVault/blob/main/findings/55523-double-counting-of-the-migrated-stake-mixbytes-none-euler-ma.md)
- [MixBytes report — Euler HookTargetStakeDelegator §1](https://github.com/mixbytes/audits_public/blob/master/Euler/HookTargetStakeDelegator/README.md#1-double-counting-of-the-migrated-stake)
- [Audited source `HookTargetStakeDelegator.sol` @ `647866626f`](https://github.com/euler-xyz/evk-periphery/blob/647866626fbceec678e3e11cdd9d7e5be9e5f6e5/src/HookTarget/HookTargetStakeDelegator.sol#L283)
- [Client fix — evk-periphery PR #270](https://github.com/euler-xyz/evk-periphery/pull/270/files)

## Fix

**Migrate first, then stake only the new amount.** `_delegateStake` calls `_migrateStake` and then `delegateStake`s only `amount`. `_migrateStake` no longer returns the migrated stake, so that amount cannot be added a second time. Storage layout and the external interface are unchanged. This is the fix Euler shipped ([commit 3f6a90f](https://github.com/euler-xyz/evk-periphery/commit/3f6a90f91724c252431b9c320a6c8bda30e4212d), [PR #270](https://github.com/euler-xyz/evk-periphery/pull/270)).

```diff
     function _delegateStake(address account, uint256 amount) internal {
         address owner = evc.getAccountOwner(account);
-        rewardVault.delegateStake(owner == address(0) ? account : owner, amount + _migrateStake(owner, account));
+        _migrateStake(owner, account);
+        rewardVault.delegateStake(owner == address(0) ? account : owner, amount);
     }
...
-    /// @return The amount of stake that was migrated from the account to its owner
-    function _migrateStake(address owner, address account) internal returns (uint256) {
-        uint256 stake;
+    function _migrateStake(address owner, address account) internal {
         if (owner != address(0) && owner != account) {
-            stake = rewardVault.getDelegateStake(account, address(this));
+            uint256 stake = rewardVault.getDelegateStake(account, address(this));
 
             if (stake > 0) {
                 rewardVault.delegateWithdraw(account, stake);
                 rewardVault.delegateStake(owner, stake);
             }
         }
-
-        return stake;
     }
```

**Why it stops the exploit.** The migration path first moves ACCOUNT's 100e18 to OWNER, then used to stake `40e18 + 100e18` while the hook held only the newly minted 40e18, so `delegateStake` reverted with `ERC20InsufficientBalance` and the deposit could never complete. After the fix the outer call stakes only 40e18. OWNER is credited exactly 140e18, ACCOUNT's stake is 0, and `run()` — which still requires that the migration deposit reverted — reverts with `expected migration DoS from double count`.

**Provenance.** MixBytes recommended splitting migration from the new delegation ([report](https://github.com/mixbytes/audits_public/blob/master/Euler/HookTargetStakeDelegator/README.md#1-double-counting-of-the-migrated-stake)). Euler shipped that split and also dropped the unused return value of `_migrateStake` in commit 3f6a90f. MixBytes later marked the finding fixed at commit 491a657, which only updates tests. The patch applies the shipped contract change to the inlined `HookTargetStakeDelegator` in the synthetic file.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/55523-double-counting-of-the-migrated-stake-mixbytes-none-euler-ma.sol](patch/src/test/55523-double-counting-of-the-migrated-stake-mixbytes-none-euler-ma.sol);
[test/55523-double-counting-of-the-migrated-stake-mixbytes-none-euler-ma_patch.sol](test/55523-double-counting-of-the-migrated-stake-mixbytes-none-euler-ma_patch.sol)
runs the same `Exploit` against it.

```bash
cd 55523-double-counting-of-the-migrated-stake-mixbytes-none-euler-ma_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_DoubleCountMigratedStake_reverts_migration_deposit` (control, original code) | PASS: migration deposit reverts with `ERC20InsufficientBalance(hook, 40e18, 140e18)`; ACCOUNT still holds 100e18, OWNER holds 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `expected migration DoS from double count`; constructor state only, no leftover stake |
| `test_patched_migrationDepositAndWithdrawStillWork` (functionality) | PASS: OWNER credited 140e18 after the migration deposit; a withdraw of 40e18 leaves OWNER with 100e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed hook. "Go to the fix" stops on the `delegateStake` that now stakes only the new 40e18.
