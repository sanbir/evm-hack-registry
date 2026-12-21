# InfiniFi — Referencing the gateway balance in `increaseUnwindingEpochs` can DoS the function

> **Vulnerability classes:** dos-resistance · dos/lockup · impact/dos/permanent

> **Reproduction:** self-contained Foundry PoC with only `forge-std` — no fork.
> [output.txt](output.txt) · [test/55052-…_exp.sol](test/55052-referencing-the-gateway-balance-in-lockingcontrollerincrease_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55052-referencing-the-gateway-balance-in-lockingcontrollerincrease.md -->
<!-- date: 2025-03 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/spearbit` · `severity/high` · genome: `dos-resistance` · `dos/lockup` · `impact/dos/permanent`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — blind transfers of locked-position tokens to the gateway DoS `increaseUnwindingEpochs` for everyone |
| **Protocol** | InfiniFi Contracts — `LockingController.increaseUnwindingEpochs` |
| **Vulnerable code** | Uses gateway's full `balanceOf` instead of the caller's share amount |
| **Bug class** | Wrong balance reference / transferable intermediate token |
| **Finding** | Spearbit — InfiniFi, March 2025 · #55052 · reporter **R0bert** |
| **Report** | [InfiniFi-Spearbit-Security-Review-March-2025.pdf](https://github.com/spearbit/portfolio/blob/master/pdfs/InfiniFi-Spearbit-Security-Review-March-2025.pdf) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/55052-referencing-the-gateway-balance-in-lockingcontrollerincrease.md) |
| **Fix** | commit 708f8bf — pass `balanceOf(msg.sender)` from the gateway |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. LockedPositionTokens are transferable until used to vote.
2. Bob transfers his position tokens to the gateway.
3. Alice deposits her own shares and approves only her amount, then calls `increaseUnwindingEpochs`.
4. Controller reads `balanceOf(gateway)` (= Alice+Bob) and tries to `burnFrom` more than Alice approved → revert. Alice is DoSed.

## Diagrams

```mermaid
sequenceDiagram
  participant Alice
  participant Bob
  participant GW as Gateway
  participant LC as LockingController
  Bob->>GW: transfer 1000 liUSD
  Alice->>GW: transfer 1000 liUSD + approve 1000
  Alice->>GW: increaseUnwindingEpochs
  GW->>LC: increaseUnwindingEpochs
  LC->>LC: amount = balanceOf gateway = 2000
  LC-->>GW: burnFrom reverts allowance 1000
  Note over Alice: DoSed while Bob dust remains
```

## Impact

Denial of service on epoch increases for all users while any third-party tokens sit on the gateway.

## Sources

- [AuditVault #55052](https://github.com/Auditware/AuditVault/blob/main/findings/55052-referencing-the-gateway-balance-in-lockingcontrollerincrease.md)
- [Spearbit InfiniFi March 2025](https://github.com/spearbit/portfolio/blob/master/pdfs/InfiniFi-Spearbit-Security-Review-March-2025.pdf)
- Reduced LockingController.increaseUnwindingEpochs from the finding (fixed in 708f8bf)

## Fix

**Burn the caller's shares instead of the gateway balance.** `Gateway.increaseUnwindingEpochs` reads `balanceOf(msg.sender)` and passes that amount into `LockingController.increaseUnwindingEpochs`. The controller burns that amount from the gateway. Its storage layout is unchanged. The controller function gains an `amount` argument; the gateway's external signature stays `increaseUnwindingEpochs(uint256,uint256)`. This is the fix infiniFi shipped ([708f8bf](https://github.com/InfiniFi-Labs/infinifi-contracts/commit/708f8bf277454a4306db910d02ba72cedd18ec67)), which Spearbit verified.

```diff
         balanceOf[from] -= amt;
         totalSupply -= amt;
     }
+
+    function transferFrom(address from, address to, uint256 amt) external returns (bool) {
+        uint256 allowed = allowance[from][msg.sender];
+        require(allowed >= amt, "transfer allowance");
+        allowance[from][msg.sender] = allowed - amt;
+        balanceOf[from] -= amt;
+        balanceOf[to] += amt;
+        return true;
+    }
 }

-    /// @dev Vulnerable increaseUnwindingEpochs (LockingController.sol#L253).
-    function increaseUnwindingEpochs(uint256 fromEpoch, uint256 toEpoch) external {
+    /// @dev Burns `amount` shares. The gateway passes the caller's balance (708f8bf).
+    function increaseUnwindingEpochs(uint256 fromEpoch, uint256 toEpoch, uint256 amount) external {
         require(msg.sender == gateway, "only gateway");
         LockedPositionToken fromTok = shareToken[fromEpoch];
         LockedPositionToken toTok = shareToken[toEpoch];
-
-        // FIX: gateway should pass uint256 shares = liusd.balanceOf(msg.sender).
-        uint256 amount = fromTok.balanceOf(gateway); // @> VULN: gateway balance includes blind transfers
-
-        fromTok.burnFrom(gateway, amount);
+        fromTok.burnFrom(gateway, amount); // FIX: caller shares, not balanceOf(gateway)
         toTok.mint(gateway, amount);
     }

     function increaseUnwindingEpochs(uint256 fromEpoch, uint256 toEpoch) external {
-        controller.increaseUnwindingEpochs(fromEpoch, toEpoch);
+        LockedPositionToken fromTok = controller.shareToken(fromEpoch);
+        uint256 shares = fromTok.balanceOf(msg.sender); // caller's shares, not the gateway balance
+        if (shares > 0) {
+            fromTok.transferFrom(msg.sender, address(this), shares);
+            fromTok.approve(address(controller), shares);
+        }
+        controller.increaseUnwindingEpochs(fromEpoch, toEpoch, shares);
         LockedPositionToken toTok = controller.shareToken(toEpoch);
         uint256 bal = toTok.balanceOf(address(this));
         if (bal > 0) {
-            // Would return to msg.sender on success — never reached under the bug.
             toTok.transfer(msg.sender, bal);
         }
     }
```

**Why it stops the exploit.** The recorded `run()` calls the gateway from the exploit contract, which holds 0 shares, while the gateway holds 2000 epoch-10 tokens and has approved the controller for 1000. The controller now burns the passed 0, so `burnFrom` does not revert. `run()` then hits `require(aliceIncreaseReverted, "harm not demonstrated: alice should be DoSed")` and reverts. The run rolls back: gateway balance 0, total supply 0. A caller who holds 1000 shares and approves the gateway still receives 1000 epoch-12 tokens while 1000 of someone else's epoch-10 tokens stay on the gateway.

**Provenance.** Spearbit's recommendation is that the gateway pass `liusd.balanceOf(msg.sender)` into the controller, which needs an interface change. infiniFi's response is "Fixed in 708f8bf"; Spearbit marked the fix verified ([Cantina](https://cantina.xyz/portfolio/d6c09146-05b0-4784-943e-17171b921edd)). The commit is no longer publicly readable. The deployed `LockingController` burns the passed `_shares` from `msg.sender` and returns when `_shares` is 0. This reduction burns the passed amount, including a `burnFrom` of 0, so the burn line is on the path this run takes. `transferFrom` was added on the reduced token, which previously had only `transfer`, so a caller who still holds shares can be pulled the way the audit PoC approves and then calls.

**Verified with Foundry.** The patched copy is [patch/src/test/55052-referencing-the-gateway-balance-in-lockingcontrollerincrease.sol](patch/src/test/55052-referencing-the-gateway-balance-in-lockingcontrollerincrease.sol); [test/55052-referencing-the-gateway-balance-in-lockingcontrollerincrease_patch.sol](test/55052-referencing-the-gateway-balance-in-lockingcontrollerincrease_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `run()` completes, which requires the increase to have reverted |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `harm not demonstrated: alice should be DoSed`; after rollback the gateway balance is 0 and total supply is 0 |
| `test_patched_callerSharesMoveDespiteDust` (functionality) | PASS: a zero-share call leaves 1000 epoch-10 tokens on the gateway; the holder of 1000 shares receives 1000 epoch-12 tokens and the 1000 dust stays |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same `run()` against the fixed controller. "Go to the fix" stops on the `burnFrom` that uses the passed amount.
