# DODO Cross-Chain DEX — swap output token ≠ withdrawal target drains gateway

> **Vulnerability classes:** vuln/logic/cross-contract-state-consistency · vuln/loss-of-funds/direct-drain · vuln/bridge/message-parameter-mismatch

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/58578-h-1-missing-swap-withdrawal-validation-enables-accumulated-t_exp.sol](test/58578-h-1-missing-swap-withdrawal-validation-enables-accumulated-t_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58578-h-1-missing-swap-withdrawal-validation-enables-accumulated-t.md -->
<!-- date: 2025-05 -->

**AuditVault taxonomy:** `severity/high` · `sector/bridge` · `sector/dex` · `sector/stable` · `platform/sherlock` · `cross-contract-state-consistency` · `variant`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — attacker swaps cheap input → cheap output, then withdraws a different high-value token accumulated on the gateway |
| **Protocol** | DODO Cross-Chain DEX — GatewayCrossChain (ZetaChain) |
| **Vulnerable code** | `onCall` swaps with `params.toToken` then withdraws `decoded.targetZRC20` with no equality check (GatewayCrossChain.sol#L465-L508, #L371-L376, #L431-L437) |
| **Bug class** | Missing validation between swap output and withdrawal target |
| **Finding** | Sherlock 2025-05-dodo-cross-chain-dex · #58578 · reporter **patitonar** (and many others) |
| **Report** | [sherlock-audit/2025-05-dodo-cross-chain-dex-judging](https://github.com/sherlock-audit/2025-05-dodo-cross-chain-dex-judging) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/58578-h-1-missing-swap-withdrawal-validation-enables-accumulated-t.md) |
| **Status** | Audit finding — fixed in PR 33. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `onCall` performs `_doMixSwap(..., params.toToken)` then withdraws `decoded.targetZRC20`.
2. Nothing requires `toToken == targetZRC20`.
3. Attacker crafts a message: swap BTC→USDC, withdraw ETH (accumulated from prior ops).
4. Gateway spends the swap output amount of **ETH** to the attacker while USDC sits on the contract.
5. Fix: `require(toToken == targetZRC20)`.

---

## The vulnerable code

```solidity
uint256 outputAmount = _doMixSwap(fromZRC20, toToken, amount);
// FIX: require(toToken == targetZRC20, "swap/target mismatch");
_withdraw(targetZRC20, receiver, outputAmount - GAS_FEE); // @> VULN
```

---

## Root cause

Two independent message fields control the economic flow: the swap's output token and the withdrawal token. The code uses the swap's **amount** with the withdrawal's **token**. When they differ, the gateway pays the attacker from whichever balance `targetZRC20` has — typically residual high-value tokens from refunds/prior bridges.

## Preconditions

- Gateway holds accumulated ZRC20 balances (common after refunds / partial fills).
- Attacker can initiate a cross-chain `depositAndCall` (or the synthetic `onCall` entry).

## Attack walkthrough

1. Gateway holds 1000 ETH.ZRC20 from prior operations.
2. Attacker supplies 1 BTC.ZRC20; message sets `toToken = USDC`, `targetZRC20 = ETH`.
3. Swap converts BTC→USDC on the gateway.
4. Withdraw transfers 1 ETH.ZRC20 to the attacker receiver.
5. Protocol loses ETH; attacker paid only BTC.

## Diagrams

```mermaid
flowchart LR
    A["Attacker BTC in"] --> B["_doMixSwap to USDC"]
    B --> C["USDC sits on gateway"]
    B --> D["_withdraw targetZRC20=ETH amount=output"]
    D --> E["Attacker receives ETH"]
    F["Accumulated ETH on gateway"] --> D
```

## Impact

Complete drainage of any accumulated ZRC20 the attacker can name as `targetZRC20`, sized by how much input they swap (output amount drives the withdraw size). Sherlock PoC showed ~99% drainage of 1000 ETH with a tiny BTC input under realistic pricing.

## Fix

**Require the swap output token to be the withdrawal token.** `onCall` checks
`toToken == targetZRC20` before it swaps and reverts with `INVALID_TOKEN_ADDRESS: TOKEN_NOT_MATCH`
otherwise. The check goes on the blank line before the swap, and the leftover `// FIX:` hint
comment before the withdrawal is reworded. Nothing else changes: no new state and no
interface change. This is the check DODO shipped
([omni-chain-contracts PR 33, commit 727f3c0](https://github.com/Skyewwww/omni-chain-contracts/pull/33/commits/727f3c0811b357e8691872ffd6ad091055f45a43)).

```diff
         require(MockERC20(fromZRC20).transferFrom(msg.sender, address(this), amount), "in");
-
+        require(toToken == targetZRC20, "INVALID_TOKEN_ADDRESS: TOKEN_NOT_MATCH"); // FIX: swap output must be the withdrawal token
         // Swap occurs with params.toToken as output
         uint256 outputAmount = _doMixSwap(fromZRC20, toToken, amount);
 
-        // FIX: require(toToken == targetZRC20, "swap/target mismatch");
+        // targetZRC20 == toToken (checked above), so the withdrawal pays out the swap output
         // _handleBitcoinWithdraw / _handleEvmOrSolanaWithdraw:
         _withdraw(targetZRC20, receiver, outputAmount - GAS_FEE); // @> VULN: withdraws targetZRC20 using swap outputAmount with no check that targetZRC20 == toToken — drains accumulated high-value balances
```

**Why it stops the exploit.** The attack pairs a swap to USDC.Z with a withdrawal of ETH.Z, so
the gateway pays out ETH.Z it already held, sized by the swap output. With the fix,
the withdrawal token must be the swap's output token, and the mismatched message is rejected
before any swap. `run()` reverts with `INVALID_TOKEN_ADDRESS: TOKEN_NOT_MATCH`, which also rolls
back the BTC.Z pull. The attacker receiver gets 0 ETH.Z, the gateway keeps all 1000 ETH.Z, the
attacker keeps its 1 BTC.Z, and no USDC.Z is swapped in. Calls whose swap output is the
withdrawal token work as before.

**Provenance.** The Sherlock issue's mitigation is to validate in `onCall` that the swap output
token matches the withdrawal token. DODO's fix (PR 33, on the repository's `master` branch) adds
a `require` before the swap. It checks that the source ZRC20 is the swap's `fromToken`, that
`targetZRC20` is the swap's `toToken`, and that the amount is the swap's `fromTokenAmount`. It
also requires `zrc20 == targetZRC20` when there is no swap. In this reduction the swap's input
token and amount are the same `onCall` arguments as the deposit, so only the
`toToken == targetZRC20` part can fail. The patch adds that part, with the protocol's revert
string.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58578-h-1-missing-swap-withdrawal-validation-enables-accumulated-t.sol](patch/src/test/58578-h-1-missing-swap-withdrawal-validation-enables-accumulated-t.sol);
[test/58578-h-1-missing-swap-withdrawal-validation-enables-accumulated-t_patch.sol](test/58578-h-1-missing-swap-withdrawal-validation-enables-accumulated-t_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_drainsAccumulatedEth` (control, original code) | PASS: 1 ETH.Z stolen, gateway 1000 → 999 ETH.Z, 1 USDC.Z left on the gateway |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `INVALID_TOKEN_ADDRESS: TOKEN_NOT_MATCH`; receiver 0 ETH.Z, gateway keeps 1000 ETH.Z, attacker keeps 1 BTC.Z |
| `test_patched_matchingSwapAndWithdrawStillWorks` (functionality) | PASS: BTC.Z → ETH.Z pays the receiver 2 ETH.Z, BTC.Z → USDC.Z pays 3 USDC.Z; the accumulated 1000 ETH.Z is untouched |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed gateway. "Go to the fix" stops on the new check in `onCall` that
rejects the swap to USDC.Z with an ETH.Z withdrawal.

## Sources

- [AuditVault finding #58578](https://github.com/Auditware/AuditVault/blob/main/findings/58578-h-1-missing-swap-withdrawal-validation-enables-accumulated-t.md)
- [Sherlock judging issue #158](https://github.com/sherlock-audit/2025-05-dodo-cross-chain-dex-judging/issues/158)
- Reduced source: [sherlock-audit/2025-05-dodo-cross-chain-dex @ d4834a4](https://github.com/sherlock-audit/2025-05-dodo-cross-chain-dex/blob/d4834a468f7dad56b007b4450397289d4f767757/omni-chain-contracts/contracts/GatewayCrossChain.sol) — `GatewayCrossChain.onCall` / withdraw helpers
