# Pennysia — `executeSyncAttempt` calls attacker calldata and pays out someone else's USDC

> **Vulnerability classes:** vuln/dependency/unsafe-external-call · vuln/access-control/missing-auth
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this project folder](.). Full verbose trace: [output.txt](output.txt). The trace forks Ethereum mainnet at block 26,399,313 and `[PASS] testExploit` takes 5,000 USDC. `[PASS] testControlHonestTokenDoesNotPay` reverts `AllSoftAttemptsFailed` and leaves the victim untouched.

---

## Key info

| | |
|---|---|
| **Profit** | **5,000 USDC** from one wallet that had already approved the settlement contract. The incident transaction also took 6.133489 USDC, 0.05 wstETH, and 101,000 YUNO from three other wallets. SlowMist put the combined loss near **$5.1K** |
| **Settlement** | PennysiaSettlement [`0x3aad97e5a91b8e43b7dc830aceb004307678795e`](https://etherscan.io/address/0x3aad97e5a91b8e43b7dc830aceb004307678795e), verified, solc 0.8.36 |
| **Victim in this replay** | [`0xf2ff84d45783bd64913903516fa44b419f266998`](https://etherscan.io/address/0xf2ff84d45783bd64913903516fa44b419f266998) |
| **Incident attacker** | [`0x813a5ab666adeba907548235fbac087642878300`](https://etherscan.io/address/0x813a5ab666adeba907548235fbac087642878300) |
| **Incident tx** | [`0x2716c50e450272240f68f2827bcb4a336c2ac520951e0e530154566c295b732d`](https://etherscan.io/tx/0x2716c50e450272240f68f2827bcb4a336c2ac520951e0e530154566c295b732d), block 26,399,314 |
| **Chain / block** | Ethereum mainnet / fork block **26,399,313** / 2026-11-12 |
| **Bug class** | `venue.call(callData)` plus a spend check on a caller-chosen token |

## TL;DR

PennysiaSettlement is a swap router. Users approve it once so later swaps can pull the token they are selling. `executeSwap` tries caller-supplied routes. A SYNC route names a `venue` and raw `callData`. The contract calls that venue, then checks that its balance of `spendAs` went down and its balance of `buyToken` went up. Whatever buy-token increase it measures is paid to the caller.

Nothing requires the venue to be a DEX. The attacker sets the venue to USDC and the calldata to `transferFrom(victim, settlement, 5000e6)`. The settlement contract is the caller, so the victim's old approval is spent and the USDC lands in the settlement contract. `spendAs` is a token the attacker just deployed. Its `balanceOf` returns a smaller number once that USDC arrives, so the spend check passes. The contract then transfers the 5,000 USDC to the attacker as if it were swap output.

An honest token, whose balance does not drop, makes the same route revert `AllSoftAttemptsFailed`. The victim's USDC does not move. The approval is not the bug. The bug is that the contract will call anything while it is the spender on those approvals.

## The call

Verified source, `SettlementSync.executeSyncAttempt`:

```solidity
uint256 spendBefore = TokenLib.balanceOfStrict(spendAs);
(bool ok,) = venue.call{value: venueValue}(step.callData);
if (!ok) revert SyncAttemptFailed();
```

## Diagrams

```mermaid
sequenceDiagram
    participant A as Exploit
    participant S as PennysiaSettlement
    participant H as Hostile token
    participant U as USDC
    participant V as Victim wallet

    A->>H: deploy and approve 1 wei
    A->>S: executeSwap, venue is USDC
    S->>U: transferFrom victim to settlement
    Note over U: spends an approval the victim granted earlier
    S->>H: balanceOf reports a spent balance
    S->>A: pay the 5,000 USDC as swap output
```

## Remediation

1. Allowlist venues. Do not accept arbitrary calldata from a contract that holds user approvals.
2. Reject `transferFrom` and other third-party pull selectors even if a venue allowlist is added later.
3. Do not treat `balanceOf` of a caller-chosen token as proof that a swap spent the input.
4. Users who approved `0x3aad97e5a91b8e43b7dc830aceb004307678795e` should revoke that approval. The team later set `swapEnabled` to false. Revocation is still what stops a later call.

## Fix

**Only call SYNC venues the owner has allowlisted.** `executeSyncAttempt` now reverts with
`VenueNotAllowed` unless the route's `venue` is on an owner-managed allowlist
(`syncVenueAllowed`, set with `setSyncVenueAllowed`). This is remediation item 1 above. The
mapping is appended in `SettlementSync`, the last contract in the inheritance order with storage,
so the existing layout (slots 0-4) is unchanged. The error and event are declared in the same
file. No existing function changes its interface.

```diff
         // Validate route
         if (venue == address(0) || venue == address(this)) revert SelfVenueForbidden();
+        if (!syncVenueAllowed[venue]) revert VenueNotAllowed(venue);
         if (spendAs != address(0) && allowanceTarget == address(0)) revert InvalidAddress();
         if (allowanceTarget == address(this)) revert SelfVenueForbidden();
@@
         TokenLib.settleBalances(sellToken, spendAs, buyToken, ctx.caller, ctx.feeTo, netBuy, spendAfter, buyAfter);
     }
+
+    error VenueNotAllowed(address venue);
+
+    event SyncVenueAllowedUpdated(address indexed venue, bool allowed);
+
+    /// @dev Owner-managed SYNC venue allowlist (default empty). Settlement holds user approvals,
+    ///      so it must only ever call vetted swap venues, never a token or other arbitrary target.
+    mapping(address => bool) public syncVenueAllowed;
+
+    function setSyncVenueAllowed(address venue, bool allowed) external onlyOwner {
+        syncVenueAllowed[venue] = allowed;
+        emit SyncVenueAllowedUpdated(venue, allowed);
+    }
 }
```

**Why it stops the exploit.** The attack needs the settlement contract itself to send
`transferFrom(victim, settlement, 5,000 USDC)` to USDC, because only the settlement contract holds
the victim's approval. With the fix, the SYNC attempt reverts at the allowlist check before
anything is approved or called, since USDC is not an allowlisted venue. `executeSwap` has no other
route to try and reverts with `AllSoftAttemptsFailed`. The victim keeps its 5,000 USDC and its
approval is not spent. The exploit cannot add USDC itself: `setSyncVenueAllowed` is `onlyOwner`.

**Provenance.** SlowMist's alert
([relayed by Phemex/PANews, 2026-11-13](https://phemex.com/news/article/pennysia-ethereum-settlement-contract-exploited-via-arbitrary-external-call-vulnerability-103420))
names the cause: an arbitrary external call that turns users' leftover approvals into transfers.
Pennysia's response was operational (`swapEnabled` set to false, users told to revoke). No fixed
contract or fix commit was published, so this code fix is ours. It follows the contract's own
owner-switch pattern (`setSwapEnabled`, `setSodaxOpenEnabled`); the SODAX path already pins its
call targets, and the SYNC path did not. Items 2 and 3 (selector filtering, distrusting `balanceOf`
of a caller-chosen `spendAs`) are left out: once only vetted routers can be called, the settlement
never sends a `transferFrom` that spends a third party's approval. The allowlist starts empty, so
the owner must add each router before SYNC routes work again.

**Verified with Foundry.** The patched source
([patch/src/src/modules/SettlementSync.sol](patch/src/src/modules/SettlementSync.sol)) is
compiled with the on-chain contract's exact compiler settings (solc 0.8.36, via-IR) and etched over
the live `PennysiaSettlement` at the fork block
([patch/runtime/](patch/runtime/0x3aad97e5a91b8e43b7dc830aceb004307678795e.hex)).
[test/Pennysia_patch.sol](test/Pennysia_patch.sol) runs the same `PennysiaExploit` against both
versions:

```bash
_shared/run_poc.sh 2026-11-Pennysia_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_victimDrained` (control, original code) | PASS: victim loses 5,000 USDC, the exploit receives 5,000 USDC |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts `AllSoftAttemptsFailed`; victim keeps 49,254.532487 USDC and its approval, exploit gets 0 |
| `test_patched_onlyOwnerCanAllowVenue` (access control) | PASS: a non-owner `setSyncVenueAllowed` reverts `NotOwner`; the owner can set it |
| `test_patched_allowlistedVenueSwapStillWorks` (functionality) | PASS: an honest 100-token → 250 USDC swap through an allowlisted venue pays the user 250 USDC |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" jumps to the allowlist check in
`executeSyncAttempt`, where the attempt reverts before `venue.call` runs.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-11-Pennysia_exp -vv
```

`testExploit` asserts the victim loses 5,000 USDC and the exploit receives it. `testControlHonestTokenDoesNotPay` asserts the same route with an honest token reverts and the victim balance is unchanged.
