# Entangle Trillion — callback reentrancy drains bridge withdrawals

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/51374-re-entrancy-causes-draining-of-funds-through-withdraw-swapto.md -->
<!-- date: 2024-02 -->

> **Vulnerability classes:** vuln/reentrancy/single-function · vuln/logic/wrong-order

> **Reproduction:** Fully local, cheatcode-free synthetic. Run `forge test -vvv` in this folder.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Entangle Trillion |
| Finding | AuditVault 51374 |
| Impact | High |
| Reproduction | Local synthetic; no mainnet fork |
| Vulnerable contract | `EntangleTestBridge` |
| Compiler | Solidity 0.8.24 |

## TL;DR

`withdraw` transfers a callback-capable token before decrementing `tokenStorage`. A receiver re-enters twice during the token callback, so a nominal 100-token withdrawal drains the whole 300-token bridge reserve.

## Vulnerable code

The minimized contract preserves the reported operation with an `@> VULN` marker in [the synthetic](test/51374-re-entrancy-causes-draining-of-funds-through-withdraw-swapto.sol).

## Root cause

The balance check and the accounting decrement are separated by an external token transfer. An ERC677 or ERC777-style receiver can call back into `withdraw` while the original storage value is still available to every nested call.

## Preconditions

The bridge holds a callback-capable token and has enough recorded liquidity for at least one withdrawal. The attacker controls a token receiver implementing the callback.

## Attack walkthrough

The local bridge begins with 300 tokens. The receiver requests 100, receives the token callback, and recursively withdraws two more times. The proof ends with 300 tokens in the receiver and zero recorded bridge liquidity.

## Diagrams

```mermaid
flowchart TD
    A["Receiver requests 100 tokens"] --> B["Bridge checks 300-token storage"]
    B --> C["Bridge transfers callback token"]
    C --> D["Receiver re-enters withdraw twice"]
    D --> E["Receiver drains 300 tokens"]
```

## Impact

A malicious callback receiver can withdraw multiple times against one apparent balance check, exhausting bridge reserves. The synthetic asserts the threefold 300-token transfer on chain.

## Remediation

Apply checks-effects-interactions: decrement `tokenStorage[address(token)]` before the external transfer. A reentrancy guard provides an additional defense for all external withdrawal entry points.

## Fix

**Lock `withdraw` and decrement `tokenStorage` before the token transfer.** `withdraw` now sets a reentrancy lock, writes the lower `tokenStorage` value, then calls `token.transfer`, and clears the lock afterwards. A `bool private _locked` is appended after `tokenStorage`; the external interface is otherwise unchanged.

```diff
-contract EntangleTestBridge{mapping(address=>uint) public tokenStorage;function seed(HookToken t,uint x) external{tokenStorage[address(t)]=x;}function withdraw(HookToken token,uint amount) external{require(tokenStorage[address(token)]>=amount,"liquidity");token.transfer(msg.sender,amount);tokenStorage[address(token)]-=amount; // @> VULN: state update follows the token callback.
+contract EntangleTestBridge{mapping(address=>uint) public tokenStorage;bool private _locked;function seed(HookToken t,uint x) external{tokenStorage[address(t)]=x;}function withdraw(HookToken token,uint amount) external{require(!_locked,"REENTRANCY");_locked=true;require(tokenStorage[address(token)]>=amount,"liquidity");tokenStorage[address(token)]-=amount;token.transfer(msg.sender,amount);_locked=false; // FIX: lock, decrement tokenStorage, then transfer.
```

**Why it stops the exploit.** The recorded run still asks for 100 tokens from a 300-token reserve. The first `withdraw` records 200 before the transfer. The receiver callback calls `withdraw` again, `require(!_locked)` reverts with `REENTRANCY`, and `HookToken` swallows that callback revert, so the outer call pays 100 once. `run()` then hits `require(..., "triple drain failed")` because the receiver holds 100, not 300, and the run rolls back with the bridge still holding 300.

**Provenance.** Halborn recommended updating `tokenStorage[address(token)]` before the external token call ([Entangle Trillion audit](https://www.halborn.com/audits/entangle-labs/entangle-trillion); [AuditVault #51374](https://github.com/Auditware/AuditVault/blob/main/findings/51374-re-entrancy-causes-draining-of-funds-through-withdraw-swapto.md)). Entangle marked the finding Not Applicable because the related codebase was deprecated; no fix commit was found, `Entangle-Protocol/entangle-lsd-protocol` currently returns 404, and the Halborn report URL now 404s. On this reduced permissionless bridge, decrement-before-transfer alone still lets the same 100-token callback loop withdraw the remaining 200, because each nested call sees enough leftover liquidity. The patch therefore applies the recommended reorder and the reentrancy lock named in AuditVault's `fix/use-reentrancy-guard` tag, the Remediation paragraph above, and the synthetic FIX comment.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/51374-re-entrancy-causes-draining-of-funds-through-withdraw-swapto.sol](patch/src/test/51374-re-entrancy-causes-draining-of-funds-through-withdraw-swapto.sol); [test/51374-re-entrancy-causes-draining-of-funds-through-withdraw-swapto_patch.sol](test/51374-re-entrancy-causes-draining-of-funds-through-withdraw-swapto_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: receiver holds 300 tokens, recorded liquidity is 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `triple drain failed`; after the revert the bridge still holds 300; a direct `attack()` pays the receiver 100 and leaves liquidity 200 |
| `test_patched_withdrawPaysCallerAndUpdatesLiquidity` (withdraw still works) | PASS: 100 then 50 paid to the caller, liquidity 200 then 150; a 151 request reverts `liquidity` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed bridge. "Go to the fix" stops on the nested `withdraw` that now reverts on the reentrancy lock.

## How to reproduce

```bash
cd /workspaces/RustroverProjects/audits/evm-hack-registry/51374-re-entrancy-causes-draining-of-funds-through-withdraw-swapto_exp
forge test -vvv
```

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/51374-re-entrancy-causes-draining-of-funds-through-withdraw-swapto.md)
- [Halborn assessment](https://www.halborn.com/audits/entangle-labs/entangle-trillion)
- Reduced local source: [test/51374-re-entrancy-causes-draining-of-funds-through-withdraw-swapto.sol](test/51374-re-entrancy-causes-draining-of-funds-through-withdraw-swapto.sol)
