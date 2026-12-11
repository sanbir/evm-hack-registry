# TRZN — SellETH pays the risk manager before shares move

> **Vulnerability classes:** vuln/reentrancy/single-function · vuln/access-control/missing-modifier

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/37229-reentrancy-attack-is-possible-on-selleth-function-zokyo-none_exp.sol](test/37229-reentrancy-attack-is-possible-on-selleth-function-zokyo-none_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/37229-reentrancy-attack-is-possible-on-selleth-function-zokyo-none.md -->
<!-- date: 2024-01 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a seller with **1** share receives **2 WETH**. The victim's **1 WETH** is gone and their share is still **1** |
| **Protocol** | TRZN `VaultETH.SellETH` |
| **Vulnerable code** | WETH transfer to the risk manager before `shares` is cleared |
| **Bug class** | Single-function reentrancy. The inherited guard is not applied |
| **Finding** | Zokyo — TRZN Finance · id 37229 |
| **Report** | [Zokyo TRZN Finance, 12 Jan 2024](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-01-12-TRZN%20Finance.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/37229-reentrancy-attack-is-possible-on-selleth-function-zokyo-none.md) |
| **Status** | The report says the issue was resolved with `nonReentrant` and by moving the Ether transfer last. Reproduced as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`SellETH` checks that the caller has a share, sends that much WETH to the risk manager, and only then writes the share balance to zero. The risk manager is a contract. Its `onETH` hook calls `SellETH` again while the share is still **1**. The vault held **2 WETH** (the caller's **1** and the victim's **1**). Both sends succeed. The victim's share is unchanged and the vault balance is **0**.

Clearing the share before the transfer makes the reentered call revert. Only **1 WETH** leaves, and the victim's **1 WETH** stays. `run()` does not warp.

## The vulnerable code

```solidity
function SellETH(uint256 amount) external {
    require(shares[msg.sender] >= amount, "shares");
    // @> VULN: Ether is sent to the risk manager before shares are cleared, and SellETH is not nonReentrant
    weth.transfer(riskManager, amount);
    shares[msg.sender] = 0;
}
```

## Root cause

The report says `SellETH` sends Ether to risk managers and that the contract's reentrancy guard is not applied to this function. The external call happens before the share write.

## Preconditions

- The vault holds **2 WETH**.
- The caller and the victim each have **1** share.
- The risk manager is the caller's contract.

## Attack walkthrough

1. `SellETH(1 ether)` sees one share.
2. WETH is transferred. `onETH` calls `SellETH` again.
3. The second call also sees one share and transfers another **1 WETH**.
4. Both calls then write the share to **0**.
5. The caller holds **2 WETH**. The victim still has **1** share against an empty vault.

## Diagrams

```mermaid
flowchart TD
  A["SellETH sees 1 share"] --> B["WETH is sent to the risk manager"]
  B --> C["onETH calls SellETH again"]
  C --> D["Second WETH is sent"]
  D --> E["Shares are cleared"]
  E --> F["Victim share is still 1 and the vault is empty"]
```

## Impact

The caller extracts the victim's **1 WETH** on top of their own **1 WETH**.

## Remediation

Write the share balance before the transfer, and mark `SellETH` `nonReentrant`, as the report recommends.

## Fix

**Make SellETH nonReentrant and clear shares before paying the risk manager.** `SellETH` gets a
`nonReentrant` modifier, and the share and `sold` writes move above the WETH transfer, which is
now the last statement. The lock is a new private variable appended after `sold`; the order of
the existing state variables and the external interface are unchanged.

```diff
     uint256 public sold;
+    uint256 private locked; // FIX: reentrancy lock, appended after the last state variable
 
+    modifier nonReentrant() {
+        if (locked == 1) revert("ReentrancyGuard: reentrant call");
+        locked = 1;
+        _;
+        locked = 0;
+    }
+
     constructor(WETH weth_, address riskManager_) {
         weth = weth_;
         riskManager = riskManager_;
     }
 
     function credit(address user, uint256 amount) external {
         shares[user] += amount;
     }
 
-    function SellETH(uint256 amount) external {
+    function SellETH(uint256 amount) external nonReentrant {
         require(shares[msg.sender] >= amount, "shares");
-        // @> VULN: Ether is sent to the risk manager before shares are cleared, and SellETH is not nonReentrant
-        weth.transfer(riskManager, amount);
+        // FIX: SellETH is nonReentrant, and shares are cleared before WETH is sent to the risk manager
         shares[msg.sender] = 0;
         sold += amount;
+        weth.transfer(riskManager, amount);
     }
```

**Why it stops the exploit.** The attack needs a second `SellETH` call from the risk manager's
`onETH` hook while the caller's share is still **1**. With the fix the outer call holds the lock,
so the reentered call reverts with `ReentrancyGuard: reentrant call`. The revert unwinds the WETH
transfer and the outer sale: the risk manager ends with **0 WETH**, the vault keeps **2 WETH**,
and both shares are still **1**. Without the lock, the reordering alone also stops it: the
reentered call would see **0** shares and fail the `shares` check.

**Provenance.** Zokyo's recommendation: mark `SellETH` with OpenZeppelin's `nonReentrant` and
move the Ether transfer to the end of the function. The report marks the issue Resolved but links
no fix commit, and no public TRZN source was found, so the patch implements the recommendation.
The real `VaultETH_V2` inherits OpenZeppelin `ReentrancyGuard`; this PoC's `VaultETH` does not,
so the patch adds an equivalent modifier with the same revert string as OpenZeppelin 4.x.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/37229-reentrancy-attack-is-possible-on-selleth-function-zokyo-none.sol](patch/src/test/37229-reentrancy-attack-is-possible-on-selleth-function-zokyo-none.sol);
[test/37229-reentrancy-attack-is-possible-on-selleth-function-zokyo-none_patch.sol](test/37229-reentrancy-attack-is-possible-on-selleth-function-zokyo-none_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_reenters_sell_and_takes_victim_weth` (control, original code) | PASS: the risk manager receives 2 WETH for 1 share, the vault is empty, the victim's share is still 1 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `ReentrancyGuard: reentrant call`; the vault keeps 2 WETH, the risk manager has 0, `sold` is 0 |
| `test_patched_honestSellsPayRiskManager` (functionality) | PASS: two sellers in turn each pay the risk manager 1 WETH; `sold` is 2 WETH, the lock is released between calls |
| `test_patched_caughtReentryPaysOnlyOnce` (functionality) | PASS: a hook that catches the reentry revert gets only 1 WETH; the victim's 1 WETH and share stay |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the lock check in the reentered
`SellETH`, the call that now reverts.

## How to reproduce

```bash
cd evm-hack-registry/37229-reentrancy-attack-is-possible-on-selleth-function-zokyo-none_exp
forge test -vv
```

## Sources

- AuditVault finding 37229
- Zokyo, TRZN Finance, 12 January 2024
