# StationX: cross-chain DAO fees are sent to the LayerZero deployer

> **Vulnerability classes:** `vuln/logic/state-update` · `vuln/logic/fee-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41382-c-01-the-layerzero-implementation-contract-is-the-receiver-o.md -->
<!-- date: 2024-10 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 0.1 ETH of a 1 ETH buy stays in the factory. The DAO owner receives 0 |
| **Vulnerable contract** | `Factory.createCrossChainERC20DAO` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` (the buyer) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` with 1 ETH |
| **Chain / block / date** | Ethereum model · block 0 · 2024-10 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | `ownerAddress` is `msg.sender`, which the gate forces to be the LayerZero deployer |

## TL;DR

`createCrossChainERC20DAO` reverts unless `msg.sender` is the LayerZero deployer, then stores that same `msg.sender` as `ownerAddress`. A later buy sends `ownerShare` (10 percent) to that address. The deployer has no `receive()`. The call fails, the result is ignored, and the 0.1 ETH fee from a 1 ETH buy remains in the factory. The DAO owner's received balance is 0. The other 0.9 ETH is booked as the raise.

## The vulnerable code

```solidity
require(msg.sender == commLayer, "Caller not LZ Deployer");
address lzOwner = msg.sender; // @> VULN: ownerAddress is the LayerZero deployer, not the DAO creator
ccDetails[_daoAddress] = CrossChainDetails(1, false, lzOwner, false);
```

```solidity
address feeTo = ccDetails[_daoAddress].ownerAddress; // @> VULN: owner fee is sent to the stored LayerZero deployer
```

```diff
- address lzOwner = msg.sender;
+ address lzOwner = intendedOwner;
```

## Root cause

The only allowed caller is the deployer, and the fee owner is taken from `msg.sender` instead of an owner the DAO creator chooses. The fee call does not check success, so a deployer without `receive()` silently keeps the fee in the factory.

## Preconditions

- A cross-chain DAO is created by the LayerZero deployer.
- The real DAO owner is a contract that can receive ETH.
- A buyer pays 1 ETH. Owner share is `msg.value / 10`.

## Attack walkthrough

1. The deployer creates the DAO and passes the intended owner.
2. `msg.sender == commLayer` passes.
3. `ownerAddress` is set to the deployer.
4. The buyer pays 1 ETH.
5. 0.1 ETH is addressed to the deployer. The call fails and the value stays in the factory.
6. The DAO owner's received counter is 0. The factory balance is 0.1 ETH.

## Diagrams

```mermaid
flowchart TD
    A["LayerZero deployer calls createCrossChainERC20DAO"] --> B["Gate requires msg.sender to be the deployer"]
    B --> C["VULN stores msg.sender as ownerAddress"]
    C --> D["Buyer pays 1 ETH. Owner share is 0.1 ETH"]
    D --> E["Fee call to the deployer fails because it has no receive"]
    E --> F["0.1 ETH stays in the factory. DAO owner receives 0"]
```

## Impact

The DAO owner loses the 0.1 ETH fee on this buy. The ETH is stuck in the factory because the failed call is ignored. The 0.9 ETH raise is delivered to the treasury, so the missing piece is specifically the owner fee.

## Fix

**Store the DAO creator as the cross-chain fee owner.** `createCrossChainERC20DAO` writes `intendedOwner` into `ccDetails.ownerAddress`. The caller check, the storage layout, the external interface, and `buy` are unchanged. This is the assignment the verified StationX `Factory` ships ([Sourcify](https://sourcify.dev/server/v2/contract/42161/0x3701b02877Ee975f534165762eC6A624cB1315b9?fields=sources)): `CrossChainDetails` stores the `_ownerAddress` argument.

```diff
     function createCrossChainERC20DAO(address _daoAddress, address intendedOwner) external {
         require(msg.sender == commLayer, "Caller not LZ Deployer");
         realOwner = intendedOwner;
-        address lzOwner = msg.sender; // @> VULN: ownerAddress is the LayerZero deployer, not the DAO creator
-        // FIX: address lzOwner = intendedOwner;
-        ccDetails[_daoAddress] = CrossChainDetails(1, false, lzOwner, false);
+        // ownerAddress is intendedOwner, the DAO creator passed in.
+        // The LayerZero deployer stays the only allowed caller.
+        ccDetails[_daoAddress] = CrossChainDetails(1, false, intendedOwner, false);
     }
```

**Why it stops the exploit.** The deployer still creates the DAO and passes the DAO owner. `buy` with 1 ETH addresses 0.1 ETH to that owner and 0.9 ETH to the treasury. `Exploit.run` still requires `ownerOf(dao)` to be the LayerZero deployer, so the call reverts with `owner is not the deployer` and the buy is rolled back. The factory balance is 0, the treasury balance is 0, and the DAO owner's received counter is 0. The 1 ETH returns to the caller. The same create-and-buy, without that check, pays the owner `100000000000000000` wei and the treasury `900000000000000000` wei, and leaves the factory at 0.

**Provenance.** Pashov C-01, at review commit `de6dbb69fd6ec51570899d6e110030d0d5ac602f`, shows `msg.sender` stored as `ownerAddress` after `require(msg.sender == commLayer)`. The recommendation is to let the DAO creator specify that owner. The `StationX-Network/smartcontract` repository is no longer public, and the report records no fix commit. The verified Factory at `0x3701b02877Ee975f534165762eC6A624cB1315b9` on Arbitrum (Sourcify full match, solc 0.8.18) writes `_ownerAddress` into `CrossChainDetails` in `createCrossChainERC20DAO` and `createCrossChainERC721DAO`. This PoC already passes that argument as `intendedOwner`; the patch stores it. The unchecked low-level call is a separate finding in the same review and is left as written. With the DAO owner as the recipient, the call succeeds.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/41382-c-01-the-layerzero-implementation-contract-is-the-receiver-o.sol](patch/src/test/41382-c-01-the-layerzero-implementation-contract-is-the-receiver-o.sol);
[test/41382-c-01-the-layerzero-implementation-contract-is-the-receiver-o_patch.sol](test/41382-c-01-the-layerzero-implementation-contract-is-the-receiver-o_patch.sol)
runs the same `Exploit` against it.

```bash
cd 41382-c-01-the-layerzero-implementation-contract-is-the-receiver-o_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_owner_fee_stuck_on_the_factory` (control, original code) | PASS: factory holds 0.1 ETH, DAO owner received 0, treasury holds 0.9 ETH, `ownerOf` is the deployer. Vulnerable replay profit `100000000000000000` wei |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `owner is not the deployer`; factory balance 0, treasury balance 0, owner received 0; caller balance stays 2 ETH |
| `test_patched_ownerFeeReachesDaoOwner` (functionality) | PASS: a caller other than the deployer reverts with `Caller not LZ Deployer`; honest buy pays the owner `100000000000000000` wei and the treasury `900000000000000000` wei; factory balance 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed factory. "Go to the fix" stops on the `CrossChainDetails` write that stores `intendedOwner`.

## How to reproduce

```bash
cd 41382-c-01-the-layerzero-implementation-contract-is-the-receiver-o_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/41382-c-01-the-layerzero-implementation-contract-is-the-receiver-o.md
- Pashov StationX review: https://github.com/pashov/audits/blob/master/team/md/StationX-security-review.md
- Reviewed tree: https://github.com/StationX-Network/smartcontract/tree/de6dbb69fd6ec51570899d6e110030d0d5ac602f
