# Remora Pledge: PaymentSettler can change its stablecoin but RemoraToken can't, permanently DoSing fee-bearing transfers

> **Vulnerability classes:** `denial-of-service`, `state-desynchronization`, `missing-setter`
> **Reproduction:** A faithful minimal reproduction with the vulnerable function reproduced VERBATIM (marked `@>`), local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61177-paymentsettler-can-change-stablecoin-but-remoratoken-cant-re.md -->
<!-- date: 2025-07 -->

## Root cause

`RemoraToken` and `PaymentSettler` each store their own `stablecoin` address, and a core invariant requires the two to stay equal. `PaymentSettler` exposes a setter to change its `stablecoin`; `RemoraToken` does not — the inherited `DividendManager.changeStablecoin` was commented out when `PaymentSettler` was introduced. So once the settler's stablecoin is changed, `RemoraToken.stablecoin` can never catch up and the two diverge forever.

```solidity
contract PaymentSettler {
    address public stablecoin;

    function changeStablecoin(address newStablecoin) external {
        if (newStablecoin == address(0)) revert InvalidAddress();
        stablecoin = newStablecoin; // @> changes PaymentSettler.stablecoin; RemoraToken.stablecoin has no setter -> permanent mismatch
    }

    function settleTransferFee(address tokenStablecoin, address payer, uint256 fee) external {
        require(tokenStablecoin == stablecoin, "STABLECOIN_MISMATCH"); // reverts once RemoraToken diverges
        MiniToken(stablecoin).transferFrom(payer, address(this), fee);
    }
}

contract RemoraToken {
    address public stablecoin; // make sure same stablecoin is used here that is used in payment settler
    // ...no changeStablecoin: it was removed when PaymentSettler was introduced
}
```

The marked assignment mutates one side of a two-sided invariant that has no mechanism to update the other side.

## Why it's exploitable here

- **Attacker-controlled input, no counterpart guard:** the `restricted` `changeStablecoin` mutates `PaymentSettler.stablecoin`, but there is no corresponding setter on `RemoraToken` and no cross-contract sync, so the equality invariant is silently broken.
- **The invariant is load-bearing:** `settleTransferFee` hard-requires `tokenStablecoin == stablecoin`. The moment the addresses differ, that `require` reverts on every call.
- **Users fund the loss as permanent liveness:** every fee-bearing `RemoraToken` transfer routes through `settleTransferFee`, so all such transfers brick — a protocol-wide DoS on core token functionality, not a one-off.
- **Systemic and irreversible in-place:** because `RemoraToken` has no way to re-align, the only recovery is redeployment/upgrade; normal operation cannot restore the invariant.

## Attack path

```mermaid
flowchart TD
    A["Deploy: PaymentSettler and RemoraToken both point at OLD-USD"] --> B["Admin calls PaymentSettler.changeStablecoin(USDC)"]
    B --> C["PaymentSettler.stablecoin = USDC"]
    C --> D["RemoraToken.stablecoin still OLD-USD; no setter to update it"]
    D --> E["Permanent divergence between the two stablecoin addresses"]
    E --> F["User calls RemoraToken.transferWithFee, which settles via PaymentSettler"]
    F --> G["settleTransferFee require(tokenStablecoin == stablecoin) reverts: fee-bearing transfers DoSed forever"]
```

## Marked-line walkthrough (Playground)

1. **Line 77** — `changeStablecoin` runs and updates `PaymentSettler`'s stablecoin (the assignment on line 78). `RemoraToken.stablecoin` has no setter and cannot follow, creating a permanent mismatch between the two contracts.
2. **Line 85 (VULN)** — every fee-bearing transfer settles through `require(tokenStablecoin == stablecoin)`; with the two stablecoins now diverged this check reverts, DoSing all fee-bearing `RemoraToken` transfers.

## PoC

```bash
cd 61177-paymentsettler-can-change-stablecoin-but-remoratoken-cant-_exp
forge test -vv
```

The exploit test performs the admin `changeStablecoin`, then asserts that `RemoraToken.transferWithFee(100e18)` reverts on the stablecoin mismatch and mints `100e18` DOS-MARKER to the DoS probe to record the blocked-transfer magnitude; the fixed-variant control runs the identical admin action and asserts the same transfer succeeds with `0` blocked, because `FixedRemoraToken` reads the settler's live stablecoin instead of storing its own. Served at `/hacks/61177-paymentsettler-can-change-stablecoin-but-remoratoken-cant-/`.

## Remediation

Keep `RemoraToken` and `PaymentSettler` on the same stablecoin. The cleanest fix is to remove `stablecoin` from `RemoraToken` entirely and make `PaymentSettler` the single source of truth, routing all transfers through it (this is what Remora shipped in commit `ced21ba`).

```diff
 contract RemoraToken {
-    address public stablecoin; // make sure same stablecoin is used here that is used in payment settler
     PaymentSettler public settler;

+    // Single source of truth: always read the settler's current stablecoin.
+    function stablecoin() public view returns (address) {
+        return settler.stablecoin();
+    }

     function transferWithFee(address to, uint256 amount) external {
         uint256 fee = amount / 10;
-        settler.settleTransferFee(stablecoin, msg.sender, fee);
+        settler.settleTransferFee(stablecoin(), msg.sender, fee);
         require(balanceOf[msg.sender] >= amount, "BALANCE");
         balanceOf[msg.sender] -= amount;
         balanceOf[to] += amount;
     }
 }
```

With the stablecoin read live from `PaymentSettler`, `changeStablecoin` updates both views atomically and the `settleTransferFee` invariant can never be broken. (If a stored copy must be kept, expose a matching setter that only the settler can drive, and account for the fact that swapping to a stablecoin with different decimals corrupts protocol accounting — see Remora's related decimal findings.)

## Fix

**Remove RemoraToken's copy of the stablecoin and settle fees in PaymentSettler's own stablecoin.**
`RemoraToken` no longer stores a `stablecoin`, and `PaymentSettler.settleTransferFee` drops its
`tokenStablecoin` argument and the equality check: it pulls the fee in its own current `stablecoin`.
This is the shape of the fix Remora shipped in commit `ced21ba`, as described in the
[Cyfrin report](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-07-04-cyfrin-remora-pledge-v2.0.md).
`changeStablecoin`, `MiniToken` and the `Exploit` are unchanged; `RemoraToken`'s constructor keeps
its (now unused) stablecoin parameter so the same deployment code still compiles.

```diff
-    /// @notice Core fee settlement. Requires the caller's (RemoraToken's)
-    ///         stablecoin to match this settler's stablecoin. Reverts forever
-    ///         once the two diverge -> DoS on every fee-bearing transfer.
-    function settleTransferFee(address tokenStablecoin, address payer, uint256 fee) external {
-        require(tokenStablecoin == stablecoin, "STABLECOIN_MISMATCH"); // reverts once RemoraToken diverges
+    /// @notice Core fee settlement, always in this settler's own stablecoin.
+    ///         RemoraToken keeps no copy of the stablecoin, so there is nothing
+    ///         that can diverge when changeStablecoin() runs.
+    function settleTransferFee(address payer, uint256 fee) external {
+        // FIX: no token-side stablecoin to compare; PaymentSettler is the single source of truth
         MiniToken(stablecoin).transferFrom(payer, address(this), fee);
     }
 }
 
-/// @dev VULNERABLE RemoraToken. Has a `stablecoin` member with the finding's
-///      exact intent comment, and NO way to update it.
+/// @dev PATCHED RemoraToken. The `stablecoin` member is removed: transfer fees
+///      are settled by PaymentSettler, which owns the only stablecoin address.
 contract RemoraToken {
-    address public stablecoin; // make sure same stablecoin is used here that is used in payment settler
+    // FIX: no `stablecoin` member (Remora commit ced21ba); PaymentSettler.stablecoin is the only copy
     PaymentSettler public settler;
     mapping(address => uint256) public balanceOf;
 
-    constructor(address _stablecoin, address _settler) {
-        stablecoin = _stablecoin;
+    constructor(address /* stablecoin: owned by PaymentSettler */, address _settler) {
+        // FIX: the stablecoin argument is no longer stored
         settler = PaymentSettler(_settler);
     }
 
     function mint(address to, uint256 amount) external {
         balanceOf[to] += amount;
     }
 
     /// @notice Core function: transfer tokens, charging a fee settled in the
     ///         stablecoin through PaymentSettler. DoS'd once stablecoins diverge.
     function transferWithFee(address to, uint256 amount) external {
         uint256 fee = amount / 10;
-        settler.settleTransferFee(stablecoin, msg.sender, fee);
+        settler.settleTransferFee(msg.sender, fee); // FIX: fee settled in the settler's current stablecoin
         require(balanceOf[msg.sender] >= amount, "BALANCE");
```

**Why it stops the exploit.** The DoS needs two stored stablecoin addresses that can drift apart and
a check that they are equal. With the fix there is one address, in `PaymentSettler`. After the same
`changeStablecoin(USDC)` call, `transferWithFee(0xBEEF, 100e18)` no longer reverts with
`STABLECOIN_MISMATCH`: the settler pulls the 10e18 fee in USDC and the 100e18 tokens move. The
`Exploit`'s catch branch never runs, so `dosOccurred` stays false and 0 DOS-MARKER is minted to the
probe (100e18 on the original code).

**Provenance.** Cyfrin recommended keeping both contracts on one stablecoin, most simply by removing
`stablecoin` from `RemoraToken` and having `PaymentSettler` perform the transfers. Remora's response:
fixed in commit
[`ced21ba`](https://github.com/remora-projects/remora-smart-contracts/commit/ced21ba9758b814eb48a09a5e792aa89cc87e8f5)
by removing `stablecoin` from `RemoraToken`, moving the transfer-fee logic into `PaymentSettler` and
having `RemoraToken` call `PaymentSettler::settleTransferFee`; Cyfrin verified it. The commit is not
publicly reachable, so the patch follows that description applied to this PoC's model rather than
the commit's code. The Remediation section above sketches a different variant (a `stablecoin()` view
that reads the settler); that is the PoC's `FixedRemoraToken` control, not what Remora shipped.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/61177-paymentsettler-can-change-stablecoin-but-remoratoken-cant-.sol](patch/src/test/61177-paymentsettler-can-change-stablecoin-but-remoratoken-cant-.sol);
[test/61177-paymentsettler-can-change-stablecoin-but-remoratoken-cant-_patch.sol](test/61177-paymentsettler-can-change-stablecoin-but-remoratoken-cant-_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_stablecoin_mismatch_dos` (control, original code) | PASS: the transfer reverts on the mismatch; 100e18 blocked and 100e18 DOS-MARKER at the probe |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: no DoS, 0 blocked, 0 DOS-MARKER; recipient gets 100e18 and the settler holds a 10e18 fee in the new stablecoin |
| `test_patched_transferFeeFollowsStablecoinChange` | PASS: a 100e18 transfer pays 10e18 in the old stablecoin; after `changeStablecoin` a 200e18 transfer pays 20e18 in the new one, with no update to the token |
| `test_patched_feeStillEnforced` | PASS: `changeStablecoin(0)` still reverts; a payer with no allowance in the current stablecoin cannot transfer |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contracts. "Go to the fix" stops in `settleTransferFee`, which now
pulls the fee in the settler's current stablecoin instead of reverting.

## References

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/61177-paymentsettler-can-change-stablecoin-but-remoratoken-cant-re.md
- Cyfrin report (Remora Pledge, 2025-07-04): https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-07-04-cyfrin-remora-pledge-v2.0.md
- Fix commit `ced21ba`: https://github.com/remora-projects/remora-smart-contracts/commit/ced21ba9758b814eb48a09a5e792aa89cc87e8f5
