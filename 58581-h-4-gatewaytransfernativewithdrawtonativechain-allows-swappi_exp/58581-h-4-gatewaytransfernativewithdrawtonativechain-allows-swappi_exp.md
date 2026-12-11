# DODO Cross-Chain DEX — `withdrawToNativeChain` swaps arbitrary ZRC20 inventory

> **Vulnerability classes:** vuln/access-control/broken-logic · vuln/loss-of-funds/direct-drain · vuln/logic/missing-token-match

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/58581-h-4-gatewaytransfernativewithdrawtonativechain-allows-swappi_exp.sol](test/58581-h-4-gatewaytransfernativewithdrawtonativechain-allows-swappi_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58581-h-4-gatewaytransfernativewithdrawtonativechain-allows-swappi.md -->
<!-- date: 2025-05 -->

**AuditVault taxonomy:** `severity/high` · `sector/bridge` · `sector/dex` · `platform/sherlock` · `bridge-message-validation` · `direct-drain`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — deposit cheap ZRC20, set `params.fromToken` to a different high-value token held by the gateway, drain it via mixSwap |
| **Protocol** | DODO Cross-Chain DEX — GatewayTransferNative (`_doMixSwap`) |
| **Vulnerable code** | `_doMixSwap`: `IZRC20(params.fromToken).approve(DODOApprove, amount)` with no `fromToken == zrc20` check |
| **Bug class** | Message-controlled swap input ignores deposited token |
| **Finding** | Sherlock 2025-05-dodo-cross-chain-dex · #58581 · reporter **HeckerTrieuTien** (and others) |
| **Report** | [sherlock-audit/2025-05-dodo-cross-chain-dex-judging](https://github.com/sherlock-audit/2025-05-dodo-cross-chain-dex-judging) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/58581-h-4-gatewaytransfernativewithdrawtonativechain-allows-swappi.md) |
| **Status** | Audit finding — fixed in PR 33. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `withdrawToNativeChain` decodes DODO `MixSwapParams` from the user `message`.
2. `_doMixSwap` approves `params.fromToken` for the **deposited** `amount` — no check that `fromToken == zrc20`.
3. Attacker deposits 1 DAI, sets `fromToken = ETH` (gateway inventory), swaps 1 ETH → 2500 DAI.
4. Gateway loses 1 ETH; attacker receives 2500 DAI. Fix: require `fromToken == zrc20` and `fromTokenAmount <= amount`.

---

## The vulnerable code

```solidity
function _doMixSwap(...) internal returns (uint256 outputAmount) {
    // FIX: require(fromToken == zrc20);
    MockERC20(fromToken).approve(dodoApprove, amount); // @> VULN
    return dodoRouteProxy.mixSwap(fromToken, toToken, fromTokenAmount);
}
```

---

## Root cause

The deposit (`zrc20`, `amount`) and the swap input (`params.fromToken`, `params.fromTokenAmount`) are independent user inputs. Approving `fromToken` with the deposit amount spends the **gateway's** balance of whatever token the message names — not necessarily what the user paid in.

## Preconditions

- Gateway holds a valuable ZRC20 (refunds / prior ops).
- DODO route liquidity exists for `fromToken → toToken`.
- Attacker holds enough cheaper ZRC20 to set a large enough approve/amount.

## Attack walkthrough

1. Gateway holds 1 ETH.ETH; router has 2500 DAI liquidity at 1 ETH = 2500 DAI.
2. Attacker deposits 1 DAI, message: `fromToken=ETH`, `toToken=DAI`, `fromTokenAmount=1e18`.
3. `_doMixSwap` approves ETH and swaps gateway's 1 ETH → 2500 DAI.
4. Withdraw sends 2500 DAI to the attacker; 1 DAI sits unused on the gateway.

## Diagrams

```mermaid
flowchart TD
    A["Deposit 1 DAI.ETH"] --> B["_doMixSwap"]
    B --> C["approve fromToken=ETH amount=1e18"]
    C --> D["mixSwap ETH to DAI"]
    E["Gateway ETH inventory"] --> D
    D --> F["Withdraw 2500 DAI to attacker"]
```

## Impact

Direct drain of any ZRC20 held by `GatewayTransferNative` (and the same pattern on related entrypoints). Profit scales with the price gap between deposit token and drained inventory.

## Fix

**Require the swap input to be the deposited token and amount.** `withdrawToNativeChain` now
checks `zrc20 == fromToken` and `amount == fromTokenAmount` before calling `_doMixSwap`, with the
revert messages DODO shipped. The two former `// FIX:` comment lines become the checks and the
comments on the approve line are updated; storage, the external interface and the code of
`_doMixSwap` are unchanged. This is the fix DODO shipped
([PR 33, commit 727f3c0](https://github.com/Skyewwww/omni-chain-contracts/pull/33/commits/727f3c0811b357e8691872ffd6ad091055f45a43)).

```diff
     ) external {
         require(MockERC20(zrc20).transferFrom(msg.sender, address(this), amount), "in");
 
-        // FIX: require(fromToken == zrc20, "fromToken mismatch");
-        // FIX: require(fromTokenAmount <= amount, "amount");
+        require(zrc20 == fromToken, "INVALID_TOKEN_ADDRESS: TOKEN_NOT_MATCH"); // FIX: swap only the deposited token
+        require(amount == fromTokenAmount, "INVALID_TOKEN_AMOUNT: AMOUNT_NOT_MATCH"); // FIX: swap exactly the deposit
         uint256 outputAmount = _doMixSwap(fromToken, toToken, amount, fromTokenAmount);
         _withdraw(toToken, receiver, outputAmount);
     }
 
     function _doMixSwap(address fromToken, address toToken, uint256 amount, uint256 fromTokenAmount)
         internal
         returns (uint256 outputAmount)
     {
-        // Approves the user-chosen fromToken using the deposited `amount` as allowance —
-        // spends the gateway's own balance of fromToken when it differs from zrc20.
-        MockERC20(fromToken).approve(dodoApprove, amount); // @> VULN: approves params.fromToken (message-controlled) with deposited amount — no check that fromToken == zrc20, drains gateway inventory of a different ZRC20
+        // withdrawToNativeChain now guarantees fromToken == zrc20 and fromTokenAmount == amount,
+        // so this approval only ever covers the tokens the caller just deposited.
+        MockERC20(fromToken).approve(dodoApprove, amount);
         return dodoRouteProxy.mixSwap(fromToken, toToken, fromTokenAmount);
     }
```

**Why it stops the exploit.** The attack deposits 1 DAI.ETH but names the gateway's ETH.ETH as
`fromToken`, so the approval and the swap spend the gateway's own inventory. With the fix the
first check fails (DAI deposited, ETH named) and the call reverts with
`INVALID_TOKEN_ADDRESS: TOKEN_NOT_MATCH` before anything is approved: the gateway keeps its 1 ETH,
the router keeps its 2500 DAI, the attacker receiver gets 0 DAI and the 1 DAI deposit is rolled
back. The amount check closes the same hole for a matching token: a swap larger than the deposit
would spend the gateway's own balance of that token, and now reverts with
`INVALID_TOKEN_AMOUNT: AMOUNT_NOT_MATCH`.

**Provenance.** The Sherlock issue recommends requiring `fromToken == zrc20` and
`fromTokenAmount <= amount`. DODO's fix (PR 33) is stricter: it requires
`zrc20 == params.fromToken`, `decoded.targetZRC20 == params.toToken` and
`amount == params.fromTokenAmount`, and approves `params.fromTokenAmount`. The patch adopts the two
input checks with the shipped messages. This reduction pays out `toToken` directly and has no
separate `targetZRC20`, so the output-token check has nothing to compare; and once
`amount == fromTokenAmount` is enforced, approving `amount` is the same as approving
`fromTokenAmount`, so the approve call is left as it was.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58581-h-4-gatewaytransfernativewithdrawtonativechain-allows-swappi.sol](patch/src/test/58581-h-4-gatewaytransfernativewithdrawtonativechain-allows-swappi.sol);
[test/58581-h-4-gatewaytransfernativewithdrawtonativechain-allows-swappi_patch.sol](test/58581-h-4-gatewaytransfernativewithdrawtonativechain-allows-swappi_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_swapArbitraryZrc20` (control, original code) | PASS: 1 DAI deposited, gateway's 1 ETH swapped, 2500 DAI to the attacker |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `INVALID_TOKEN_ADDRESS: TOKEN_NOT_MATCH`; gateway keeps 1 ETH, attacker receiver 0 DAI |
| `test_patched_matchedSwapStillWorks` (functionality) | PASS: deposit 1 DAI, swap exactly 1 DAI, receive 1 ETH; gateway inventory untouched |
| `test_patched_swapLargerThanDepositReverts` (amount check) | PASS: 1 DAI deposited, 11 DAI swap requested, reverts with `INVALID_TOKEN_AMOUNT: AMOUNT_NOT_MATCH`; gateway keeps its 10 DAI |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed gateway. "Go to the fix" stops on the `fromToken` check that now
reverts.

## Sources

- [AuditVault finding #58581](https://github.com/Auditware/AuditVault/blob/main/findings/58581-h-4-gatewaytransfernativewithdrawtonativechain-allows-swappi.md)
- [Sherlock judging issue #681](https://github.com/sherlock-audit/2025-05-dodo-cross-chain-dex-judging/issues/681)
- Reduced source: [sherlock-audit/2025-05-dodo-cross-chain-dex](https://github.com/sherlock-audit/2025-05-dodo-cross-chain-dex/blob/main/omni-chain-contracts/contracts/GatewayTransferNative.sol) — `GatewayTransferNative._doMixSwap` / `withdrawToNativeChain`
