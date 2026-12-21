# Crestal Network: `Payment::payWithERC20` is public — anyone can drain an approved victim

> **Vulnerability classes:** vuln/theft · vuln/access-control
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/sherlock-audit/2025-03-crestal-network/blob/main/crestal-omni-contracts/src/Payment.sol#L25-L32 -->

## Root cause

In [`crestal-omni-contracts/src/Payment.sol#L25-L32`](https://github.com/sherlock-audit/2025-03-crestal-network/blob/main/crestal-omni-contracts/src/Payment.sol#L25-L32), the token-pull helper is declared `public` (it should be `internal`), and it takes an arbitrary `fromAddress`. The function is reproduced verbatim:

```solidity
@>  function payWithERC20(address erc20TokenAddress, uint256 amount, address fromAddress, address toAddress) public {
        // check from and to address
        require(fromAddress != toAddress, "Cannot transfer to self address");
        require(toAddress != address(0), "Invalid to address");
        require(amount > 0, "Amount must be greater than 0");
        IERC20 token = IERC20(erc20TokenAddress);
        token.safeTransferFrom(fromAddress, toAddress, amount);
    }
```

Because it is `public`, anyone can call it directly and supply any `fromAddress` that still has an allowance to the `BlueprintV5` (Payment) contract, moving those tokens to any `toAddress` of the attacker's choosing.

## Why it's exploitable here

1. A victim approves the `BlueprintV5`/Payment contract to spend their USDC (the normal flow to pay for a service) — here, the full 10,000 USDC.
2. An unrelated attacker calls `payWithERC20(USDC, 10_000e6, victim, attacker)` directly.
3. Every `require` passes (from ≠ to, to ≠ 0, amount > 0), and `safeTransferFrom` pulls the victim's entire approved balance straight to the attacker.
4. The victim took no action beyond the ordinary approval and loses all 10,000 USDC.

## Attack path

```mermaid
flowchart TD
  S0["SafeERC20 confirms the transfer"]
  S1["USDC payment token in play"]
  S2["Real allowance accounting enforced"]
  S3["Public payWithERC20 takes any caller"]
  S4["Honest victim approved the contract"]
  H["Attacker drains the victim's full approved balance"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a…`:

1. **L46** — SafeERC20 confirms the transfer: The SafeERC20 wrapper checks `transferFrom` succeeded, so the victim's approved tokens move exactly like real USDC.
2. **L50** — USDC payment token in play: Setup: the payment token is a faithful USDC double with 6 decimals and real balance accounting.
3. **L51** — Real allowance accounting enforced: Setup: allowances are tracked exactly like real USDC, so `transferFrom` only moves tokens the victim actually approved.
4. **L100** — Public payWithERC20 takes any caller: Root cause: `payWithERC20` is `public` and takes an arbitrary `fromAddress`, so anyone can pull an approved victim's tokens.
5. **L106** — Honest victim approved the contract: Setup: the victim is an ordinary user who approved the BlueprintV5 (Payment) contract to spend USDC.
6. **L111** — Victim grants max allowance: Setup: the victim approves BlueprintV5 for the max amount, arming the exact allowance the attacker abuses.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 55092-crestal-network-anyone-approving-blueprintv5-can-drain-erc20-via-payment-paywitherc20_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **an unrelated attacker drains the victim's full 10,000 USDC approved balance with zero victim action**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Make payWithERC20 internal.** `payWithERC20` changes from `public` to `internal`, the one-word change Crestal shipped in [crestal-omni-contracts#16](https://github.com/crestalnetwork/crestal-omni-contracts/pull/16). The function body is unchanged. `Payment` still has no state variables, so the storage layout is unchanged. Only code in a contract that inherits `Payment` can call the pull.

```diff
-    function payWithERC20(address erc20TokenAddress, uint256 amount, address fromAddress, address toAddress) public { // @> VULN: `public` (should be `internal`) — anyone can pull an approved victim's tokens to an arbitrary `toAddress`
+    function payWithERC20(address erc20TokenAddress, uint256 amount, address fromAddress, address toAddress) internal { // FIX: internal — only this contract's own code can pull an approved user's tokens
         // check from and to address
         require(fromAddress != toAddress, "Cannot transfer to self address");
         require(toAddress != address(0), "Invalid to address");
```

The patched copy of the PoC's `Exploit` still sends the same `payWithERC20(address,uint256,address,address)` calldata. It goes through a one-function interface, because the patched contract no longer declares that function:

```diff
-        payment.payWithERC20(address(usdc), VICTIM_FUNDS, address(victim), address(this));
+        IPaymentV1(address(payment)).payWithERC20(address(usdc), VICTIM_FUNDS, address(victim), address(this));
```

```diff
+interface IPaymentV1 {
+    function payWithERC20(address erc20TokenAddress, uint256 amount, address fromAddress, address toAddress) external;
+}
```

**Why it stops the exploit.** The attack calls `payWithERC20` on `Payment` from outside the contract. With the fix, `Payment` has no external function for that selector and no fallback. The call reverts with empty data, and `run()` reverts with it. The 10,000 USDC mint inside `run()` rolls back. The attacker’s USDC balance stays 0 and the recorded profit stays 0. On the original code the same call transfers 10000000000 units (10,000 USDC) to the attacker.

**Provenance.** Sherlock’s recommended mitigation was to make `Payment::payWithERC20` internal. Crestal shipped that change in [PR 16](https://github.com/crestalnetwork/crestal-omni-contracts/pull/16) (merge `320e757ab86668c1824a699eb277f87e2e3303a4`): visibility goes from `public` to `internal`, and the function body stays. The patch applies that change. `IPaymentV1` is only in the patched PoC file, so the exploit still compiles and sends the same calldata; it is not part of the protocol change.

**Verified with Foundry.** The patched copy of the PoC’s contracts is
[patch/src/test/55092-crestal-network-anyone-approving-blueprintv5-can-drain-erc20-via-payment-paywitherc20.sol](patch/src/test/55092-crestal-network-anyone-approving-blueprintv5-can-drain-erc20-via-payment-paywitherc20.sol);
[test/55092-crestal-network-anyone-approving-blueprintv5-can-drain-erc20-via-payment-paywitherc20_patch.sol](test/55092-crestal-network-anyone-approving-blueprintv5-can-drain-erc20-via-payment-paywitherc20_patch.sol)
runs the same `Exploit` against it.

```bash
cd 55092-crestal-network-anyone-approving-blueprintv5-can-drain-erc20-via-payment-paywitherc20_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_publicPayWithERC20_drainsApprovedVictim` (control, original code) | PASS: victim before 10000000000, victim after 0, attacker profit 10000000000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with empty data; victim USDC 0, attacker USDC 0, recorded profit 0 |
| `test_patched_blueprintPaymentStillWorks` (functionality) | PASS: an inheriting contract pulls a 100000000 cost to the fee wallet and leaves the user 9900000000; a call to the old selector fails and the remainder stays; the original `require` checks still revert |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the `payWithERC20` call, which now reverts.
