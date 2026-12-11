# Subsquid — Gateway creator can steal all tokens from the GatewayRegistry

> **Vulnerability classes:** lockup · permanent · direct-drain · cross-contract-state-consistency

> **Reproduction:** self-contained Foundry PoC with only `forge-std` — no fork.
> [output.txt](output.txt) · [test/58244-…sol](test/58244-c-01-gateway-creator-can-steal-all-tokens-from-the-gatewayre.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58244-c-01-gateway-creator-can-steal-all-tokens-from-the-gatewayre.md -->
<!-- date: 2024-01 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/pashov` · `severity/high` · `impact/loss-of-funds/direct-drain` · `sector/bridge` · genome: `lockup` · `permanent` · `direct-drain` · `cross-contract-state-consistency`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — double-unstake drains other gateways' SQD from the shared registry balance |
| **Protocol** | Subsquid Network — `GatewayRegistry` |
| **Vulnerable code** | `register` resets `totalUnstaked: 0` while `unregister` never deletes `stakes[]` |
| **Bug class** | Stale stake array / accounting reset on re-register |
| **Finding** | Pashov Audit Group — Subsquid · #58244 |
| **Report** | [Subsquid-security-review.md](https://github.com/pashov/audits/blob/master/team/md/Subsquid-security-review.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/58244-c-01-gateway-creator-can-steal-all-tokens-from-the-gatewayre.md) |
| **Fix** | `delete stakes[peerIdHash]` on unregister |
| **Compiler** | `^0.8.24` (PoC) |
| **Repo** | `subsquid/subsquid-network-contracts` commit `3545236` |

---

## TL;DR

1. Stake tokens into a gateway; after unlock, unstake them.
2. Unregister the gateway — Gateway struct deleted, **stakes[] kept**.
3. Re-register the same peerId — `totalUnstaked` resets to 0.
4. Unstake again against leftover stakes[] — pulls other depositors' tokens.

## Vulnerable code

```solidity
gateways[peerIdHash] = Gateway({
  // ...
  totalStaked: 0,
  totalUnstaked: 0 // @> VULN: reset without clearing stakes[]
});
```

```solidity
// unregister deletes gateways[peerIdHash] but NOT stakes[peerIdHash]
return total - gateway.totalUnstaked; // recomputes from stale stakes
```

## Root cause

Two stores track the same economic reality (`stakes[]` amounts vs `totalUnstaked`). Unregister only clears one; re-register resets the other to zero, so `_unstakeable` overstates unlockable funds.

## Preconditions

- Operator can register/unregister a peerId.
- At least one mature stake entry exists for that peerId.
- Registry holds other users' tokens (shared ERC20 balance).

## Attack walkthrough

1. Bob stakes 100 SQD; Alice stakes 100 SQD (registry = 200).
2. Alice unstakes 100, unregisters, re-registers same peerId.
3. Alice unstakes 100 again → registry balance 0; Alice holds 200.

## Diagrams

```mermaid
sequenceDiagram
  participant Bob
  participant Alice
  participant GR as GatewayRegistry
  Bob->>GR: stake 100
  Alice->>GR: stake 100
  Note over GR: balance 200
  Alice->>GR: unstake 100
  Alice->>GR: unregister
  Note over GR: stakes array still has Alice entry
  Alice->>GR: register same peerId
  Note over GR: totalUnstaked = 0
  Alice->>GR: unstake 100 again
  Note over GR: balance 0 Bob drained
```

## Impact

Any gateway operator can drain the entire registry balance after one legitimate stake/unstake cycle on a recycled peerId.

## Fix

**Delete the gateway's stakes when it is unregistered.** `unregister` now also runs
`delete stakes[peerIdHash]`, so a peerId that is registered again starts with an empty stake
list. Nothing else changes: no storage layout or interface change (the other diff line is the
function's doc comment). This is the fix Subsquid shipped in the fixes-review commit
[4bcd8ee](https://github.com/subsquid/subsquid-network-contracts/blob/4bcd8ee2f8de17d0877bba876574309fcaf227e1/packages/contracts/src/GatewayRegistry.sol#L116).

```diff
-    /// @dev Unregister gateway — deletes Gateway but NOT stakes[].
+    /// @dev Unregister gateway — deletes Gateway and its stakes[].
     function unregister(bytes calldata peerId) external {
         (Gateway storage gateway, bytes32 peerIdHash) = _getGateway(peerId);
         _requireOperator(gateway);
         require(gateway.totalStaked == gateway.totalUnstaked, "Gateway has staked tokens");
         delete gatewayByAddress[gateway.ownAddress];
         delete gateways[peerIdHash];
-        // FIX: delete stakes[peerIdHash];
+        delete stakes[peerIdHash]; // FIX: a re-registered peerId starts with no stakes
         emit Unregistered(msg.sender, peerId);
     }
```

**Why it stops the exploit.** The attack needs `_unstakeable` to count Alice's old 100 SQD stake
again after re-registration reset `totalUnstaked` to 0. With the stake list deleted on
`unregister`, the re-registered gateway has no stakes: `_unstakeable` returns 0 − 0 = 0 and the
second `unstake(100)` reverts with `Not enough funds to unstake`. The whole `run()` reverts; replayed
step by step, the registry keeps both 100 SQD stakes and Bob withdraws his full 100.

**Provenance.** Pashov's recommendation ("delete `stakes` mapping when gateway is being
unregistered") is exactly what Subsquid shipped: the report's fixes-review commit `4bcd8ee` adds
`delete stakes[peerIdHash];` right after `delete gateways[peerIdHash];` in `unregister` (compared
with the review commit `3545236`). The patch applies that line verbatim in place of the PoC's
`// FIX:` comment.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58244-c-01-gateway-creator-can-steal-all-tokens-from-the-gatewayre.sol](patch/src/test/58244-c-01-gateway-creator-can-steal-all-tokens-from-the-gatewayre.sol);
[test/58244-c-01-gateway-creator-can-steal-all-tokens-from-the-gatewayre_patch.sol](test/58244-c-01-gateway-creator-can-steal-all-tokens-from-the-gatewayre_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_stealStakes` (control, original code) | PASS: registry drained to 0, Alice holds 200 SQD, 100 stolen from Bob |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` and `alice.exploit(100)` revert with `Not enough funds to unstake`; registry keeps 200 SQD, Alice gets 0, Bob unstakes his 100 |
| `test_patched_unregisterAndReRegisterStillWork` (functionality) | PASS: unstake, unregister, re-register the same peerId (0 unstakeable), stake and unstake 40 again; Bob's 100 is untouched and withdrawable |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed registry. "Go to the fix" stops on the new `delete stakes[peerIdHash]`
in `unregister`.

## Sources

- [AuditVault #58244](https://github.com/Auditware/AuditVault/blob/main/findings/58244-c-01-gateway-creator-can-steal-all-tokens-from-the-gatewayre.md)
- [Pashov Subsquid review](https://github.com/pashov/audits/blob/master/team/md/Subsquid-security-review.md)
- [subsquid-network-contracts@3545236 GatewayRegistry.sol](https://github.com/subsquid/subsquid-network-contracts/blob/3545236f5b34076820fe747eb607a16d8b664a08/packages/contracts/src/GatewayRegistry.sol)
