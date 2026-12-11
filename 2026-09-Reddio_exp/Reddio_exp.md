# Reddio RedSonic Vault — permissionless `registerErc20(stETH)` double-counts one balance

> **Vulnerability classes:** vuln/logic/price-calculation · vuln/access-control/missing-auth · vuln/logic/missing-check

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Source test: [test/Reddio_exp.sol](test/Reddio_exp.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **9.253090281137114614 ETH** (~$23K; reported ~9.25 ETH) [output.txt](output.txt) |
| **Vulnerable contract** | RedSonic Vault diamond [`0x4315990D9eeAFFdFAfD49958b4851F203FA1126f`](https://etherscan.io/address/0x4315990D9eeAFFdFAfD49958b4851F203FA1126f) |
| **Pricing facet** | InvestmentManagerFacet [`0x47F018dc…98De`](https://etherscan.io/address/0x47F018dc00307cd48Fd71d489d92e550646598De) (verified `getTotalAssetBalance` / `getRemainingBalance`) |
| **Attacker EOA** | [`0x70f2333d21Ed7E7D105F6578227A9A747687982C`](https://etherscan.io/address/0x70f2333d21Ed7E7D105F6578227A9A747687982C) |
| **Attack tx** | [`0xe3cba90e865c6cba950ebce36a52607f51f1fd33cd9fb920c78803f19b57791a`](https://etherscan.io/tx/0xe3cba90e865c6cba950ebce36a52607f51f1fd33cd9fb920c78803f19b57791a) (block **25,912,201**, contract-creation) |
| **Chain / block / date** | Ethereum / fork **25,912,200** / 2026-09-05 |
| **Bug class** | ETH-class share price reads the vault's **raw stETH balance**; `registerErc20(stETH)` is permissionless, so a second share class is backed by the **same** ERC-20 balance |

---

## TL;DR

RedSonic Vault (EIP-2535 diamond) prices rsvETH from `getTotalAssetBalance`, which for the Lido leg is `IERC20(stETH).balanceOf(vault)` — **no per-share-class accounting**. `registerErc20(address)` is **permissionless** (attacker contract, not owner, calls it in the trace).

Registering stETH creates rsvstETH backed by that same raw balance. Flow in one Balancer flash of **1,139.6159 WETH**:

1. Unwrap; `registerErc20(stETH)`.
2. `depositEth{value: 1,130.2592 ETH}` — buy ~99% of rsvETH at the pre-inflation price.
3. Lido `submit` ~9.3566 ETH → stETH; `depositErc20(stETH, ~9.3366)` — inflates rsvETH's share price **without minting rsvETH**.
4. `manualWithdraw(rsvETH, all)` — redeem at the inflated rate (~1,139.51 ETH).
5. `manualWithdraw(rsvstETH, all)` — recover the deposited stETH.
6. Curve stETH→ETH; repay Balancer; leftover **~9.25 ETH** to the EOA.

Deposit/redeem/register facet `0x92ecC5DE…` is **unverified**; names are 4-byte-directory matches for selectors in the trace (`registerErc20=0xa4a3c9ef`, `depositEth=0x439370b1`, `depositErc20=0x6548b40d`, `manualWithdraw=0x735fd189`).

---

## Background

A diamond vault with an ETH share class (rsvETH) that is internally backed in part by Lido stETH. Pricing getters on the verified InvestmentManagerFacet:

- `getTotalAssetBalance(asset)` — sum of provider legs + `getRemainingBalance(asset)`.
- `getRemainingBalance` for a non-native asset is `IERC20(asset).balanceOf(vault)`.

Nothing tracks "this many stETH wei belong to the ETH class vs the stETH class."

---

## The vulnerable code

Verified pricing (InvestmentManagerFacet):

```solidity
function getRemainingBalance(address asset) public view returns (uint256) {
    if (asset == address(0) /* native */) { /* ... */ }
    return IERC20(asset).balanceOf(address(this)); // RAW vault balance
}
```

Permissionless registration (unverified facet; selector `0xa4a3c9ef`):

```solidity
function registerErc20(address erc20) external; // no onlyOwner in the trace
```

Once stETH is a second tracked asset, `depositErc20(stETH, x)` credits rsvstETH **and** increases the raw stETH balance the ETH class already prices off.

---

## Root cause

**One inventory, two liabilities.** Permissionless listing of an asset that the ETH class already counts as backing is an inflation vector: deposit under class B, redeem class A at the new NAV, redeem class B to unwind the deposit.

---

## Preconditions

- `vTokenFromErc20(stETH) == 0` (or the attacker can still deposit into the existing class — the PoC registers if missing).
- Enough ETH-class TVL that owning ~99% of rsvETH captures the inflated NAV.
- Balancer WETH flash (~1,139.6 WETH) + Curve stETH/ETH exit.

---

## Attack walkthrough

Constants from the trace ([test/Reddio_exp.sol](test/Reddio_exp.sol)):

| Constant | Wei |
|---|---|
| FLASH_WETH | 1,139.615952950658009506 |
| DEPOSIT_ETH | 1,130.259297504314263299 |
| STETH_SUBMIT | 9.356655446343746207 |
| STETH_DEPOSIT | 9.336655446343746204 |

```
attacker net gain (ETH): 9.253090281137114614
[PASS] testExploit()
```

(On-chain the EOA also paid gas; the harness does not charge the pranked EOA.)

---

## Diagrams

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker
    participant B as Balancer
    participant V as RedSonic diamond
    participant L as Lido stETH
    participant C as Curve stETH/ETH

    A->>B: flashLoan 1139.6 WETH
    A->>V: registerErc20(stETH)
    A->>V: depositEth 1130.26
    Note over V: ~99 percent of rsvETH
    A->>L: submit 9.36 ETH
    A->>V: depositErc20(stETH, 9.34)
    Note over V: same raw stETH now prices rsvETH too
    A->>V: manualWithdraw all rsvETH
    V-->>A: ~1139.51 ETH
    A->>V: manualWithdraw all rsvstETH
    A->>C: stETH to ETH
    A->>B: repay flash
    Note over A: +9.25 ETH
```

```mermaid
flowchart TD
    P["rsvETH NAV reads raw stETH.balanceOf(vault)"]
    R["registerErc20(stETH) is permissionless"]
    D["depositErc20 inflates rsvETH without minting it"]
    W["Redeem rsvETH at inflated NAV and rsvstETH to unwind"]
    P --> R --> D --> W
    style R fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style W fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **`registerErc20` must be `onlyOwner`** (or a governed listing with an asset-that-is-already-backing-ETH-class check).
2. **Per-share-class accounting.** stETH held for the ETH class must not sit in the same `balanceOf(vault)` bucket that a second ERC-20 class prices off — use a per-asset internal ledger.
3. **Haircut / virtual offset** so a donation or same-asset deposit cannot move rsvETH NAV by more than X% in one block.
4. Snapshot total assets before listing a new ERC-20.

---

## Fix

**Value the ETH class's Lido leg by the stETH shares it staked, not the vault's raw stETH balance.**
The vault's `LidoProvider` (delegatecalled by the diamond to price the rsvETH class) gets an
`investedShares` ledger, appended to the end of its diamond storage struct. `invest()` adds the
shares `submit()` returns, `prepareWithdrawal()` subtracts the shares it hands to the withdrawal
queue, and `getAssetBalance()` returns `getPooledEthByShares(investedShares)` plus pending
withdrawals instead of `stETH.balanceOf(vault)`. Existing storage fields, the provider's interface
and every other facet are unchanged.

```diff
   struct LidoProviderStorage {
     address lidoLocatorAddress;
     bool isLidoProviderInitialized;
+    uint256 investedShares; // stETH shares this provider staked, net of withdrawal requests
   }
@@
     uint256 totalInWithdrawals = withdrawalData.preparingAmount +
       withdrawalData.preparedAmount;
 
-    return lido.balanceOf(address(this)) + totalInWithdrawals;
+    return
+      lido.getPooledEthByShares(_lidoProviderStorage().investedShares) +
+      totalInWithdrawals;
   }
@@
     require(lido.getCurrentStakeLimit() > amount, "Amount exceeds stake limit");
-    lido.submit{value: amount}(address(0));
+    _lidoProviderStorage().investedShares += lido.submit{value: amount}(
+      address(0)
+    );
     emit Invested(address(this), asset, amount);
@@
-    uint256 balance = lido.balanceOf(address(this));
+    LidoProviderStorage storage ds = _lidoProviderStorage();
+    uint256 balance = lido.getPooledEthByShares(ds.investedShares);
     require(balance >= amount, "Insufficient balance");
+    uint256 sharesOut = lido.getSharesByPooledEth(amount);
+    ds.investedShares = sharesOut > ds.investedShares
+      ? 0
+      : ds.investedShares - sharesOut;
```

**Why it stops the exploit.** The attack depends on one step: `depositErc20(stETH, 9.34)` puts
stETH into the vault under the new rsvstETH class, and the ETH class then counts that same stETH
when `manualWithdraw(rsvETH)` prices the redemption. With the ledger, stETH that did not come from
the provider's own `invest()` (a second share class's deposit, or a plain transfer) is not part of
the ETH-class total. In the patched run the attacker still registers stETH and still buys
~1,118.0 rsvETH for 1,130.26 ETH, but redeeming them returns 1,130.259297504314263298 ETH (the
deposit minus 1 wei) instead of ~1,139.51 ETH. After unwinding rsvstETH and swapping the stETH on
Curve (9.3545 ETH), the contract holds ~1,139.614 ETH against a 1,139.616 WETH flash loan, so
`WETH.deposit` runs out of funds and the whole transaction reverts. The vault keeps its 9.25 ETH.

**Provenance.** ExVulSec's analysis ([x.com/exvulsec](https://x.com/exvulsec/status/2096277307757572517))
and the coverage citing it name the cause: permissionless `registerErc20` lets a second share class
sit on the stETH balance the ETH class already counts. No Reddio fix commit or patched redeploy
was found, so the code change is ours. `registerErc20` lives in the unverified facet
`0x92ecC5DE…`, which cannot be patched here (Remediation item 1, gating it with `onlyOwner`, is
still advisable); this patch is Remediation item 2, per-class accounting, applied to the verified
`LidoProvider` that prices rsvETH off the raw stETH balance. Two limits: the stETH class still
prices off `stETH.balanceOf(vault)` in `InvestmentManagerFacet.getRemainingBalance`, so it would
also see stETH the ETH class staked (the vault held only dust stETH at the fork block, so this
run cannot show it); and a real upgrade would seed `investedShares` with the provider's existing
stETH shares (the etch starts it at 0, which here drops a few dozen wei of stETH from the ETH-class
total).

**Verified with Foundry.** The patched source
([patch/src/contracts/liquidityProviders/LidoProvider.sol](patch/src/contracts/liquidityProviders/LidoProvider.sol))
is compiled with the on-chain contract's exact compiler settings and etched over the live
`LidoProvider` at the fork block
([patch/runtime/](patch/runtime/0x23310b0523843c290bbadaf0b8bbd321c3e39c62.hex)).
[test/Reddio_patch.sol](test/Reddio_patch.sol) runs the same attack contract against both versions:

```bash
_shared/run_poc.sh 2026-09-Reddio_exp --match-path test/Reddio_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsEthClass` (control, original code) | PASS: attacker gains 9.253090281137114614 ETH, the vault loses 9.254631141072739226 ETH |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts (out of funds repaying Balancer); attacker, vault ETH (9.2546 ETH), vault stETH and the ETH-class total (10.0176 ETH) unchanged |
| `test_patched_foreignStEthNotCountedForEthClass` (root cause) | PASS: sending 10 stETH to the vault adds 9.999999999999999998 ETH to the ETH-class total on the original code and 0 on the patched code |
| `test_patched_investIsCountedForEthClass` (functionality) | PASS: the provider's `invest(5 ETH)` grows the Lido leg from 0.7629 to 5.7629 ETH; the ETH-class total stays 10.0176 ETH (1 wei rounding) |
| `test_patched_honestDepositAndWithdraw` (functionality) | PASS: an honest 10 ETH `depositEth` mints 9.8916 rsvETH and redeems for 9.999999999999999999 ETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `LidoProvider`. "Go to the fix" jumps to `getAssetBalance()` pricing
the rsvETH redemption from the share ledger, right after the attacker's stETH deposit.

---

## How to reproduce

```bash
_shared/run_poc.sh 2026-09-Reddio_exp --mt testExploit -vvvvv
```

Expected: `[PASS] testExploit()` with ~9.25 ETH gain.

---

*Reference: https://x.com/exvulsec/status/2096277307757572517*
