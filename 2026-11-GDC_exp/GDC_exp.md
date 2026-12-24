# GDC — referral callbacks rewrite the pair reserves before the floor burn syncs them

> **Vulnerability classes:** vuln/reentrancy/cross-contract · vuln/oracle/spot-price · vuln/logic/price-calculation
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this project folder](.). Full verbose trace: [output.txt](output.txt). The trace forks BNB Chain at block 132,546,182 and `[PASS] testExploit`. `evm_version` is `prague`.

---

## Key info

| | |
|---|---|
| **Profit** | **37.745954125452158109 BNB** to the seller in this reconstruction. The pair loses **51.225608092426029503 WBNB**. The on-chain transaction netted about **50.009 BNB**. Reported loss about **51.22 WBNB** |
| **GDC** | [`0x39a90d082e19bd2ac30da6964d3d2fda50077777`](https://bscscan.com/address/0x39a90d082e19bd2ac30da6964d3d2fda50077777#code), verified as `GDCToken` (solc 0.8.35) |
| **GDC/WBNB pair** | [`0xe3349ca6ac1656e02b20b8d5a4c095e28255eb0a`](https://bscscan.com/address/0xe3349ca6ac1656e02b20b8d5a4c095e28255eb0a) |
| **GDCMain** | [`0x8955be303f033a837f7c3c407e0b2b3f9bc4fd5c`](https://bscscan.com/address/0x8955be303f033a837f7c3c407e0b2b3f9bc4fd5c) |
| **Referrals** | [`0xd3ba7d944544d3416131663919580e039294130e`](https://bscscan.com/address/0xd3ba7d944544d3416131663919580e039294130e) |
| **Attacker EOA** | [`0x09343312e8a2fd4f8c8ee130a7715587ab21125f`](https://bscscan.com/address/0x09343312e8a2fd4f8c8ee130a7715587ab21125f) |
| **Exploit tx** | [`0x1427d8e6f543710413886a1624e08f0b1cff8e62e9aa3e00eb04a61b86c30872`](https://bscscan.com/tx/0x1427d8e6f543710413886a1624e08f0b1cff8e62e9aa3e00eb04a61b86c30872) |
| **Chain / block** | BNB Chain / fork block **132,546,182** / 2026-11-09 |
| **Bug class** | `onSellRewards` calls the seller's uplines, with a BNB stipend, before the reserve-floor burn syncs. The uplines are EIP-7702 accounts that push WBNB in and swap GDC out |

## TL;DR

Selling GDC into its Pancake pair pays referral rewards in the middle of the sell. The token looks up the seller's uplines and calls each of them with empty calldata and a BNB stipend, before it burns the pair down to a reserve floor and syncs. Whoever sits on those upline addresses can run arbitrary code against the pair while the sell is still open.

The attacker EOA is already bound, so `bindReferral` on that address reverts. A fresh seller binds two uplines. Each upline has enough deposited downlines to qualify (`effectiveReferralCount` 1 and 3). The uplines are EIP-7702 delegations, reconstructed here as `ReferralPush` and `ReferralSwap` rather than replayed bytecode. Referral A quotes the post-tax reserves and pushes only the WBNB whose Pancake output leaves the sold GDC plus 1,000 wei. Referral B swaps that quoted GDC to the dead address. The floor burn then syncs the rewritten reserves. The exploit swaps the excess GDC balance for WBNB.

The sell consumes **41,047.699284897040065420 GDC** the attacker EOA already held. The test moves that balance. It does not mint it. The receipt and the sell are separated by a block and 31 seconds, because a same-block transfer reverts `SameBlockTrade`.

The playground copies the callback runtime onto the upline addresses (`copyCode` stands in for EIP-7702) and rolls the block between the receipt and the sell. Its Vulnerable view was built before the token was verified and has no token source, so the marked line is the `transferFrom` into the pair that fires the callbacks.

## The vulnerable code

`GDCToken._distributeSellTax`, shortened. The referral payout runs before the reserve-floor burn:

```solidity
_sendBNB(companyAccount, companyBNB);
IGDCMain(main).onSellRewards{value: refBNB + nodeBNB}(seller, refBNB, nodeBNB); // ⚠️ calls the seller's uplines
_sendBNB(rewardAccount, awardBNB);

if (reserveFloorMode) {
    _applyReserveFloorDistribution(seller, totalAmount); // burns the pair's GDC, then pair.sync()
}
```

## The sell

```solidity
// @> VULN: the sell's referral callbacks rewrite the pair reserves before the floor burn syncs
require(IERC20(address(GDC)).transferFrom(owner, address(PAIR), SELL), "sell");
```

`ReferralPush.fallback` is the level-1 upline. `ReferralSwap.fallback` is level 2. Both check the live pair and run before the floor burn.

## Diagrams

```mermaid
sequenceDiagram
    participant S as Seller
    participant E as GDCExploit
    participant P as GDC-WBNB pair
    participant A as Referral A
    participant B as Referral B

    S->>E: attack
    E->>P: buy GDC down to the reserve floor
    E->>A: fund A with the remaining WBNB
    E->>P: transferFrom 41,047.699 GDC
    Note over P: onSellRewards calls uplines before the floor sync
    P->>A: empty call plus BNB stipend
    A->>P: push the quoted WBNB
    P->>B: empty call
    B->>P: swap the quoted GDC to the dead address
    Note over P: floor burn syncs the rewritten reserves
    E->>P: swap the excess GDC for WBNB
    E->>S: repay flash loans and forward BNB
```

## Remediation

1. Do not call referral hooks while a sell is open. Pay them after the pair reserves are synced, or pull the rewards from a balance the hook cannot change.
2. If a hook must run mid-sell, give it no gas and no value, and ignore the pair's balances until the sell's own transfer is accounted.
3. A reserve floor that syncs whatever balance it sees will ratify a callback that just moved those reserves. Snapshot the reserves before the external calls.

## Fix

**Pay sell referral rewards only after the reserve-floor burn has synced the pair.** In `GDCToken._distributeSellTax`, the `GDCMain.onSellRewards` call and its event move from before the reserve-floor burn / extra deflation to after it. Nothing else changes: same storage layout, same interface, same reward amounts, and `_swapping` still blocks nested sells while the uplines run.

```diff
         _sendBNB(companyAccount, companyBNB);
-        // 独立入口携带本次奖励资金，不触发 Main.receive 的入金逻辑。
-        // Main 失败时整笔卖出回滚，不能吞掉错误后把应发奖励改给公司。
-        IGDCMain(main).onSellRewards{value: refBNB + nodeBNB}(seller, refBNB, nodeBNB);
-        emit SellRewardsForwarded(seller, main, refBNB, nodeBNB);
         _sendBNB(rewardAccount, awardBNB);
 
         // 此时内部换币、加池和 BNB 发奖均已完成，但外层 Router 尚未收到卖家 30% 的输入。
 ...
             _applySellExtraDeflation(seller, totalAmount);
         }
 
+        // Referral payouts call the seller's upline addresses. Pay them only after the burn
+        // above has synced the pair, so no upline code can move the reserves that burn reads.
+        // 独立入口携带本次奖励资金，不触发 Main.receive 的入金逻辑。
+        // Main 失败时整笔卖出回滚，不能吞掉错误后把应发奖励改给公司。
+        IGDCMain(main).onSellRewards{value: refBNB + nodeBNB}(seller, refBNB, nodeBNB);
+        emit SellRewardsForwarded(seller, main, refBNB, nodeBNB);
+
         emit SellDistributed(seller, totalAmount, taxGdc);
         _swapping = false;
     }
```

**Why it stops the exploit.** The attack needs the uplines to run between the sell's internal sync and `_applyReserveFloorDistribution`, so that referral B can take the pair's GDC down to the sell amount plus 1,000 wei before the burn removes the full 41,047.699 GDC. With the patch the burn runs first, on the honest post-tax reserves, and leaves about 20,987,686 GDC in the pair. When the uplines run afterwards, referral A pushes all 807,545.9 WBNB it holds and referral B buys 20,946,638 GDC with it at the constant-product price. That GDC goes to the dead address. The 30% excess swap then returns only 186,361.7 WBNB. The exploit is about 619,000 WBNB short of its loans, so `WBNB.withdraw` of the 510,342.6 BNB Venus borrow reverts with empty data and the whole transaction unwinds. The pair keeps its 51.500 WBNB and the seller keeps its 41,047.699 GDC.

**Provenance.** Derived. No post-mortem, protocol statement or redeployed token was found. The fix follows item 1 of the Remediation above: the referral payout is the only external call in the sell path to addresses a user picks (its uplines, paid with a 50,000 gas stipend). The company and reward-account BNB sends go to protocol-set addresses and stay where they were. GDCToken, GDCMain and the referral registry are verified on [BscScan](https://bscscan.com/address/0x39a90d082e19bd2ac30da6964d3d2fda50077777#code). The unpatched verified source recompiles (solc 0.8.35, via-IR, 200 runs, shanghai) to the on-chain runtime byte for byte, and the patched runtime carries the four on-chain immutables. The Playground bundle predates that verification and its vulnerable view still has no source for the token. Patched mode overlays the verified `GDCToken` source and this runtime.

**Verified with Foundry.** Patched source: [patch/src/GDCToken.sol](patch/src/GDCToken.sol). Patched runtime, compiled with the verified settings and with the four on-chain immutables copied in: [patch/runtime/0x39a90d082e19bd2ac30da6964d3d2fda50077777.hex](patch/runtime/0x39a90d082e19bd2ac30da6964d3d2fda50077777.hex). Test: [test/GDC_patch.sol](test/GDC_patch.sol). It etches that runtime over GDCToken and runs the same `GDCExploit`, `ReferralPush` and `ReferralSwap` from the PoC.

```bash
_shared/run_poc.sh 2026-11-GDC_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_pairDrained` (control, original code) | PASS: the pair loses 51.225608092426029503 WBNB, the seller gains 37.745954125452158109 BNB |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `attack()` reverts. The pair keeps 51.500337816055767969 WBNB, the seller's BNB is unchanged and it keeps 41,047.699 GDC |
| `test_patched_honestSellPaysSellerAndUplines` (functionality) | PASS: a 10,000 GDC router sell with plain-EOA uplines pays the seller and both uplines exactly what the original contract pays, and leaves the same reserves |
| `test_patched_floorSellPaysSellerAndUplines` (functionality) | PASS: the same on the reserve floor. The seller gets 0.225073314711260649 BNB, the level-1 upline 0.008252092397427734 BNB, the level-2 upline 0.012378138596141601 BNB, all equal to the original |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" lands on `onSellRewards` in `_distributeSellTax`, which now runs only after the reserve-floor burn has synced the pair. The sell still completes; `WBNB.withdraw` of the Venus borrow reverts with empty data and the transaction unwinds.

## How to reproduce

Offline, from this folder. The project `evm_version` is `prague`:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-11-GDC_exp -vv
```

`testExploit` asserts the pair loses `51.225608092426029503` WBNB, the seller gains `37.745954125452158109` BNB, and the GDC consumed equals the sell amount.
