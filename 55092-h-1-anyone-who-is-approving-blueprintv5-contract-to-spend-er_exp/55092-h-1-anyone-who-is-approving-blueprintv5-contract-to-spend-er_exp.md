# Crestal Network: public payWithERC20 spends any Blueprint allowance

> **Vulnerability classes:** `vuln/access-control/missing-auth`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55092-h-1-anyone-who-is-approving-blueprintv5-contract-to-spend-er.md -->
<!-- date: 2025-03 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 USDC pulled from a user who approved Blueprint |
| **Vulnerable contract** | `Payment.payWithERC20` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Local synthetic · 2025-03 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Public transferFrom with a caller-chosen payer |

## TL;DR

`payWithERC20` is `public`. It checks that `from` and `to` differ, that `to` is not zero, and that `amount` is positive, then `safeTransferFrom`s `amount` from `fromAddress` to `toAddress`. Anyone who approved Blueprint — the normal step before paying to create an agent — can be drained by a third party. The admin has enabled USDC. The victim approved 1000 USDC. The attacker names the victim as `from` and receives the 1000.

## The vulnerable code

```solidity
function payWithERC20(address erc20TokenAddress, uint256 amount, address fromAddress, address toAddress) public {
    require(fromAddress != toAddress, "Cannot transfer to self address");
    require(toAddress != address(0), "Invalid to address");
    require(amount > 0, "Amount must be greater than 0");
    IERC20 token = IERC20(erc20TokenAddress);
    token.safeTransferFrom(fromAddress, toAddress, amount); // @> VULN
}
```

The inlined pull is `transferFrom(from, to, amount)` inside `SafeERC20`. Crestal's fix makes `payWithERC20` internal. A caller-bound function that always pulls `msg.sender` cannot name the victim, and the attacker's own empty balance reverts.

## Root cause

The payment helper was left `public` with an arbitrary `fromAddress`. The token allowance is to the Blueprint contract, so any external caller of that contract spends it.

## Preconditions

- The admin has enabled the token with `addPaymentAddress`.
- The victim has approved Blueprint for at least the amount taken (1000 USDC here).

## Attack walkthrough

1. USDC is an enabled payment token. The victim's balance and allowance to Blueprint are both 1000.
2. The attacker calls `payWithERC20(usdc, 1000, victim, attacker)`.
3. `transferFrom` succeeds because the allowance names Blueprint, which is `msg.sender` of the token call.
4. The victim's balance is 0. The attacker holds 1000 USDC.

## Diagrams

```mermaid
flowchart TD
    A["Victim approves Blueprint for 1000 USDC"] --> B["Attacker calls public payWithERC20"]
    B --> C["from is the victim and to is the attacker"]
    C --> D["transferFrom spends the Blueprint allowance"]
    D --> E["Victim balance is 0 and attacker holds 1000 USDC"]
```

## Impact

Every user who approved Blueprint for a payment token can lose the full allowance. This run takes the 1000 USDC the victim approved. The judging report fixed it by making the function internal (crestal-omni-contracts pull 16).

## Fix

**Make payWithERC20 internal.** `payWithERC20` changes from `public` to `internal`, the one-line change Crestal shipped in [crestal-omni-contracts pull 16](https://github.com/crestalnetwork/crestal-omni-contracts/pull/16) (commit `37ed043`). `fromAddress` stays a parameter. The storage layout and the rest of the function body are unchanged; the only other edits drop the two `// @> VULN` comments. The patched `Exploit` still sends the pre-fix selector, through a one-function interface, because `Payment` no longer exposes `payWithERC20`.

```diff
-        require(token.transferFrom(from, to, amount), "safeTransferFrom"); // @> VULN: public payWithERC20 inlines this pull of any approved fromAddress
+        require(token.transferFrom(from, to, amount), "safeTransferFrom");
```

```diff
-    function payWithERC20(address erc20TokenAddress, uint256 amount, address fromAddress, address toAddress) public {
+    function payWithERC20(address erc20TokenAddress, uint256 amount, address fromAddress, address toAddress) internal {
         require(paymentTokens[erc20TokenAddress], "token not enabled");
         require(fromAddress != toAddress, "Cannot transfer to self address");
         require(toAddress != address(0), "Invalid to address");
         require(amount > 0, "Amount must be greater than 0");
         IERC20 token = IERC20(erc20TokenAddress);
-        token.safeTransferFrom(fromAddress, toAddress, amount); // @> VULN: public pull of any payer who approved this contract
-        // FIX: make payWithERC20 internal and set fromAddress = msg.sender
+        token.safeTransferFrom(fromAddress, toAddress, amount);
+        // FIX: internal: only this contract's own code can pull an approved payer.
     }
```

```diff
-        blueprint.payWithERC20(address(usdc), beforeBal, address(victim), address(this));
+        IPaymentV1(address(blueprint)).payWithERC20(address(usdc), beforeBal, address(victim), address(this));
```

**Why it stops the exploit.** `run()` still sends `payWithERC20` with the victim as `from` and the attacker as `to`, for the victim's full balance of 1000 USDC. The patched `Payment` has no external function for that selector and no fallback, so the call reverts with empty data. `transferFrom` does not run. The victim's balance stays `1000000000000000000000`, the allowance stays `1000000000000000000000`, and the attacker balance stays 0.

**Provenance.** Sherlock H-1 ([judging issue 260](https://github.com/sherlock-audit/2025-03-crestal-network-judging/issues/260)) recommends making `Payment.payWithERC20` internal. Crestal shipped that in pull 16: `public` becomes `internal`, and `fromAddress` is left unchanged for internal callers. The synthetic source comment also said to set `fromAddress = msg.sender`. That assignment is not in commit `37ed043`, and this patch does not add it. The sentence under "The vulnerable code" that describes a caller-bound pull of `msg.sender` is not what the shipped diff does.

**Verified with Foundry.** The patched copy is [patch/src/test/55092-h-1-anyone-who-is-approving-blueprintv5-contract-to-spend-er.sol](patch/src/test/55092-h-1-anyone-who-is-approving-blueprintv5-contract-to-spend-er.sol). [test/55092-h-1-anyone-who-is-approving-blueprintv5-contract-to-spend-er_patch.sol](test/55092-h-1-anyone-who-is-approving-blueprintv5-contract-to-spend-er_patch.sol) runs the same `Exploit` against it. The control is the original `test_exploit_public_pay_drains_approval`.

```bash
cd 55092-h-1-anyone-who-is-approving-blueprintv5-contract-to-spend-er_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_public_pay_drains_approval` (control, original code) | PASS: victim balance 0, attacker holds 1000 USDC |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with empty data; victim keeps `1000000000000000000000`, attacker balance 0, allowance stays `1000000000000000000000` |
| `test_patched_honestPaymentStillWorks` (functionality) | PASS: a child contract pays 250 USDC from the caller; user left with `750000000000000000000`, recipient holds `250000000000000000000`; the old selector reverts with empty data and that leftover stays put |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on `contract Payment {`, the line Payment's function dispatcher maps to: no external function matches the `payWithERC20` selector there, so Payment reverts with empty data. The changed `payWithERC20` (now `internal`) never runs.

## How to reproduce

```bash
cd 55092-h-1-anyone-who-is-approving-blueprintv5-contract-to-spend-er_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/55092-h-1-anyone-who-is-approving-blueprintv5-contract-to-spend-er.md
- Judging issue 260: https://github.com/sherlock-audit/2025-03-crestal-network-judging/issues/260
- Blamed lines: https://github.com/sherlock-audit/2025-03-crestal-network/blob/main/crestal-omni-contracts/src/Payment.sol#L25-L32
- Fix: https://github.com/crestalnetwork/crestal-omni-contracts/pull/16
