# Statusl: An attacker registers many same-codehash vaults naming the victim as owner

> **Vulnerability classes:** vuln/locked-funds · vuln/reward-accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65324-malicious-actors-can-force-vaults-to-exit-if-they-wish-to-ge.md -->

## Root cause

An attacker registers many same-codehash vaults naming the victim as owner, inflating vaults[victim] until redeemRewards()/updateAccount() exceed the block gas limit, permanently locking the victim's 5,000 KARMA of accrued rewards (unclaimable unless a legitimate vault fully exits).

```solidity

        if (vaultOwners[vault] != address(0)) {
            revert StakeManager__VaultAlreadyRegistered();
        }

        vaultOwners[vault] = owner;
```

## Why it's exploitable here

An attacker registers many same-codehash vaults naming the victim as owner, inflating vaults[victim] until redeemRewards()/updateAccount() exceed the block gas limit, permanently locking the victim's 5,000 KARMA of accrued rewards (unclaimable unless a legitimate vault fully exits).

## Attack path

```mermaid
flowchart TD
  S0["Setup: reward index field"]
  S1["Setup: wire reward token"]
  S2["Attacker sets vault owner"]
  S3["Loop over account's vaults"]
  S4["Accrue multiplier points"]
  H["An attacker registers many same-codehash vaults naming the victim as o"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L133** — Setup: reward index field: Setup: declares `rewardIndex` in the vault's reward-accounting struct; state scaffolding.
2. **L180** — Setup: wire reward token: Setup: constructor stores `REWARD_TOKEN`, the KARMA rewards that will become locked for the victim.
3. **L197** — Attacker sets vault owner: `registerVault` records `vaultOwners[vault] = owner` from an attacker-supplied owner, attaching junk vaults to the victim's account.
4. **L218** — Loop over account's vaults: `updateAccount` iterates every vault owned by the account — the unbounded loop the attacker inflates until it exceeds block gas.
5. **L261** — Accrue multiplier points: Each iteration adds `accruedMP` to `totalMPStaked`, per-vault work that compounds the loop's gas cost.
6. **L302** — Return accrued points: Returns the vault's newly accrued multiplier points — computation repeated for every attacker-registered vault.
7. **L383** — Accrual math stub: Setup: `_calculateAccrual` is the harness stub standing in for the reward-accrual formula.

## Fix

**Let only the vault factory register vaults.** `registerVault()` becomes
`registerVault(address vault)`, callable only by the `vaultFactory`, and the trusted-codehash
check moves from the caller to the vault being registered. The new `vaultFactory` address is
appended after the last state variable (with an admin-only `setVaultFactory`), so the storage
layout of the existing variables is unchanged. This is the fix StatusL2 shipped
([commit 5e93ecb](https://github.com/status-im/status-network-monorepo/commit/5e93ecbf02b2038d88cdafcd9eb99ed32872e38e)).

```diff
+    modifier onlyVaultFactory() {
+        _onlyVaultFactory(msg.sender);
+        _;
+    }
+
     constructor(address rewardToken, address _admin) {
         REWARD_TOKEN = IERC20(rewardToken);
         admin = _admin;
     }
 
-    // ── VULNERABLE FUNCTION (verbatim; only the factory-only check is absent) ──
     /**
-     * @notice Registers a vault with its owner. Called by the vault itself during initialization.
-     * @dev Only callable by contracts with trusted codehash
+     * @notice Allows the owner to set the vault factory.
+     * @param _vaultFactory The address of the vault factory.
      */
-    function registerVault() external onlyNotEmergencyMode whenNotPaused onlyTrustedCodehash { // @> no factory-only gate: any caller with the trusted vault codehash can register a vault for ANY owner
-        address vault = msg.sender;
+    function setVaultFactory(address _vaultFactory) external onlyNotEmergencyMode {
+        require(msg.sender == admin, "not admin");
+        vaultFactory = _vaultFactory;
+        emit VaultFactorySet(_vaultFactory);
+    }
+
+    // ── FIXED FUNCTION (StatusL2 fix 5e93ecb): factory-only registration ──
+    /**
+     * @notice Registers a vault with its owner. Called by the vault factory after it creates the vault.
+     * @dev Only callable by the `vaultFactory`. This is to ensure that only vaults with correct owners are registered.
+     * @param vault The address of the vault to register.
+     */
+    function registerVault(address vault) external onlyNotEmergencyMode whenNotPaused onlyVaultFactory { // FIX: only the factory registers vaults, and it sets the owner to the account that created the vault
+        _onlyTrustedCodehash(vault.codehash); // FIX: the codehash check moves to the vault being registered
         address owner = IStakeVault(vault).owner();
 
         if (vaultOwners[vault] != address(0)) {
     // ...
+    function _onlyVaultFactory(address sender) internal view {
+        if (sender != vaultFactory) {
+            revert StakeManager__Unauthorized();
+        }
+    }
```

The full diff also adds the `vaultFactory` variable, the `StakeManager__Unauthorized` error and
the `VaultFactorySet` event, drops the `@>` marker comments on `vaults[owner].push(vault)` and
on the `redeemRewards` loop, and relabels the contract's header comment as patched.
In the vault double, `register()` now calls the old `registerVault()` through a one-function
interface (`IStakeManagerV1`), because the patched manager no longer declares it; the calldata
is the same as in the vulnerable run.

**Why it stops the exploit.** The attack relies on anyone being able to deploy a vault with the
trusted bytecode, set its `owner()` to the victim and have it register itself, pushing into
`vaults[victim]` 1,200 times. After the fix a vault cannot register itself: only the factory
can call `registerVault`, and the real `VaultFactory` creates each vault with its caller as
owner, so nobody can attach a vault to someone else's account. In the PoC run the first
self-registration (the vault set up for the victim, which uses the same call as each of the
1,200 spam vaults) hits no matching function and reverts with empty data, so `run()` reverts:
no vault is attached to the victim, `redeemRewards` is never blocked and no LOCKED-REWARD is
minted (vulnerable run: 1,201 vaults, redeem runs out of gas in a 30M-gas block, 5,000 KARMA
locked). In the deployed setting, the patch test shows the victim's 5,000 KARMA redeemed in
one call after the attacker's 1,200 registration attempts all failed.

**Provenance.** Cyfrin recommended access control so that only the factory can register
vaults; StatusL2 fixed it in commit 5e93ecb and Cyfrin verified the fix. The patch applies that
commit's `StakeManager` change: the `vaultFactory` variable, `setVaultFactory`, the
`onlyVaultFactory` modifier with `_onlyVaultFactory`, and `registerVault(address vault)` with
`_onlyTrustedCodehash(vault.codehash)`. Deviations: `setVaultFactory` checks this model's single
`admin` instead of `DEFAULT_ADMIN_ROLE`, and `vaultFactory` is appended after the last state
variable instead of after `rewardEndTime`, to keep the layout. The commit also removed
`StakeVault.register()`; here the vault double keeps it so the PoC's `Exploit` runs unchanged
against the patched manager.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65324-malicious-actors-can-force-vaults-to-exit-if-they-wish-to-ge.sol](patch/src/test/65324-malicious-actors-can-force-vaults-to-exit-if-they-wish-to-ge.sol);
[test/65324-malicious-actors-can-force-vaults-to-exit-if-they-wish-to-ge_patch.sol](test/65324-malicious-actors-can-force-vaults-to-exit-if-they-wish-to-ge_patch.sol)
runs the same `Exploit` against it and adds a minimal vault-factory double for the honest flow.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_forcedVaultInflation_locksRewards` (control, original code) | PASS: 1,201 vaults attached to the victim, `redeemRewards` runs out of gas in 30M, 5,000 KARMA stranded in the manager |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with empty data; no vault attached, nothing locked, no LOCKED-REWARD minted |
| `test_patched_attackerCannotInflateVictimVaults` (deployed setting) | PASS: all 1,200 self-registrations and a direct `registerVault` call fail; the victim keeps 1 vault and redeems 5,000 KARMA within 30M gas |
| `test_patched_factoryRegistrationAndRedeemWork` (functionality) | PASS: the factory registers vaults for their creators, codehash and duplicate checks still apply, only the admin sets the factory, rewards of two vaults redeemed in one call |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed StakeManager. "Go to the fix" stops in StakeManager's function
dispatcher (its contract header line), where the vault's old `registerVault()` call finds no
matching function and reverts; the new `registerVault(address vault)` is never reached.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 65324-malicious-actors-can-force-vaults-to-exit-if-they-wish-to-ge_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **An attacker registers many same-codehash vaults naming the victim as owner, inflating vaults[victim] until redeemRewards()/updateAccount() e**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
