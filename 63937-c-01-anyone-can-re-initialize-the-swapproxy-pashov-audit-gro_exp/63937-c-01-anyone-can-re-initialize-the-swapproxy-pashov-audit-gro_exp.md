# Anyone can re-initialize the swapProxy

> **Vulnerability classes:** vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable code is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: AuditVault finding 63937 -->

## Root cause

SwapImpl.initialize has no access control and no once-guard, so an attacker re-initializes the proxy with a malicious permit2; initialize then approves it for all the proxy's WETH, letting the attacker drain 100 WETH of royalties.

```solidity
    function initialize( // @> VULN (this line)
```

## Why it's exploitable here

SwapImpl.initialize has no access control and no once-guard, so an attacker re-initializes the proxy with a malicious permit2; initialize then approves it for all the proxy's WETH, letting the attacker drain 100 WETH of royalties.

## Attack path

```mermaid
flowchart TD
  S0["Step"]
  S1["Step"]
  S2["Vulnerable line"]
  S3["Step"]
  S4["Step"]
  H["SwapImpl.initialize has no access control and no once-guard,"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L32** — Step: Executes `contract WETH9 is IERC20 {`
2. **L34** — Step: Executes `string public symbol = 'WETH';`
3. **L73** — Vulnerable line: Executes `$.FEE_TIER = _feeTier;`
4. **L77** — Step: Executes `IPermit2(_permit2).approve(address($.WETH), _universalRouter, type(uint160).max, type(uint48).max);`
5. **L86** — Step: Executes `contract MaliciousPermit2 is IPermit2 {`
6. **L87** — Step: Executes `function approve(address, address, uint160, uint48) external {}`

## Fix

**Let SwapImpl.initialize() run only once.** `initialize()` now reverts with
`AlreadyInitialized()` once it has run, tracked by an `initialized` flag appended after the
existing state. The rest of the function, its parameters and the existing storage layout are
unchanged; the deployment-time call still configures the proxy.

```diff
 contract SwapImpl {
     using SafeERC20 for IERC20;
 
+    error AlreadyInitialized(); // FIX: raised by any initialize() after the first
+
     struct Layout {
         address router;
         address permit2;
         IERC20 WETH;
         uint24 FEE_TIER;
         uint16 SLIPPAGE_BPS;
     }
     Layout internal $;
+    bool internal initialized; // FIX: once-guard, appended after the existing state
 
-    function initialize( // @> VULN: no access control and no already-initialized guard — anyone can call this again after deployment
+    function initialize( // FIX: runs once; any later call reverts with AlreadyInitialized()
         address _universalRouter,
         address _permit2,
         address _weth,
         uint24 _feeTier,
         uint16 _slippageBps
     ) external {
+        if (initialized) revert AlreadyInitialized(); // FIX: re-initialization is rejected
+        initialized = true;
+
         $.router = _universalRouter;
         $.permit2 = _permit2;
         $.WETH = IERC20(_weth);
```

**Why it stops the exploit.** The attack needs a second `initialize()` call that installs the
attacker's contract as `permit2`, because that call is what makes the proxy
`safeApprove` it for all of its WETH. With the fix the first, deployment-time call sets
`initialized`, and the attacker's call reverts with `AlreadyInitialized()` before any state is
written or any approval is granted. The malicious `permit2` gets no allowance, `drain` never
runs, and `run()` reverts as a whole: the attacker ends with 0 WETH instead of the proxy's
100 WETH of royalties.

**Provenance.** Pashov Audit Group recommended making `initialize()` revert once it has run,
following the protocol's own `WishWishToken.init()` pattern, which reverts with
`AlreadyInitialized()` when `owner()` is already set and initializes the owner at the end
([report, C-01](https://github.com/pashov/audits/blob/master/team/md/WishWish-security-review_2025-11-04.md)).
The report marks C-01 *Resolved* at fixes-review commit `58b0c86` of `Sofamon/wishwish-contracts`,
but that repository is not public, so the shipped code could not be checked. This PoC's
`SwapImpl` has no owner, so the patch uses a dedicated `initialized` flag in the role the owner
slot plays in the recommended pattern.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63937-c-01-anyone-can-re-initialize-the-swapproxy-pashov-audit-gro.sol](patch/src/test/63937-c-01-anyone-can-re-initialize-the-swapproxy-pashov-audit-gro.sol);
[test/63937-c-01-anyone-can-re-initialize-the-swapproxy-pashov-audit-gro_patch.sol](test/63937-c-01-anyone-can-re-initialize-the-swapproxy-pashov-audit-gro_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_reinitSwapProxy_drainsWeth` (control, original code) | PASS: the re-initialized proxy approves the malicious `permit2`; 100 WETH drained |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `AlreadyInitialized()`; attacker holds 0 WETH, the malicious `permit2` has no allowance |
| `test_patched_reinitRevertsAndRoyaltiesStay` | PASS: re-initialization by an outside account reverts, `drain` fails with `insufficient allowance`; the proxy keeps its 100 WETH and its honest router and `permit2` |
| `test_patched_firstInitializeStillWorks` (functionality) | PASS: the first `initialize()` stores the router and `permit2` and grants the unlimited WETH allowance; the configured `permit2` can pull the proxy's WETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `SwapImpl`. "Go to the fix" stops on the once-guard in the
attacker's `initialize()` call, which now reverts.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 63937-c-01-anyone-can-re-initialize-the-swapproxy-pashov-audit-gro_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
