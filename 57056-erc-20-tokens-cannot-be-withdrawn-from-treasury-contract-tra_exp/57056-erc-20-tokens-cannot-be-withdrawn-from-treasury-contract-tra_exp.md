# ERC-20 fees are permanently locked in Treasury — frozen funds

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/missing-check
>
> **Reproduction:** self-contained synthetic Foundry reduction; see [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57056-erc-20-tokens-cannot-be-withdrawn-from-treasury-contract-tra.md -->
<!-- date: 2025-03 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | ERC-20 fee balances sent to Treasury cannot be recovered |
| **Vulnerable contract** | `Treasury.withdraw` (ETH-only) |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `FeeToken` and `Treasury` via `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-03 |
| **Compiler** | `solc 0.8.24` (synthetic) |
| **Bug class** | Missing ERC-20 withdrawal path |

## TL;DR

The Treasury exposes a native-ETH withdrawal only. ERC-20 fee tokens accumulate at the contract and the attempted token recovery selector reverts, leaving the balance frozen.

## Background

Otim accepts registered ERC-20 fee tokens but the reviewed Treasury implementation only checks `address(this).balance`. This reduction models the asset-flow mismatch.

## The vulnerable code

```solidity
function withdraw(address target, uint256 value) external {
    (bool ok,) = payable(target).call{value: value}(""); // ETH only
    require(ok);
}
```

## Root cause

The contract has no owner-authorized `IERC20(token).transfer` recovery function, so token balances are not part of the withdrawal design.

## Preconditions

- Users pay fees with an ERC-20 accepted by the protocol.
- The token is transferred to Treasury.

## Attack walkthrough

1. `Exploit` mints 1,000 fee tokens to Treasury.
2. It calls the absent `withdrawToken` selector.
3. The `Proof` event at [output.txt:373](output.txt) shows all 1,000 tokens remain locked.

## Diagrams

```mermaid
flowchart LR
    U[Fee payer] --> T[Treasury ERC-20 balance]
    T --> X[ETH-only withdraw]
    X --> L[Token remains frozen]
```

## Remediation

Add an owner-authorized, checked ERC-20 withdrawal that rejects zero targets and emits an event; cover every supported fee asset with recovery tests.

## Fix

**Add an owner-only ERC-20 withdrawal to the Treasury.** The Treasury gains
`withdrawToken(token, target, value)`: only the owner (the deployer) may call it, it rejects a
zero target and an amount above the Treasury's token balance, and it transfers with a checked
call. This is the function Otim shipped for this finding, `withdrawERC20` in
[Treasury.sol](https://github.com/otimlabs/otim-protocol/blob/main/src/infrastructure/Treasury.sol).
The ETH `withdraw` is unchanged. Because the reduction's `FeeToken` only had `mint`, the patched
copy also gives it the ERC-20 `transfer` that any real fee token (USDC in the finding) has.

```diff
 contract FeeToken {
     mapping(address => uint256) public balanceOf;
     function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
+    // Model: a fee token is an ERC-20, so it can be transferred (the reduction only needed mint).
+    function transfer(address to, uint256 amount) external returns (bool) {
+        balanceOf[msg.sender] -= amount;
+        balanceOf[to] += amount;
+        return true;
+    }
 }
 
 contract Treasury {
+    address public immutable owner = msg.sender; // FIX: the deployer may recover fee tokens
     receive() external payable {}
     function withdraw(address target, uint256 value) external {
         require(value <= address(this).balance, "insufficient");
         (bool ok,) = payable(target).call{value: value}("");
         require(ok, "withdraw failed");
     }
+    // FIX: owner-only ERC-20 withdrawal, as Otim's withdrawERC20 (TOB-OTIM-4)
+    function withdrawToken(address token, address target, uint256 value) external {
+        require(msg.sender == owner, "not owner");
+        require(target != address(0), "invalid target");
+        require(IERC20Balance(token).balanceOf(address(this)) >= value, "insufficient");
+        (bool ok, bytes memory ret) = token.call(abi.encodeWithSignature("transfer(address,uint256)", target, value));
+        require(ok && (ret.length == 0 || abi.decode(ret, (bool))), "token transfer failed");
+    }
 }
```

The patched file also declares a one-function `IERC20Balance` interface at its end.

**Why it stops the exploit.** The harm is that the 1000 fee tokens sent to the Treasury can never
leave it. With the fix, the run's `withdrawToken(token, caller, 1000)` call reaches a real
function: the caller deployed the Treasury and is its owner, the target is not zero and the
balance is 1000, so all 1000 tokens are transferred out and the call returns `ok = true`. The
`Proof` event shows 0 locked, and the run's check that the tokens stayed locked reverts with
`ERC20 was recoverable`. Replaying the same steps in the patch test leaves the Treasury with 0
tokens and the recipient with 1000.

**Provenance.** Trail of Bits' fix review (Appendix D of the
[report](https://github.com/trailofbits/publications/blob/master/reviews/2025-03-otim-smart-wallet-securityreview.pdf))
marks TOB-OTIM-4 Resolved in commit `623fb69a49`: Otim added `withdrawERC20`. The public
repository's history is squashed, so that commit cannot be linked; the shipped function on `main`
is `onlyOwner`, checks `target != address(0)` and `balanceOf(address(this)) >= value`, then calls
`SafeERC20.safeTransfer`. The patch keeps that logic with three adaptations to the reduction: the
function is named `withdrawToken`, the selector the reduction's recovery call uses (same argument
order); the reduction has no `Ownable`, so the owner is an immutable set to the deployer; and
`safeTransfer` is inlined as a low-level `transfer` call whose return data must be empty or
`true`. The real fix adds no event, so neither does the patch.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57056-erc-20-tokens-cannot-be-withdrawn-from-treasury-contract-tra.sol](patch/src/test/57056-erc-20-tokens-cannot-be-withdrawn-from-treasury-contract-tra.sol);
[test/57056-erc-20-tokens-cannot-be-withdrawn-from-treasury-contract-tra_patch.sol](test/57056-erc-20-tokens-cannot-be-withdrawn-from-treasury-contract-tra_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the `withdrawToken` call fails, `Proof` shows 1000 tokens locked |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `ERC20 was recoverable`; replaying the steps, 0 tokens stay locked and 1000 reach the recipient |
| `test_patched_ownerWithdrawalsWork` (functionality) | PASS: owner withdraws 400 then 600; a non-owner, a zero target and 601 of the remaining 600 are rejected; the ETH `withdraw` still sends 0.25 ETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed Treasury. "Go to the fix" stops on the exploit's `withdrawToken` call,
which now succeeds; the function it reaches is lines 24-29 of the same file, marked as added, and
line 28 is the `transfer` that moves the 1000 fee tokens out (the Treasury is created by the run
and has no source view of its own).

## How to reproduce

```bash
cd evm-hack-registry/57056-erc-20-tokens-cannot-be-withdrawn-from-treasury-contract-tra_exp
forge test -vvvvv
```

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/57056-erc-20-tokens-cannot-be-withdrawn-from-treasury-contract-tra.md)
- [Trail of Bits Otim review](https://github.com/trailofbits/publications/blob/master/reviews/2025-03-otim-smart-wallet-securityreview.pdf)
- [Synthetic test](test/57056-erc-20-tokens-cannot-be-withdrawn-from-treasury-contract-tra.sol)

*Reference: https://github.com/trailofbits/publications/blob/master/reviews/2025-03-otim-smart-wallet-securityreview.pdf*
