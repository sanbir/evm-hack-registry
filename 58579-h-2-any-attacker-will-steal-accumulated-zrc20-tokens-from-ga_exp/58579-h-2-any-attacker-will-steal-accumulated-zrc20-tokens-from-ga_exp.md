# DODO Cross-Chain DEX — missing `msg.value` check on ETH placeholder drains ZRC20

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/bridge/message-spoofing · vuln/loss-of-funds/direct-drain

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/58579-h-2-any-attacker-will-steal-accumulated-zrc20-tokens-from-ga_exp.sol](test/58579-h-2-any-attacker-will-steal-accumulated-zrc20-tokens-from-ga_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58579-h-2-any-attacker-will-steal-accumulated-zrc20-tokens-from-ga.md -->
<!-- date: 2025-05 -->

**AuditVault taxonomy:** `severity/high` · `sector/bridge` · `sector/dex` · `sector/stable` · `sector/token` · `platform/sherlock` · `bridge-sender-auth` · `message-spoofing` · `direct-drain` · `variant` · `bridge-is-secure` · `add-check` · `cross-chain-message`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — attacker calls `withdrawToNativeChain` with `zrc20 = ETH_ADDRESS`, `value: 0`, and a message targeting real accumulated ZRC20; drains gateway with only gas cost |
| **Protocol** | DODO Cross-Chain DEX — GatewayTransferNative |
| **Vulnerable code** | `withdrawToNativeChain` skips `transferFrom` for `_ETH_ADDRESS_` without requiring `msg.value >= amount` (GatewayTransferNative.sol#L534-L537) |
| **Bug class** | Missing native-value validation on placeholder token path |
| **Finding** | Sherlock 2025-05-dodo-cross-chain-dex · #58579 · reporter **X0sauce** (and others) |
| **Report** | [sherlock-audit/2025-05-dodo-cross-chain-dex-judging](https://github.com/sherlock-audit/2025-05-dodo-cross-chain-dex-judging) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/58579-h-2-any-attacker-will-steal-accumulated-zrc20-tokens-from-ga.md) |
| **Status** | Audit finding — fixed in PR 32. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. For non-ETH inputs, the gateway pulls tokens via `transferFrom`.
2. For `zrc20 == _ETH_ADDRESS_`, that pull is skipped — but **`msg.value` is never checked**.
3. Attacker claims `amount = 100e18` with `value: 0`, sets `targetZRC20` to real USDC.ZRC20 in the message.
4. Gateway withdraws 100 USDC.ZRC20 from its own balance to the attacker. Cost: gas only.
5. Fix: `require(msg.value >= amount)` when `zrc20 == _ETH_ADDRESS_`.

---

## The vulnerable code

```solidity
if (zrc20 != ETH_ADDRESS) {
    require(IZRC20(zrc20).transferFrom(msg.sender, address(this), amount), "...");
}
// FIX: if (zrc20 == ETH_ADDRESS) require(msg.value >= amount, "INSUFFICIENT NATIVE TOKEN");
uint256 outputAmount = amount; // @> VULN: amount accepted with no msg.value check
_withdraw(targetZRC20, receiver, outputAmount - gasFee);
```

---

## Root cause

The ETH placeholder path assumes the caller paid native value equal to `amount`, but never enforces it. Combined with a message that names a **different** real ZRC20 as the withdrawal target, the claimed amount is satisfied from gateway inventory the attacker never deposited.

## Preconditions

- Gateway holds accumulated ZRC20 (refunds / prior ops).
- Anyone can call `withdrawToNativeChain`.

## Attack walkthrough

1. Gateway holds 100 USDC.ZRC20.
2. Attacker calls `withdrawToNativeChain{value:0}(ETH_ADDRESS, 100e18, message)` with `targetZRC20 = USDC`.
3. `transferFrom` skipped; no native paid.
4. Withdraw burns/transfers 100 USDC to attacker receiver.

## Diagrams

```mermaid
flowchart TD
    A["withdrawToNativeChain value:0 zrc20=ETH_ADDRESS amount=100"] --> B{"zrc20 == ETH_ADDRESS?"}
    B -->|yes| C["Skip transferFrom"]
    C --> D["outputAmount = amount"]
    D --> E["_withdraw real USDC.ZRC20"]
    E --> F["Attacker receives 100 USDC from gateway balance"]
```

## Impact

Near-complete drainage of any accumulated ZRC20 the attacker can name as `targetZRC20`, for gas fees only. Sherlock logs showed 99/100 tokens stolen in one call.

## Fix

**Require msg.value to cover the amount on the native-token path.** `withdrawToNativeChain`
now branches on `zrc20 == ETH_ADDRESS`: the native placeholder must carry
`msg.value >= amount`, and every other token is still pulled with `transferFrom`. Nothing else
changes (no new state, same interface). This is the fix DODO shipped
([omni-chain-contracts commit c12660f](https://github.com/Skyewwww/omni-chain-contracts/commit/c12660f8da0bc21310127cadec5a224db4730f20),
PR [#32](https://github.com/Skyewwww/omni-chain-contracts/pull/32)), applied to the PoC's reduced contract.

```diff
     ) external payable {
-        if (zrc20 != ETH_ADDRESS) {
+        if (zrc20 == ETH_ADDRESS) {
+            require(msg.value >= amount, "INSUFFICIENT AMOUNT: ETH NOT ENOUGH"); // FIX: the claimed native amount must be paid
+        } else {
             require(
                 MockERC20(zrc20).transferFrom(msg.sender, address(this), amount),
                 "INSUFFICIENT ALLOWANCE: TRANSFER FROM FAILED"
             );
         }
-        // FIX: if (zrc20 == ETH_ADDRESS) require(msg.value >= amount, "INSUFFICIENT NATIVE TOKEN");
-
-        // Empty swapData path: attacker-chosen `amount` is used as-is against targetZRC20
-        // even when zrc20 == ETH_ADDRESS and msg.value == 0 (no native was provided).
-        uint256 outputAmount = amount; // @> VULN: amount accepted with no msg.value check when zrc20 == ETH_ADDRESS — drains real targetZRC20 from accumulated balances
+        // Empty swapData path: `amount` is used as-is against targetZRC20, but it is now
+        // backed either by msg.value (native placeholder) or by the transferFrom above.
+        uint256 outputAmount = amount;
         _withdraw(targetZRC20, receiver, outputAmount - GAS_FEE);
     }
```

**Why it stops the exploit.** The attack picks the `ETH_ADDRESS` placeholder only because that
branch skipped `transferFrom` and checked nothing else, so a claimed 100e18 input cost nothing.
With the fix the same call, sent with value 0, fails `require(msg.value >= amount)` with
`INSUFFICIENT AMOUNT: ETH NOT ENOUGH` before `_withdraw` runs. The revert unwinds `run()`: the
attacker's receiver gets 0 USDC.Z and the gateway keeps all 100 USDC.Z. A caller who really
pays the native amount, or deposits a ZRC20 with `transferFrom`, goes through as before.

**Provenance.** Sherlock issue #219 records the protocol's fix as PR #32 ("fix validate ETH
value", commit `c12660f`). GitHub shows the PR as closed rather than merged, but its branch was
merged into the `deploy` branch and the check is in `GatewayTransferNative.withdrawToNativeChain`
on `master`. The patch copies that commit, including its revert message; the finding's own
recommendation (and the `FIX` comment in the PoC) used the message `INSUFFICIENT NATIVE TOKEN`
for the same check. The PoC's comments that described the missing check are updated so the
patched source does not still call the line vulnerable.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58579-h-2-any-attacker-will-steal-accumulated-zrc20-tokens-from-ga.sol](patch/src/test/58579-h-2-any-attacker-will-steal-accumulated-zrc20-tokens-from-ga.sol);
[test/58579-h-2-any-attacker-will-steal-accumulated-zrc20-tokens-from-ga_patch.sol](test/58579-h-2-any-attacker-will-steal-accumulated-zrc20-tokens-from-ga_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_stealWithZeroValue` (control, original code) | PASS: 100 USDC.Z moved to the attacker's receiver with value 0; gateway left with 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `INSUFFICIENT AMOUNT: ETH NOT ENOUGH`; gateway keeps 100 USDC.Z, receiver gets 0 |
| `test_patched_nativePathRequiresFullValue` (functionality) | PASS: value `10e18 - 1` for a 10e18 claim reverts; value 10e18 is accepted, held by the gateway, and the withdrawal runs |
| `test_patched_zrc20PathStillWorks` (functionality) | PASS: an approved 5 USDC.Z deposit is pulled and withdrawn to the receiver; the gateway's 100 USDC.Z inventory is untouched |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed gateway. "Go to the fix" stops on the `msg.value` check that now
reverts.

## Sources

- [AuditVault finding #58579](https://github.com/Auditware/AuditVault/blob/main/findings/58579-h-2-any-attacker-will-steal-accumulated-zrc20-tokens-from-ga.md)
- [Sherlock judging issue #219](https://github.com/sherlock-audit/2025-05-dodo-cross-chain-dex-judging/issues/219)
- Reduced source: [sherlock-audit/2025-05-dodo-cross-chain-dex @ d4834a4](https://github.com/sherlock-audit/2025-05-dodo-cross-chain-dex/blob/d4834a468f7dad56b007b4450397289d4f767757/omni-chain-contracts/contracts/GatewayTransferNative.sol#L534-L537) — `GatewayTransferNative.withdrawToNativeChain`
