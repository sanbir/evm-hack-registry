# Elytra: getTotalAssetTVL keeps counting the unstaking-vault backing of a pending withdrawal whose 

> **Vulnerability classes:** vuln/theft · vuln/price
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63543-c-03-tvl-errors-by-including-pending-withdrawal-assets-pasho.md -->

## Root cause

getTotalAssetTVL keeps counting the unstaking-vault backing of a pending withdrawal whose elyHYPE shares were already burned, spiking price from 1.5 to 3.75; the attacker redeems 4e18 elyHYPE for 15e18 HYPE (vs 6e18 fair), draining the 9e18 reserve owed to the pending withdrawer, who is then paid 0.

```solidity
        uint256 strategyAllocated = assetsAllocatedToStrategies[asset];
        uint256 unstakingVaultBalance = _getUnstakingVaultBalance(asset);

        return poolBalance + strategyAllocated + unstakingVaultBalance; // @> counts unstaking-vault backing of already-burned pending shares → inflates TVL/price
    }

```

## Why it's exploitable here

getTotalAssetTVL keeps counting the unstaking-vault backing of a pending withdrawal whose elyHYPE shares were already burned, spiking price from 1.5 to 3.75; the attacker redeems 4e18 elyHYPE for 15e18 HYPE (vs 6e18 fair), draining the 9e18 reserve owed to the pending withdrawer, who is then paid 0.

## Attack path

```mermaid
flowchart TD
  S0["TVL counts pending-withdrawal backing"]
  S1["Fetch unstaking vault address"]
  S2["Unstaking vault helper"]
  S3["Resolve vault from config"]
  S4["Withdrawal burns shares, reserves assets"]
  H["getTotalAssetTVL keeps counting the unstaking-vault backing of a pendi"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xe3a787a4e4…`:

1. **L177** — TVL counts pending-withdrawal backing: Root cause: TVL adds `unstakingVaultBalance`, which backs already-burned pending withdrawals, double-counting it and spiking share price.
2. **L181** — Fetch unstaking vault address: Setup: resolves the unstaking vault's address from config so its balance can be read into TVL.
3. **L194** — Unstaking vault helper: Setup: `_vault()` returns the typed `ElytraUnstakingVault` handle used by the withdrawal flow.
4. **L195** — Resolve vault from config: Setup: looks up the unstaking vault contract by its registry key and casts it to the typed interface.
5. **L207** — Withdrawal burns shares, reserves assets: `requestWithdrawal` burns elyHYPE shares and reserves backing assets in the unstaking vault — the balance TVL keeps double-counting.
6. **L217** — Attacker redeems at inflated price: The attacker calls `withdraw`, redeeming elyHYPE at the inflated 3.75 price the TVL double-count produced.
7. **L224** — Transfer out inflated payout: Sends the over-valued `assetsOut` to the attacker, draining the reserve owed to the pending withdrawer, who is then paid 0.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 63543-c-03-tvl-errors-by-including-pending-withdrawal-assets-pasho_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **getTotalAssetTVL keeps counting the unstaking-vault backing of a pending withdrawal whose elyHYPE shares were already burned, spiking price **. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Exclude pending-withdrawal backing from the pool's TVL.** The unstaking vault keeps a per-asset
total of the assets reserved for pending withdrawal requests (`pendingAssets`: raised in
`recordPending`, lowered in `completeWithdrawal`), and `_getUnstakingVaultBalance` subtracts that
total from the vault balance before `getTotalAssetTVL` adds it. Vault assets that back no request
still count. The vault gains one state variable after its existing one; the pool's layout and
both contracts' external functions are unchanged (the vault gains a `pendingAssets` getter).

```diff
 contract ElytraUnstakingVault {
     mapping(address => uint256) public pendingOf; // account => assets it is owed
+    mapping(address => uint256) public pendingAssets; // FIX: asset => backing reserved for pending requests
 
-    function recordPending(address, /*asset*/ address account, uint256 amount) external {
+    function recordPending(address asset, address account, uint256 amount) external {
         pendingOf[account] += amount;
+        pendingAssets[asset] += amount; // FIX: track the total backing of pending requests
     }
 
         pendingOf[account] -= paid;
+        pendingAssets[asset] -= paid; // FIX: released once the request is paid
         if (paid > 0) MiniToken(asset).transfer(account, paid);
 
-        return poolBalance + strategyAllocated + unstakingVaultBalance; // @> counts unstaking-vault backing of already-burned pending shares → inflates TVL/price
+        return poolBalance + strategyAllocated + unstakingVaultBalance; // FIX: unstakingVaultBalance no longer includes pending-withdrawal backing
     }
 
         try IElytraUnstakingVault(unstakingVault).getClaimableAssets(asset) returns (uint256 claimableAmount) {
-            return claimableAmount;
+            // FIX: subtract the backing of pending requests; their shares are already burned
+            uint256 reserved = ElytraUnstakingVault(unstakingVault).pendingAssets(asset);
+            return claimableAmount > reserved ? claimableAmount - reserved : 0;
         } catch {
```

**Why it stops the exploit.** The price spike comes from burning User A's 6e18 elyHYPE while the
9e18 HYPE behind it stays in the TVL. With the fix those 9e18 are recorded as reserved, so after
the request the TVL is 6e18 (the pool alone) over 4e18 shares: the price stays 1.5 instead of
jumping to 3.75. The attacker's `withdraw(4e18)` pays the fair 6e18 out of the pool, the vault
reserve is untouched, and A's `completeWithdrawal` pays the full 9e18. The PoC's own check
`require(buggyReceived > fairReceived)` then reverts with `no price manipulation`; no STOLEN-HYPE
reaches the attacker.

**Provenance.** Pashov Audit Group's recommendation for this finding ([Elytra review, C-03](https://github.com/pashov/audits/blob/master/team/md/Elytra-security-review_2025-07-10.md)),
Option A: track pending withdrawals explicitly and subtract their asset backing from
`getTotalAssetTVL()`. The report marks the finding Resolved, but its fixes-review commit is in
the private ElytraProtocol/contracts repository and no public fixed source was found, so the
code the protocol shipped is unknown. The patch implements Option A in this PoC's model; the
subtraction is floored at 0 so a vault balance below the reserved total cannot make the read
revert. Option B (burn the shares only when the withdrawal completes) was not used: it changes
the withdrawal flow rather than the TVL. The PoC's `ElytraDepositPoolV1Fixed` control drops the
vault balance from the TVL entirely, which in this model also drops assets in the vault that
back no request; the patch keeps those.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63543-c-03-tvl-errors-by-including-pending-withdrawal-assets-pasho.sol](patch/src/test/63543-c-03-tvl-errors-by-including-pending-withdrawal-assets-pasho.sol);
[test/63543-c-03-tvl-errors-by-including-pending-withdrawal-assets-pasho_patch.sol](test/63543-c-03-tvl-errors-by-including-pending-withdrawal-assets-pasho_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_pendingBackingInflatesPrice_drainsReserve` (control, original code) | PASS: price 1.5 to 3.75, attacker redeems 15e18 instead of 6e18, 9e18 STOLEN-HYPE, pending withdrawer paid 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `no price manipulation`; replayed steps: price stays 1.5, attacker gets 6e18, vault keeps 9e18, A paid 9e18 |
| `test_patched_withdrawalsPayFairShare` (functionality) | PASS: two requests and a redemption all at 1.5; A paid 9e18, B 6e18, reservation released |
| `test_patched_unreservedVaultAssetsStillCountInTVL` (functionality) | PASS: 2e18 unreserved HYPE in the vault still counts (TVL 8e18, price 2.0); A still paid 9e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pool. "Go to the fix" stops on the price read right after User A's
request, where the reserved 9e18 is subtracted.
