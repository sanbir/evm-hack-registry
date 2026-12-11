# Subsquid GatewayRegistry — re-register resets totalUnstaked and the same stake pays twice

> **Vulnerability classes:** vuln/logic/state-update · vuln/logic/missing-check · vuln/logic/missing-validation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/31545-c-01-gateway-creator-can-steal-all-tokens-from-the-gatewayre.md -->
<!-- date: 2024-01 -->

## Key info

| | |
|---|---|
| **Protocol** | Subsquid |
| **Finding** | Pashov C-01, AuditVault 31545 |
| **Vulnerable code** | `GatewayRegistry.register` (`totalUnstaked: 0`) and `unregister` (stakes array left in place) |
| **Harm** | Registry funded with 200 SQD is drained to 0. The operator is paid 100 SQD twice for one stake row |
| **Chain** | local synthetic, replayed at block 301 |

## TL;DR

`unregister` deletes the gateway and does not delete `stakes[peerId]`. `register` always stores `totalUnstaked: 0`. After a matured stake is withdrawn, unregistering and registering the same `peerId` makes `_unstakeable` sum that surviving row against a zero counter, so `unstake` transfers the same 100 SQD again. A second gateway's 100 SQD is what pays that second transfer. The registry ends at 0 and the operator holds both stakes, 200 SQD.

## The vulnerable code

`register` writes a fresh gateway. The audited assignment sets `totalUnstaked` to 0:

```solidity
// @> VULN: re-register stores totalUnstaked: 0 while stakes[] still holds the withdrawn row, so unstake pays it again
gateways[peerIdHash] = Gateway({
    operator: msg.sender,
    peerId: peerId,
    strategy: defaultStrategy,
    ownAddress: gatewayAddress,
    metadata: metadata,
    totalStaked: 0,
    totalUnstaked: 0
});
```

`unregister` requires `totalStaked == totalUnstaked`, then deletes the gateway only:

```solidity
require(gateway.totalStaked == gateway.totalUnstaked, "Gateway has staked tokens");
delete gatewayByAddress[gateway.ownAddress];
delete gateways[peerIdHash];
// FIX: delete stakes[peerIdHash];
```

`_unstakeable` is the audited sum. It does not know the row was already paid, except through `totalUnstaked`:

```solidity
Stake[] memory _stakes = stakes[keccak256(gateway.peerId)];
uint256 blockNumber = block.number;
uint256 total = 0;
for (uint256 i = 0; i < _stakes.length; i++) {
    Stake memory _stake = _stakes[i];
    if (_stake.lockEnd <= blockNumber) {
        total += _stake.amount;
    }
}
return total - gateway.totalUnstaked;
```

The stake lock is `lockEnd = nextEpoch() + duration`. The finding stakes for 200 blocks and then `vm.roll(+300)`. This replay is already at block 301, so `nextEpoch` is 1, `lockEnd` is 201, and `201 <= 301`. Both unstakes run in that one block.

## Root cause

The stake rows and the withdrawn-amount counter live in different storage. `unregister` clears only the gateway struct. The next `register` of the same `peerId` builds a new struct with `totalUnstaked: 0` and does not touch `stakes[peerId]`. `_unstakeable` then returns the full matured amount, and `unstake` transfers it again. The second transfer is real SQD: it comes out of whatever other stakes are still sitting in the contract.

## Preconditions

The caller is the operator of the peerId, the stake's `lockEnd` is already `<= block.number`, and the registry holds at least one other stake so the second transfer does not run the token balance to zero before it completes. Here that other stake is 100 SQD. No time passes between the two unstakes.

## Attack walkthrough

1. At block 301 another gateway has staked 100 SQD and Alice has staked 100 SQD for 200 blocks. The registry holds 200 SQD. Alice's row has `lockEnd` 201, which is already `<= 301`, so both unstakes below run in this block.
2. Alice unstakes 100 SQD. `totalUnstaked` becomes 100. The registry still holds the other gateway's 100 SQD.
3. Alice unregisters. The check `totalStaked == totalUnstaked` passes. The gateway struct is deleted. `stakeCount` is still 1.
4. Alice registers the same `peerId`. The assignment stores `totalUnstaked: 0`. `unstakeable` is 100 SQD again.
5. Alice unstakes 100 SQD. That is the same row, paid a second time. The registry balance goes from 100 SQD to 0. Alice's balance is 200 SQD.
6. The other gateway still shows 100 SQD staked and 0 unstaked. Its withdrawal reverts, because the contract balance is 0.

The control deletes `stakes[peerId]` inside `unregister`. The same sequence pays the first 100 SQD, then the second `unstake` reverts with `Not enough funds to unstake`. The registry keeps the other 100 SQD.

## Diagrams

```mermaid
flowchart TD
    A["Other gateway and Alice each stake 100 SQD"] --> B["Registry holds 200 SQD and the lock is already over"]
    B --> C["Alice unstakes 100 SQD"]
    C --> D["unregister deletes the gateway but leaves the stakes array"]
    D --> E["re-register stores totalUnstaked 0"]
    E --> F["second unstake pays that same 100 SQD again"]
    F --> G["Registry balance is 0 and Alice holds 200 SQD"]
```

## Impact

One matured stake of 100 SQD is paid out twice. The registry was funded with 200 SQD and ends at 0. The operator receives both stakes. The other gateway's 100 SQD is still recorded as staked, and that withdrawal cannot be paid. Deleting the stakes array on unregister removes the row the second unstake spends, and that second call reverts.

## Remediation

Delete `stakes[peerId]` in `unregister`, which is the fix in the report. After that, re-registering the same peerId starts from an empty array, `_unstakeable` returns 0, and the second unstake cannot transfer.

## Fix

**Delete the gateway's stake rows when it is unregistered.** `unregister` gains one statement,
`delete stakes[peerIdHash];`, after the gateway itself is deleted. Nothing else changes: the
storage layout, the interface, `register`, `_unstakeable` and the stake/unstake paths are as before.

```diff
-    /// @dev Unregister gateway. Audited body deletes the gateway and not stakes[].
+    /// @dev Unregister gateway. Deletes the gateway and its stakes[] (Subsquid fix 2649d5b).
     function unregister(bytes calldata peerId) external {
         (Gateway storage gateway, bytes32 peerIdHash) = _getGateway(peerId);
         _requireOperator(gateway);
         require(gateway.totalStaked == gateway.totalUnstaked, "Gateway has staked tokens");
         delete gatewayByAddress[gateway.ownAddress];
         delete gateways[peerIdHash];
-        // FIX: delete stakes[peerIdHash];
+        delete stakes[peerIdHash]; // FIX: clear the stake rows so a re-registered peerId cannot unstake them again
     }
```

**Why it stops the exploit.** The double payout needs the withdrawn 100 SQD row to survive
`unregister`, so that the re-registered gateway's `totalUnstaked: 0` sits against it. With the fix
the row is deleted together with the gateway: after the first, legitimate unstake and the
unregister, `stakeCount` for Alice's peerId is 0, a re-registered peerId has `unstakeable` 0, and a
second `unstake` of 100 SQD reverts with `Not enough funds to unstake`. In the replayed run the
exploit's own check that the row is still there fails, so `run()` reverts with
`stakes array survived unregister` and is rolled back: the attacker receives 0 SQD and the registry
keeps both stakes, 200 SQD. Step by step, the operator keeps only its own 100 SQD and the other
gateway can still withdraw its 100 SQD.

**Provenance.** This is the fix Subsquid shipped in
[commit 2649d5b](https://github.com/subsquid/subsquid-network-contracts/commit/2649d5bfe22f004461a0c2b88a85085ef767ba09)
("fix gateway bugs (#37)", 2024-02-12), which adds `delete stakes[peerIdHash];` to
`GatewayRegistry.unregister`, as the Pashov report recommends. The same commit also changes
`computationUnitsAvailable` and `setGatewayAddress` for other findings; only the `unregister` line
belongs to this bug and only it is applied here.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/31545-c-01-gateway-creator-can-steal-all-tokens-from-the-gatewayre.sol](patch/src/test/31545-c-01-gateway-creator-can-steal-all-tokens-from-the-gatewayre.sol);
[test/31545-c-01-gateway-creator-can-steal-all-tokens-from-the-gatewayre_patch.sol](test/31545-c-01-gateway-creator-can-steal-all-tokens-from-the-gatewayre_patch.sol)
runs the same `Exploit` against it.

```bash
cd 31545-c-01-gateway-creator-can-steal-all-tokens-from-the-gatewayre_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_double_unstake_drains_registry` (control, original code) | PASS: first and second payout 100 SQD each, registry 200 SQD → 0, attacker holds 200 SQD, other gateway's withdrawal reverts |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `stakes array survived unregister`; registry keeps 200 SQD, attacker 0, second payout 0 |
| `test_patched_secondUnstakeReverts` (same steps one by one) | PASS: first unstake pays 100 SQD, `stakeCount` 0 after unregister, second unstake reverts with `Not enough funds to unstake`, other gateway withdraws its 100 SQD |
| `test_patched_reRegisterAndStakeAgainWorks` (functionality) | PASS: unregister with stake still reverts, re-registered peerId stakes 50 SQD and unstakes exactly that; all 300 SQD returned once, registry ends at 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed registry. "Go to the fix" stops where the registry reports 0 stake rows
for Alice's peerId after `unregister`; the via-IR build gives the added line 119 no step of its own.

## How to reproduce

```bash
cd 31545-c-01-gateway-creator-can-steal-all-tokens-from-the-gatewayre_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/31545-c-01-gateway-creator-can-steal-all-tokens-from-the-gatewayre.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Subsquid-security-review.md
- Audited commit: https://github.com/subsquid/subsquid-network-contracts/blob/3545236f5b34076820fe747eb607a16d8b664a08/packages/contracts/src/GatewayRegistry.sol (2024-01)
