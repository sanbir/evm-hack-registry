# Bebop Router: exactIn settle pays the relayer instead of the user

> **Vulnerability classes:** `vuln/logic/missing-check`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66835-beboproutersettle-lets-relayers-steal-exactin-user-input-by.md -->
<!-- date: 2026-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | User pays 1000 USDC and receives 0 WETH. Relayer receives 0.5 WETH |
| **Vulnerable contract** | `BebopRouter.settle` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · local · 2026-06 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | PMM calldata omitted from the signed hash, and exactIn has no output floor |

## TL;DR

The user signs a router order for 1000 USDC in and a 0.5 WETH quote, with `limitAmount` 0. The hash does not include the PMM calldata. The relayer submits a PMM order whose receiver is the relayer. The router pulls the user's USDC, the maker sends 0.5 WETH to the relayer, and the exactIn minimum check is skipped because `limitAmount` is not negative.

## Background

Cyfrin's 12 June 2026 Bebop Router review. The report's redirect proof expects the user to spend 1000 USDC, receive 0 WETH, and the attacker to receive 0.5 WETH. Bebop fixed it in commit 9db95bc.

## The vulnerable code

```solidity
return keccak256(abi.encode(o.fromAmount, o.toAmount, o.limitAmount, o.fromToken, o.toToken, o.tokensOwner, o.receiver, o.routerNonce));
// ...
require(ERC20(order.toToken).transferFrom(pmm.maker, pmm.receiver, pmm.makerAmount), "maker");
require(!isExactOut || receiverAmount >= toAmountAfterFeeSlippage, "LimitAmountViolation"); // @> VULN: exactIn skips the quote floor
```

```diff
- require(!isExactOut || receiverAmount >= toAmountAfterFeeSlippage, "LimitAmountViolation");
+ require(receiverAmount >= toAmountAfterFeeSlippage, "LimitAmountViolation");
```

The report also requires the decoded PMM receiver to be the router.

## Root cause

Two checks that would have stopped the redirect are both absent. The signature does not bind the PMM receiver, and an exactIn order with `limitAmount == 0` treats a zero router balance as acceptable.

## Preconditions

- The user has signed an exactIn order with `limitAmount` 0 and has approved the router for 1000 USDC.
- A maker can pay 0.5 WETH and the relayer sets the PMM receiver to the relayer.
- The router signer and the user both accept the same order hash. This reduction checks the user hash only.

## Attack walkthrough

1. The user commits the hash of the router fields. The PMM bytes are not in it.
2. The relayer calls `settle` with `receiver = relayer` and `makerAmount = 0.5 ether`.
3. The hash check passes.
4. The router pulls 1000 USDC from the user.
5. The maker's 0.5 WETH is transferred to the relayer.
6. The router's WETH balance is 0. The exactIn floor is skipped. The user receives nothing.

## Diagrams

```mermaid
flowchart TD
    A["User signs 1000 USDC for a 0.5 WETH quote"] --> B["Hash omits the PMM calldata"]
    B --> C["Relayer sets the PMM receiver to themselves"]
    C --> D["Router pulls 1000 USDC"]
    D --> E["Maker WETH is sent to the relayer"]
    E --> F["VULN exactIn floor is skipped"]
    F --> G["User WETH is 0 and relayer holds 0.5 WETH"]
```

## Impact

The user loses the 1000 USDC they authorized and receives 0 WETH. The relayer receives the 0.5 WETH the quote described. The router's USDC balance is 1000e6.

## Remediation

Require the delivered output to meet `toAmountAfterFeeSlippage` for exactIn as well as exactOut, and require the PMM receiver to be the router before the external settlement.

## Fix

**Require the PMM output to go to the router and enforce the output floor on exactIn.** `settle` now rejects a PMM order whose `receiver` is not the router or whose `packedCommands` is non-zero, and checks `receiverAmount >= toAmountAfterFeeSlippage` for every order, not only exactOut. The unused `isExactOut` flag is removed. The signed hash, the storage and the external interface are unchanged. This is the fix Bebop shipped in [bebop-rfqa commit 9db95bc](https://github.com/bebop-dex/bebop-rfqa/commit/9db95bc2b423d9317c149e90a70ae51565e26367).

```diff
         require(pmm.takerAmount > 0 && pmm.makerAmount > 0, "UnexpectedAmount");
-        // receiver and packedCommands are decoded and then discarded
+        require(pmm.receiver == address(this), "InvalidPmmReceiver");
+        require(pmm.packedCommands == 0, "UnsupportedPmmCommand");
         require(ERC20(order.fromToken).transferFrom(order.tokensOwner, address(this), order.fromAmount), "pull"); // STORY4
         require(ERC20(order.toToken).transferFrom(pmm.maker, pmm.receiver, pmm.makerAmount), "maker"); // STORY5
         uint256 receiverAmount = ERC20(order.toToken).balanceOf(address(this));
-        bool isExactOut = order.limitAmount < 0;
         uint256 toAmountAfterFeeSlippage = order.toAmount;
-        require(!isExactOut || receiverAmount >= toAmountAfterFeeSlippage, "LimitAmountViolation"); // @> VULN: exactIn skips the quote floor
-        // FIX: require(receiverAmount >= toAmountAfterFeeSlippage, "LimitAmountViolation");
+        require(receiverAmount >= toAmountAfterFeeSlippage, "LimitAmountViolation");
         require(order.limitAmount <= 0 || receiverAmount >= uint256(order.limitAmount), "LimitAmountViolation");
```

**Why it stops the exploit.** The relayer's PMM order sets `receiver` to the relayer. The patched `settle` checks the receiver before any transfer and reverts with `InvalidPmmReceiver`, so the user's 1000 USDC is never pulled, the maker keeps its 0.5 WETH and the relayer gets nothing. If a relayer kept the router as receiver but under-filled the order (1 wei WETH), the exactIn floor would now revert with `LimitAmountViolation`. A non-zero PMM command (native delivery) reverts with `UnsupportedPmmCommand`.

**Provenance.** Bebop's commit 9db95bc adds the receiver and `packed_commands` checks to `BebopPmmHelper._decodeSinglePmm` and removes the `!ctx.calc.isExactOut ||` short-circuit from both payout checks in `BebopRouter._executeSwapCore`, as Cyfrin recommended. The patch applies those three checks to this reduction's single-PMM `settle`. The commit's other changes (aggregate-path command checks, fee distribution, refunds) concern paths this model does not have.

**Verified with Foundry.** Patched source: [patch/src/test/66835-beboproutersettle-lets-relayers-steal-exactin-user-input-by.sol](patch/src/test/66835-beboproutersettle-lets-relayers-steal-exactin-user-input-by.sol). Test: [test/66835-beboproutersettle-lets-relayers-steal-exactin-user-input-by_patch.sol](test/66835-beboproutersettle-lets-relayers-steal-exactin-user-input-by_patch.sol).

```bash
cd 66835-beboproutersettle-lets-relayers-steal-exactin-user-input-by_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_relayer_takes_half_weth_user_gets_zero` (control, original code) | PASS: user 0 USDC and 0 WETH, relayer 0.5 WETH, router 1000 USDC |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `InvalidPmmReceiver`; user keeps 1000 USDC, maker keeps 0.5 WETH, relayer 0 WETH, router 0 USDC |
| `test_patched_honestExactInSettlePaysUser` (functionality) | PASS: an exactIn order with `limitAmount` 0 and the router as PMM receiver pays the user 0.5 WETH for 1000 USDC |
| `test_patched_honestExactOutSettlePaysUser` (functionality) | PASS: an exactOut order pays the user 0.5 WETH |
| `test_patched_underfillAndNativeCommandRejected` | PASS: a 1 wei fill reverts with `LimitAmountViolation`, a non-zero command reverts with `UnsupportedPmmCommand`; the user keeps 1000 USDC |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" jumps to the new receiver check in `settle`, where the call reverts before the user's USDC is pulled.

## How to reproduce

```bash
cd 66835-beboproutersettle-lets-relayers-steal-exactin-user-input-by_exp
forge test -vv
```

`test_exploit_relayer_takes_half_weth_user_gets_zero` asserts the user at 0 USDC and 0 WETH, and the relayer at 0.5 WETH. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66835-beboproutersettle-lets-relayers-steal-exactin-user-input-by.md
- Cyfrin report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-06-12-cyfrin-bebop-router-v2.0.md
- Fix: https://github.com/bebop-dex/bebop-rfqa/commit/9db95bc2b423d9317c149e90a70ae51565e26367
