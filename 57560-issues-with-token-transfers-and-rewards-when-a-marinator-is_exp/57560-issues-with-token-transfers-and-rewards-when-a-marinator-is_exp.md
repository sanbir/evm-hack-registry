# Umami MarinateV2: delisted marinator rewards are never collected

> **Vulnerability classes:** vuln/dos/frozen-funds
>
> **Reproduction:** faithful local reproduction of AuditVault 57560. Removing a whitelisted marinator does not pay it, and the transfer hook collects rewards only while `isWhitelisted` is true.

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57560-issues-with-token-transfers-and-rewards-when-a-marinator-is.md -->
<!-- date: 2022-09 -->

## Root cause

`removeFromContractWhitelist` is permissionless and does not pay the marinator. `_beforeTokenTransfer` then skips `_collect` for any party that is no longer whitelisted. A's pending rewards are never written to `toBePaid`. After A transfers its mUMAMI away, relisting A cannot recover them because A's balance is zero. `totalMultipliedStaked` is also left at 300 while supply is 200, because the delisted sender's stake is not removed and the recipient's receipt is added.

```solidity
// @> VULN: a delisted marinator is skipped, so its rewards are never collected
if (isWhitelisted(from)) _collect(from);
if (isWhitelisted(to)) _collect(to);
```

## Attack path

```mermaid
flowchart TD
    A["A and B each stake 100 UMAMI"] --> B["200 RWD is added, 100 owed to each"]
    B --> C["Anyone removes A from the whitelist"]
    C --> D["A transfers mUMAMI to B"]
    D --> E["Hook collects B and skips A"]
    E --> F["totalMultipliedStaked is 300 against supply 200"]
    F --> G["B is paid 100 RWD and A's 100 stays in the contract"]
```

## Impact

100 RWD remains in MarinateV2 after B withdraws and after A is whitelisted again. A's reward balance stays 0. The fixed removal pays A before clearing the whitelist, and a later transfer requires both parties to be whitelisted, so the reward balance ends at 0.

## Fix

**Pay a marinator before delisting it and allow mUMAMI transfers only between whitelisted parties.**
`removeFromContractWhitelist` now collects and pays the marinator's pending rewards before it
clears the flag, and `_beforeTokenTransfer` first requires both parties to be whitelisted, then
collects both sides unconditionally. Nothing else changes: the storage layout and the interface
are as before. This is the fix Umami shipped in
[marinateV2](https://github.com/UmamiDAO/marinateV2/blob/main/contracts/MarinateV2.sol)
(Zokyo re-audit "fix#1").

```diff
     function removeFromContractWhitelist(address c) external returns (bool) {
         require(whitelistedContracts[c], "not wl");
+        _collect(c); // FIX: credit the marinator's pending rewards before it leaves the whitelist
+        _pay(c); // FIX: and pay them out, so nothing is left behind once it is delisted
         whitelistedContracts[c] = false;
         return true;
     }
 
     function _beforeTokenTransfer(address from, address to, uint256) internal {
+        require(isWhitelisted(from) && isWhitelisted(to), "Not whitelisted"); // FIX: both parties must be whitelisted
         if (from == address(0) || to == address(0)) return;
-        // @> VULN: a delisted marinator is skipped, so its rewards are never collected
-        if (isWhitelisted(from)) _collect(from);
-        if (isWhitelisted(to)) _collect(to);
+        _collect(from); // FIX: the sender is always collected, never skipped
+        _collect(to);
     }
```

**Why it stops the exploit.** The harm needs A's mUMAMI to reach B while A's collection is
skipped. With the fix, delisting A first pays A its 100 RWD, and A's transfer to B then reverts
with `Not whitelisted`, so the run is rolled back. Replaying the same steps on the patched
contract leaves A paid 100 RWD, B paid its own 100 RWD on withdrawal, 0 RWD stranded in
MarinateV2, and `totalMultipliedStaked` equal to the 200 supply instead of 300.

**Provenance.** Zokyo recommended a storage map of unallocated rewards fed back into
`totalTokenRewardsPerStake`; Umami shipped a different fix instead, which the re-audit marks
Resolved. In marinateV2 `main`, `ContractWhitelist.removeFromContractWhitelist` calls the
`_beforeRemoveFromContractWhitelist` hook, which MarinateV2 overrides with `_collectRewards` +
`_payRewards`, and `_beforeTokenTransfer` starts with
`require(isWhitelisted(from) && isWhitelisted(to), "Not whitelisted")` ahead of the mint/burn
early return. The PoC's MarinateV2 has no removal hook, so the patch puts both calls directly in
`removeFromContractWhitelist`. The `require` stays ahead of the early return as shipped: a
delisted marinator also cannot burn mUMAMI until it is whitelisted again, which keeps
`totalMultipliedStaked` equal to supply on withdrawal too. The unrelated `transferEnabled` and
`_resetPaidRewards` parts of the shipped hook are left out.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57560-issues-with-token-transfers-and-rewards-when-a-marinator-is.sol](patch/src/test/57560-issues-with-token-transfers-and-rewards-when-a-marinator-is.sol);
[test/57560-issues-with-token-transfers-and-rewards-when-a-marinator-is_patch.sol](test/57560-issues-with-token-transfers-and-rewards-when-a-marinator-is_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_delist_then_transfer_strands_rewards` (control, original code) | PASS: `totalMultipliedStaked` 300 against supply 200, A gets 0 RWD after relisting, 100 RWD stuck |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `Not whitelisted`; replayed by hand, A is paid 100 RWD on removal, its transfer reverts, B gets 100 RWD, 0 RWD left in MarinateV2 |
| `test_patched_whitelistedTransfersAndRewardsStillWork` (functionality) | PASS: a whitelisted A to B transfer settles both sides first (100 RWD each); A claims 100 RWD, B withdraws 150 UMAMI and 250 RWD; delisted A is paid its remaining 50 RWD on removal and withdraws its 50 UMAMI once relisted; every RWD paid out |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed contract. "Go to the fix" stops on the whitelist check that refuses
A's transfer.

## PoC

```bash
cd 57560-issues-with-token-transfers-and-rewards-when-a-marinator-is_exp
forge test -vv
```

## Sources

- AuditVault finding 57560
- Zokyo, Umami, 2022-09-07: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2022-09-07-Umami%20.md
- MarinateV2 hooks: https://github.com/UmamiDAO/marinateV2/blob/main/contracts/MarinateV2.sol
