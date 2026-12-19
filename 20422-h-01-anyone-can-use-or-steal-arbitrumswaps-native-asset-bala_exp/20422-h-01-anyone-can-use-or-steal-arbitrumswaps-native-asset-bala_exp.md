# Mugen ArbitrumSwaps — anyone unwraps the parked native refund

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/logic/wrong-condition

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/20422-h-01-anyone-can-use-or-steal-arbitrumswaps-native-asset-bala.md -->
<!-- date: 2023-01 -->

## Key info

| | |
|---|---|
| **Protocol** | Mugen |
| **Finding** | Pashov H-01, AuditVault 20422 |
| **Vulnerable code** | `ArbitrumSwaps.arbitrumSwaps` steps `WETH_DEPOSIT` and `WETH_WITHDRAW`; `stargateSwap` refund address |
| **Harm** | A 3 ETH bridge keeps 1 ETH in flight and refunds 2 ETH to the router. The next caller takes that 2 ETH. |
| **Chain** | local synthetic |

## TL;DR

`stargateSwap` passes `address(this)` as Stargate's `_refundAddress`, so surplus native gas stays on `ArbitrumSwaps`. The contract is not supposed to hold ETH. `arbitrumSwaps` with `WETH_DEPOSIT` then `WETH_WITHDRAW` wraps the whole balance and sends it to an address the caller picks.

## The vulnerable code

```solidity
function stargateSwap() external payable {
    router.swap{value: msg.value}(payable(address(this)));
}

function arbitrumSwaps(uint8[] calldata steps, bytes[] calldata data) external payable {
    // WETH_DEPOSIT wraps address(this).balance
    // WETH_WITHDRAW:
    uint256 bal = weth.balanceOf(address(this));
    // @> VULN: unwraps the whole contract WETH balance to a caller-supplied address
    weth.withdraw(bal);
    (bool ok,) = to.call{value: address(this).balance}("");
    require(ok, "send");
}
```

The review's fix is to pass `msg.sender` as the refund address.

## Root cause

Two assumptions disagree. The swap steps treat every wei on the contract as the caller's, and the Stargate call makes the contract the refund recipient. A back-run of the refund is enough. No role is required.

## Preconditions

Some `stargateSwap` has left native ETH on `ArbitrumSwaps`. Here the swapper sends 3 ETH, the router keeps 1 ETH as the bridged amount, and 2 ETH is refunded to the contract.

## Attack walkthrough

1. The swapper calls `stargateSwap` with 3 ETH.
2. The router keeps 1 ETH and sends 2 ETH to `ArbitrumSwaps`.
3. The thief calls `arbitrumSwaps` with `WETH_DEPOSIT` and `WETH_WITHDRAW` aimed at the thief.
4. Deposit wraps 2 ETH. Withdraw unwraps 2 ETH and forwards it.
5. The thief holds 2 ETH. The router still holds the 1 ETH that was actually bridged.

The control refunds to `msg.sender`. The contract balance stays 0. The same two steps pay the thief 0.

## Diagrams

```mermaid
flowchart TD
    A["Swapper sends 3 ETH into stargateSwap"] --> B["Router keeps 1 ETH and refunds 2 ETH"]
    B --> C["Refund address is the ArbitrumSwaps contract"]
    C --> D["Thief calls WETH_DEPOSIT then WETH_WITHDRAW"]
    D --> E["VULN: withdraw unwraps the whole contract balance"]
    E --> F["Thief receives the 2 ETH refund"]
    F --> G["Refund to msg.sender leaves the thief with 0"]
```

## Impact

Every native refund, and any ETH otherwise left on `ArbitrumSwaps`, is taken by the next caller of those two steps. In this reduction the loss is 2 ETH. The bridged 1 ETH is not taken.

## Remediation

Pass `msg.sender` as Stargate's refund address so the router does not accumulate a native balance.

## Fix

**Refund the Stargate surplus to the caller.** `stargateSwap` passes `msg.sender` as Stargate's refund address, so leftover native gas returns to the caller. Storage layout and the external interface stay the same. This is the refund-address change Mugen shipped ([Products commit c8cf19dd9c](https://github.com/Mugen-Finance/Products/commit/c8cf19dd9c8c59b4d1789685ab1bbe8104a02277)).

```diff
     function stargateSwap() external payable virtual {
-        router.swap{value: msg.value}(payable(address(this)));
+        router.swap{value: msg.value}(payable(msg.sender)); // FIX: refund address is msg.sender
     }
```

**Why it stops the exploit.** The swapper still sends 3 ETH. The router keeps 1 ETH as the bridged amount and sends the other 2 ETH to the refund address, which is the caller. In this run the caller is the Exploit. It has no `receive` function, so that transfer fails and the router reverts with `refund`. `thief.steal()` never runs. The revert rolls the call back: the thief holds 0, `ArbitrumSwaps` holds 0, and the router holds 0. An honest caller who can receive ETH keeps the 2 ETH surplus, the router keeps the bridged 1 ETH, and `WETH_DEPOSIT` then `WETH_WITHDRAW` still returns that caller's own 1 ETH.

**Provenance.** Pashov H-01 recommended `msg.sender` as the refund address. The review tree ([`61564a3`](https://github.com/Mugen-Finance/Products/tree/61564a3e1eac743cb9b89976cbefbcb0fd15f38f)) passed `address(this)`. Commit [`6deaed349c`](https://github.com/Mugen-Finance/Products/commit/6deaed349c) changed the argument to `params.to`. Commit [`c8cf19dd9c`](https://github.com/Mugen-Finance/Products/commit/c8cf19dd9c8c59b4d1789685ab1bbe8104a02277) ("audit changes round 2") set it to `msg.sender`, and later commits left that argument in place. The same commit also quotes the LayerZero fee and reserves gas for other findings. This patch applies the refund-address change to the synthetic `stargateSwap`, which takes the caller as `msg.sender` directly.

**Verified with Foundry.** The patched copy is
[patch/src/test/20422-h-01-anyone-can-use-or-steal-arbitrumswaps-native-asset-bala.sol](patch/src/test/20422-h-01-anyone-can-use-or-steal-arbitrumswaps-native-asset-bala.sol);
[test/20422-h-01-anyone-can-use-or-steal-arbitrumswaps-native-asset-bala_patch.sol](test/20422-h-01-anyone-can-use-or-steal-arbitrumswaps-native-asset-bala_patch.sol)
runs the same `Exploit` against it.

```bash
cd 20422-h-01-anyone-can-use-or-steal-arbitrumswaps-native-asset-bala_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_refund_is_stolen_with_weth_steps` (control, original code) | PASS: thief 2 ETH, router 1 ETH, ArbitrumSwaps 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `refund`; thief 0, ArbitrumSwaps 0, router 0 |
| `test_patched_callerKeepsRefundAndWithdrawsOwnEth` (honest caller) | PASS: caller net paid 1 ETH, router keeps 1 ETH, thief 0; the caller's own 1 ETH comes back from `WETH_DEPOSIT` then `WETH_WITHDRAW` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the `stargateSwap` call that passes `msg.sender` as the refund address.

## How to reproduce

```bash
cd 20422-h-01-anyone-can-use-or-steal-arbitrumswaps-native-asset-bala_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/20422-h-01-anyone-can-use-or-steal-arbitrumswaps-native-asset-bala.md
- Pashov review: https://github.com/pashov/audits/blob/master/solo/md/Mugen-security-review.md
