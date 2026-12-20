# Omo: a pending redeem stays in the share price and takes half the next yield

> **Vulnerability classes:** `vuln/logic/price-calculation` · `vuln/logic/reward-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53329-h-11-pending-withdrawal-tokens-in-redeem-affect-share-price.md -->
<!-- date: 2025-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Alice is paid 150 on a 100-share exit. Bob receives 150 instead of 200 |
| **Vulnerable contract** | `OmoVault.redeem` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Pending shares are moved to the vault and left inside `totalSupply` and `totalAssets` |

## TL;DR

Alice and Bob each hold 100 shares against 200 assets. Price is 1. Alice's `redeem` moves her shares onto the vault and does not change `totalSupply` or `totalAssets`. A later 100 of yield makes `totalAssets` 300, so the price is 1.5 instead of 2. `topOff` pays Alice 150. Bob withdraws 150. Locking the assets out of the price at redeem time pays Alice 100 and Bob 200.

## Background

Pashov Audit Group, Omo security review of 2025-01-25, finding H-11. The quoted body only transfers shares from the owner to the vault. The review says `totalSupply` and `_totalAssets` are not updated, so profit and loss after the request are priced against shares that are already leaving, and `topOff` settles them at the later price. This reduction is that sequence with a 100 yield on a 200-asset vault.

## The vulnerable code

```solidity
function redeem(address owner, uint256 shares) external {
    balanceOf[owner] -= shares;
    balanceOf[address(this)] += shares;
    pendingShares[owner] += shares; // @> VULN: totalSupply and totalAssets still include this exit
}
```

The price is `totalAssets * 1e18 / totalSupply`. `topOff` pays `shares * price() / 1e18`.

The fix removes both the shares and the assets they were worth at request time, and `topOff` pays that locked amount:

```diff
- balanceOf[address(this)] += shares;
- pendingShares[owner] += shares;
+ uint256 assetsLocked = shares * totalAssets / totalSupply;
+ totalSupply -= shares;
+ totalAssets -= assetsLocked;
+ pendingAssets[owner] += assetsLocked;
```

## Root cause

A pending exit is still in the denominator and the numerator of the share price. Yield that arrives before `topOff` is shared with shares that have already asked to leave at the old price.

## Preconditions

- Two depositors, 100 shares each. Total assets 200. Price 1.
- Alice calls `redeem` for 100 shares and does not finalize.
- 100 of yield is accrued before `topOff`.

## Attack walkthrough

1. Alice and Bob deposit 100 each.
2. Alice redeems 100. `totalSupply` and `totalAssets` stay 200.
3. 100 of yield arrives. Price is `300 / 200 = 1.5`, not 2.
4. `topOff` pays Alice 150.
5. Bob withdraws 150.
6. The control pays Alice the 100 locked at redeem time and Bob 200.

## Diagrams

```mermaid
flowchart TD
    A["Alice and Bob each hold 100 shares at price 1"] --> B["Alice redeems 100"]
    B --> C["VULN totalSupply and totalAssets stay 200"]
    C --> D["100 of yield makes the price 1.5"]
    D --> E["topOff pays Alice 150"]
    E --> F["Bob withdraws 150 instead of 200"]
    B --> G["Control locks 100 assets out of the price"]
    G --> H["Control pays Alice 100 and Bob 200"]
```

## Impact

Alice receives 150 assets for shares that were worth 100 when she redeemed. Bob, the depositor who stayed, receives 150 instead of 200. The 50 difference is Bob's half of the yield, paid to an exit that should have been priced before the yield. The control gives Bob the full 200.

## Remediation

When `redeem` moves shares aside, also remove those shares from `totalSupply` and remove the assets they were worth from `totalAssets`. Settle `topOff` at that locked amount, not at the price after later profit or loss.

## Fix

**Lock pending redeem shares and assets out of the share price.** `redeem` now prices the exiting shares, drops them from `totalSupply` and `totalAssets`, and records the locked assets. `topOff` pays that locked amount. `pendingShares` stays; `pendingAssets` is appended. The external `redeem` and `topOff` signatures are unchanged.

```diff
     mapping(address => uint256) public pendingShares;
+    mapping(address => uint256) public pendingAssets;
 
     function redeem(address owner, uint256 shares) external {
+        uint256 assetsLocked = shares * totalAssets / totalSupply;
         balanceOf[owner] -= shares;
         balanceOf[address(this)] += shares;
-        pendingShares[owner] += shares; // @> VULN: totalSupply and totalAssets still include this exit
+        pendingShares[owner] += shares;
+        pendingAssets[owner] += assetsLocked;
+        totalSupply -= shares;
+        totalAssets -= assetsLocked; // FIX: pending exit leaves the share price
     }
 
     function topOff(address user) external returns (uint256 assetsOut) {
         uint256 shares = pendingShares[user];
-        assetsOut = shares * price() / 1e18;
+        assetsOut = pendingAssets[user];
         pendingShares[user] = 0;
+        pendingAssets[user] = 0;
         balanceOf[address(this)] -= shares;
-        totalSupply -= shares;
-        totalAssets -= assetsOut;
         asset.transfer(user, assetsOut);
     }
```

**Why it stops the exploit.** After both deposits, `totalSupply` and `totalAssets` are 200. Alice's 100-share `redeem` now locks 100 assets and writes both totals to 100. The PoC's own check `require(vault.totalSupply() == 200 ether, "supply stale")` fails, `run()` reverts, and the deposits are rolled back: Alice holds 0 and Bob holds 0. On the honest path the same accounting leaves the price at 1 after the redeem; 100 of later yield makes the price 2; `topOff` pays Alice the locked 100 and Bob withdraws 200.

**Provenance.** The recommendation is in [Pashov H-11](https://github.com/pashov/audits/blob/master/team/md/Omo-security-review_2025-01-25.md): exclude pending withdrawal tokens from the share price until they are finalized, so `totalSupply` and `totalAssets` reflect the vault. The PDF marks H-11 Resolved against `omo-protocol/omo-mvp` commit `d2e1c2fb65d30591b41fd83771218f1445d1a8ef`, but that repository returns 404, so the shipped source could not be inspected. The recommendation does not spell out settlement: paying `topOff` at the later price would still give the exit the yield. This patch locks the assets at redeem, removes them from the totals, and settles `topOff` at the locked amount. `OmoVaultFixed` is unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/53329-h-11-pending-withdrawal-tokens-in-redeem-affect-share-price.sol](patch/src/test/53329-h-11-pending-withdrawal-tokens-in-redeem-affect-share-price.sol); [test/53329-h-11-pending-withdrawal-tokens-in-redeem-affect-share-price_patch.sol](test/53329-h-11-pending-withdrawal-tokens-in-redeem-affect-share-price_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_pending_redeem_takes_half_the_yield` (control, original code) | PASS: price 1.5, Alice 150, Bob 150 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `supply stale`; Alice paid 0, Bob paid 0 |
| `test_patched_pendingRedeemLeavesThePrice` (functionality) | PASS: after redeem, totals are 100 and price is 1; after 100 of yield, price is 2; Alice receives 100 and Bob receives 200 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed vault. "Go to the fix" stops on `totalAssets -= assetsLocked` in `redeem`.

## How to reproduce

```bash
cd 53329-h-11-pending-withdrawal-tokens-in-redeem-affect-share-price_exp
forge test -vv
```

`test_exploit_pending_redeem_takes_half_the_yield` asserts the price is 1.5 and both users receive 150. `test_control_redeem_locks_the_price` asserts Alice receives 100 and Bob receives 200.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/53329-h-11-pending-withdrawal-tokens-in-redeem-affect-share-price.md
- Pashov review: https://github.com/pashov/audits/blob/master/team/md/Omo-security-review_2025-01-25.md
- Quoted lines: `redeem`, the share transfer that does not update `totalSupply` or `_totalAssets`
