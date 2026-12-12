# Panoptic: BuilderWallet init() is unprotected and re-initializable

> **Vulnerability classes:** vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable code is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/code-423n4/2025-12-panoptic/blob/a4361d6d8dc6420c09187d80ea1a7ce851d1ca36/contracts/RiskEngine.sol# -->

## Root cause

BuilderWallet.init() has no access control and no only-once guard, so an attacker re-calls init(attacker) to overwrite builderAdmin, then passes sweep()'s msg.sender==builderAdmin check and transfers out the wallet's entire ERC20 balance - draining 500e18 of protocol-distributed builder fees to the attacker.

```solidity
    function init(address _builderAdmin) external { // @> VULN (this line)
```

## Why it's exploitable here

BuilderWallet.init() has no access control and no only-once guard, so an attacker re-calls init(attacker) to overwrite builderAdmin, then passes sweep()'s msg.sender==builderAdmin check and transfers out the wallet's entire ERC20 balance - draining 500e18 of protocol-distributed builder fees to the attacker.

## Attack path

```mermaid
flowchart TD
  S0["Vulnerable line"]
  S1["Step"]
  S2["Step"]
  S3["Step"]
  S4["Step"]
  H["BuilderWallet.init() has no access control and no only-once "]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L68** — Vulnerable line: Executes `bool ok = IERC20(token).transfer(to, bal);`
2. **L69** — Step: Executes `if (!ok) {`
3. **L71** — Step: Executes `revert Errors.TransferFailed(token, address(this), bal, bal);`
4. **L79** — Step: Executes `string public name = 'Panoptic Builder Fee Token';`
5. **L82** — Step: Executes `uint256 public totalSupply;`
6. **L84** — Step: Executes `mapping(address => mapping(address => uint256)) public allowance;`

## Fix

**Let BuilderWallet.init() run only once and gate admin changes on the current admin.** `init()`
now reverts with `AlreadyInitialized()` once `builderAdmin` is set and rejects `address(0)`; a new
`setBuilderAdmin()` lets only the current admin hand the wallet over. The storage layout and
`sweep()` are unchanged; the two errors are added to the PoC's minimal `Errors` library.
This is the fix Panoptic shipped for this finding
([panoptic-v2-core commit 249fb90](https://github.com/panoptic-labs/panoptic-v2-core/commit/249fb9051db9beba531866d932c05e12527b258a),
"fix: [S-16] protect builderWallet.init").

```diff
 library Errors {
     error NotBuilder();
     error TransferFailed(address token, address from, uint256 amount, uint256 balance);
+    error AlreadyInitialized(); // FIX: added with the S-16 fix (Errors.sol)
+    error ZeroAddress();
 }
 
     // ...
 
-    function init(address _builderAdmin) external { // @> VULN: no access control and no only-once guard — anyone can re-call init and overwrite builderAdmin
+    function init(address _builderAdmin) external {
+        if (builderAdmin != address(0)) revert Errors.AlreadyInitialized(); // FIX: init runs only once
+        if (_builderAdmin == address(0)) revert Errors.ZeroAddress();
+
         builderAdmin = _builderAdmin;
     }
 
+    function setBuilderAdmin(address newAdmin) external { // FIX: admin rotation, gated by the current admin
+        if (msg.sender != builderAdmin) revert Errors.NotBuilder();
+        if (newAdmin == address(0)) revert Errors.ZeroAddress();
+        builderAdmin = newAdmin;
+    }
+
```

**Why it stops the exploit.** The attack needs the second `init(attacker)` call to overwrite
`builderAdmin`, so that `sweep()`'s `msg.sender == builderAdmin` check passes. With the fix,
`builderAdmin` is already `0xBEEF` (set by the deploy-time `init`), so the second call reverts with
`AlreadyInitialized()`. The revert unwinds `run()`: the attacker never becomes admin, `sweep()` is
never reached, and the wallet keeps all 500 pFEE (attacker profit 0 instead of 500e18). The
honest builder can still sweep its fees.

**Provenance.** Code4rena's report records that Panoptic mitigated the finding ("Protect
`builderWallet.init`") and the mitigation review confirmed it. The patch applies the
`BuilderWallet` part of commit 249fb90 verbatim (the two guards in `init()` and the new
`setBuilderAdmin()`); the commit also renames errors and changes other contracts, which are not
part of this bug and are left out.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65025-h-01-builderwallet-init-is-unprotectedre-initializable-enabl.sol](patch/src/test/65025-h-01-builderwallet-init-is-unprotectedre-initializable-enabl.sol);
[test/65025-h-01-builderwallet-init-is-unprotectedre-initializable-enabl_patch.sol](test/65025-h-01-builderwallet-init-is-unprotectedre-initializable-enabl_patch.sol)
runs the same `Exploit` against it.

```bash
cd evm-hack-registry/65025-h-01-builderwallet-init-is-unprotectedre-initializable-enabl_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_unprotectedInit_drainsBuilderFees` (control, original code) | PASS: attacker becomes `builderAdmin` and sweeps 500e18 pFEE; wallet left at 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `AlreadyInitialized()`; `builderAdmin` stays `0xBEEF`, wallet keeps 500e18 pFEE, attacker gets 0 |
| `test_patched_builderCanStillSweep` (functionality) | PASS: a stranger's `sweep()` reverts with `NotBuilder()`; the builder sweeps all 500e18 pFEE |
| `test_patched_initOnceAndAdminRotation` (functionality) | PASS: first `init` works, zero admin and re-init revert; only the admin can call `setBuilderAdmin()` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed wallet. "Go to the fix" stops on the `AlreadyInitialized()` guard in
`init()` that now reverts.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 65025-h-01-builderwallet-init-is-unprotectedre-initializable-enabl_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
