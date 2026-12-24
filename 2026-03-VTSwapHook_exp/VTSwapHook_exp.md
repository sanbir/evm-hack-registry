# VTSwapHook Exploit — "I Want to Receive This Amount" Was Treated as "I Pay This Amount"

> **Vulnerability classes:** vuln/logic/wrong-condition · vuln/logic/price-calculation · vuln/logic/missing-validation
> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at [this project folder](.). Full verbose trace: [output.txt](output.txt). Vulnerable contract source is verified on Arbiscan and fetched into [sources/VTSwapHook_bf4b4a](sources/VTSwapHook_bf4b4a) (compiler `v0.8.26+commit.8a97fa7a`, optimizer enabled, runs=200, no proxy).

---

## Key info

| | |
|---|---|
| **Loss** | 4,507,034.03 vATH + 2,007,935.14 ATH reported. The test on this page repeats one round of the attack: 1,000,927 vATH + 972,047 ATH |
| **Vulnerable contract** | VTSwapHook — [`0xbf4b4A83708474528A93C123F817e7f2A0637a88`](https://arbiscan.io/address/0xbf4b4a83708474528a93c123f817e7f2a0637a88#code) |
| **Attacker EOA** | [`0xF378840dE079c70f55218cD3AF99D2D81ba154BA`](https://arbiscan.io/address/0xf378840de079c70f55218cd3af99d2d81ba154ba) |
| **Attack contract** | [`0x959EC1872100eccb8C9AC355304fED81FA5d237E`](https://arbiscan.io/address/0x959ec1872100eccb8c9ac355304fed81fa5d237e) |
| **Attack tx** | [`0x61a37afac7991e25391d72846819644a0938ce20ebab25ccf3a1123e1bb9459d`](https://arbiscan.io/tx/0x61a37afac7991e25391d72846819644a0938ce20ebab25ccf3a1123e1bb9459d) |
| **Chain / block / date** | Arbitrum / 446,382,719 / March 2026 |
| **Compiler** | solc `v0.8.26+commit.8a97fa7a` (verified), optimizer=1, runs=200 |
| **Bug class** | Two different kinds of swap are handled in the same way: the pool mixes up what the user pays and what the user gets |

## TL;DR

In Uniswap V4 there are two ways to ask for a swap: "I **pay** exactly this amount" and "I want to **receive** exactly this amount".
VTSwapHook is an extension for Uniswap V4 with its own price formula. **It knew only the first way.** For the second one, it
calculated the price as if the user paid the amount. So the two sides of the trade were swapped.

1. The attacker pays 747,173 ATH and gets 1,719,220 vATH. This is a normal trade, about 2.3 vATH for 1 ATH.
2. Then they say: "I want to receive 1,719,220 **ATH**." A correct price would be several million vATH.
3. The pool calculates: "For 1,719,220 **vATH** you get 718,293 ATH." Then it turns this around by mistake: the attacker pays
   **718,293 vATH** and receives **1,719,220 ATH**.
4. After both trades, the attacker has a plus in both tokens: **1,000,927 vATH and 972,047 ATH**. They take it and pay nothing.

> The saved trace says only that the test passes. The amounts come from our tests of the original contract. See the Fix section.

---

## Background — what VTSwapHook does

ATH is a normal token. vATH is a version of it that is locked for some time, so it is cheaper. VTSwapHook is a pool where you can
change one into the other.

It uses **Uniswap V4 hooks**. A hook is an extra contract that Uniswap calls before a swap. This hook replaces the price formula
completely. Uniswap only does what the hook says.

Uniswap tells the hook the wanted amount in `amountSpecified`. The **sign** says what kind of swap it is:

| `amountSpecified` | Meaning |
|---|---|
| negative, for example −100 | "I pay exactly 100" (*exact input*) |
| positive, for example +100 | "I want to receive exactly 100" (*exact output*) |

In V4, all trades inside one `unlock()` are added up. Only at the end you must pay what you owe. If you owe nothing, you may take
your plus.

---

## The vulnerable code

### 1. The hook doesn't look at the kind of swap

```solidity
(specifiedAmount, unspecifiedAmount) = IVTSwapHookHelper(vtSwapHookHelper).doGetUnspecifiedAmount(
    IVTSwapHook(this), params.zeroForOne, params.amountSpecified      // ⚠️ + or − makes no difference for the price
);
...
// VT -> T swap (user sends VT, receives T)
reserve0 += specifiedAmount;   // VT increases (received from user, including fee)   ⚠️ only true for exact input
reserve1 -= unspecifiedAmount; // T decreases (sent to user)                         ⚠️ only true for exact input
```
([src_market_VTSwapHook.sol:187-208](sources/VTSwapHook_bf4b4a/src_market_VTSwapHook.sol#L187-L208))

The helper takes the amount without its sign and calculates: "how much do I give for this payment?"

### 2. The base contract does know the difference

```solidity
if (exactInput) {
    specified.take(poolManager, address(this), specifiedAmount, true);        // the user pays the specified amount
    unspecified.settle(poolManager, address(this), unspecifiedAmount, true);
} else {
    unspecified.take(poolManager, address(this), unspecifiedAmount, true);    // the user pays the other amount
    specified.settle(poolManager, address(this), specifiedAmount, true);      // and receives the specified amount
}
```
([BaseCustomCurve.sol](sources/VTSwapHook_bf4b4a/lib_uniswap-hooks_src_base_BaseCustomCurve.sol))

This part is correct. But it gets the wrong number for `unspecifiedAmount`.

---

## Root cause — why it was possible

**The price was calculated for one trade, and the tokens were moved for another one.**

| | What the attacker asked for | What the helper calculated | What happened |
|---|---|---|---|
| Pays | vATH, amount open | 1,719,220 vATH | **718,293 vATH** |
| Receives | 1,719,220 ATH | 718,293 ATH | **1,719,220 ATH** |

ATH is worth more than vATH. So this mistake always helps the user who wants ATH. They get 1 ATH for 0.42 vATH, although 1 ATH costs
more than 2 vATH.

### What is not the cause

- **The way the fee is booked.** An older version of this page said that the pool adds the full payment to its reserve but calculates
  with the amount after the fee. This is normal. The pool really receives the full payment, and the fee stays there. The fee
  is 0.3%. It can't explain a trade that is wrong by a factor of more than five.
- **Uniswap V4.** It only follows the instructions of the hook. This is how it should work.
- **`unlock()` and paying at the end.** They make the attack possible without own money. With own money, it works too.

---

## Preconditions

- Anyone can use the pool.
- The pool has a lot of both tokens: 4,874,766 vATH and 2,134,781 ATH.
- No own money and no loan are needed.

---

## Attack walkthrough (with on-chain numbers from the trace)

The steps are in [test/VTSwapHook_exp.sol:116-147](test/VTSwapHook_exp.sol#L116-L147).

| # | Step | vATH | ATH |
|---|---|---:|---:|
| 1 | Open `unlock()` in Uniswap V4 | 0 | 0 |
| 2 | **Swap 1**: pay exactly 35% of the pool's ATH | +1,719,220 | −747,173 |
| 3 | **Swap 2**: receive exactly 1,719,220 ATH | −718,293 | +1,719,220 |
| | **Total** | **+1,000,927** | **+972,047** |
| 4 | Take both amounts with `manager.take()` | | |
| 5 | Close `unlock()`. There is nothing to pay | | |

The attacker reuses the number from swap 1 in swap 2, although the first one is in vATH and the second one in ATH.

---

## Diagrams

### Attack sequence

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant U as Uniswap V4
    participant H as VTSwapHook

    A->>U: unlock()
    A->>U: I pay 747,173 ATH
    U->>H: price?
    H-->>U: 1,719,220 vATH (correct)
    A->>U: I want to receive 1,719,220 ATH
    U->>H: price?
    rect rgb(255,235,238)
    H-->>U: 718,293 (the price for paying 1,719,220 vATH)
    end
    Note over U: the attacker owes 718,293 vATH<br/>and gets 1,719,220 ATH
    U-->>A: take 1,000,927 vATH and 972,047 ATH
```

### The two kinds of swap

```mermaid
flowchart TD
    Q{"amountSpecified"} -- "negative:<br/>I pay this amount" --> I["Helper calculates what the user gets"]
    I --> I2["Correct"]
    Q -- "positive:<br/>I want to receive this amount" --> O["The helper calculates the same,<br/>as if the user paid it"]
    O --> O2["Payment and result are swapped"]
    Q -. "fixed" .-> F["Positive amounts are rejected"]

    style Q fill:#fff3e0,stroke:#ef6c00
    style I2 fill:#c8e6c9,stroke:#2e7d32
    style O fill:#ffcdd2,stroke:#c62828
    style O2 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style F fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Reject what you don't support.** If the hook can't calculate "I want to receive", it must refuse this swap. See the Fix
   section.
2. **Or write a second formula** for this kind of swap. It must round in favor of the pool.
3. **Test all four cases**: both directions, each with a fixed payment and with a fixed result.
4. **Test a round trip.** Somebody who swaps there and back must never have more than before.
5. **Give amounts a clear name.** `specifiedAmount` doesn't say who pays it. `amountIn` and `amountOut` do.

---

## Fix

**Reject exact-output swaps the hook cannot price.** `_getUnspecifiedAmount()` now reverts
unless `amountSpecified < 0`, so the hook only accepts exact-input swaps. One line is added;
storage layout, the external interface and exact-input swaps in both directions are unchanged.

```diff
     function _getUnspecifiedAmount(
         IPoolManager.SwapParams calldata params
     ) internal override returns (uint256 unspecifiedAmount) {
+        if (params.amountSpecified >= 0) revert("Exact output not supported"); // quote and reserve update treat specifiedAmount as the input
         uint256 specifiedAmount;
         address vtSwapHookHelper = IProtocol(protocol).vtSwapHookHelper();
         (specifiedAmount, unspecifiedAmount) = IVTSwapHookHelper(vtSwapHookHelper).doGetUnspecifiedAmount(
```

**Why it stops the exploit.** In Uniswap V4 a positive `amountSpecified` means exact output.
The hook does not handle that case. Its helper prices `|amountSpecified|` as the amount sold, and
the reserve update adds `specifiedAmount` to the incoming side. The PoC's second leg
(`zeroForOne`, `amountSpecified = +1,719,220` ATH) asks for 1,719,220 ATH out. The helper logs
`VT => T` with `amountAfterFee` 1,714,078 and returns 718,293. `BaseCustomCurve` then charges
718,293 vATH for 1,719,220 ATH. The first leg had paid 747,173 ATH for 1,719,220 vATH, so the
attacker is left with +1,000,927 vATH and +972,047 ATH in PoolManager deltas, and takes them.
With the patch, the exact-input first leg runs as before and the exact-output second leg reverts
with `Exact output not supported`. The PoolManager wraps the revert (`WrappedError(…, HookCallFailed)`),
the whole `unlock` rolls back, and the hook keeps its 4,874,766 vATH and 2,134,781 ATH of claims.

**Provenance.** Derived. No post-mortem, fix commit or patched redeploy was found: the only public
source is the DefimonAlerts alert, and searches for the contract names and the vault found no code
or analysis. The `VTSwapHookHelper` that does the pricing
([`0xa341…a134`](https://arbiscan.io/address/0xa341e92b22b1a2c94b24163eae09aed34e8ea134)) is not
verified on Arbiscan, so the patch goes in the verified hook and limits it to the one swap mode
its pricing and bookkeeping implement. Crediting the
incoming reserve with the full pre-fee input is ordinary fee retention: the hook really receives
the whole input as PoolManager claims. The exploitable step is the exact-output leg being priced
as an exact-input sale (the fee is 0.3%; that leg paid out 1,719,220 ATH for 718,293 vATH).

**Verified with Foundry.** The patched source
([patch/src/src/market/VTSwapHook.sol](patch/src/src/market/VTSwapHook.sol)) is compiled with the
on-chain contract's exact compiler settings (solc 0.8.26, via-IR), immutables carried over, and
etched over the live hook at the fork block
([patch/runtime/](patch/runtime/0xbf4b4a83708474528a93c123f817e7f2a0637a88.hex)).
[test/VTSwapHook_patch.sol](test/VTSwapHook_patch.sol) runs the PoC's own `VTSwapHookExploit`
against both versions:

```bash
_shared/run_poc.sh 2026-03-VTSwapHook_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_roundTripDrainsHook` (control, original code) | PASS: attacker gets 1,000,927.09 vATH + 972,047.05 ATH, all out of the hook's PoolManager claims |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `WrappedError(hook, beforeSwap, "Exact output not supported", HookCallFailed)`; hook claims, both reserves and the attacker's balances unchanged |
| `test_patched_exactInputSwapsStillWork` (functionality) | PASS: 10,000 ATH → 27,138.28 vATH → 9,940.34 ATH, each leg equal to the hook's own quote and booked in the reserves; the round trip pays the fee |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed hook. "Go to the fix" jumps to the new check rejecting the
exact-output swap; the first, exact-input swap still goes through.

## How to reproduce

The PoC is designed to run fully **offline** against the committed fork state in [anvil_state.json](anvil_state.json) via the shared anvil harness — no RPC needed:

```bash
_shared/run_poc.sh 2026-03-VTSwapHook_exp -vvvvv
```

- **Chain / fork block:** Arbitrum, block `446,382,719` (`0x1a9b427f`, confirmed in [anvil_state.json](anvil_state.json)).
- **Expected outcome on a clean fork:** `[PASS]` with the attacker's vATH and ATH balances strictly increasing (`assertGt` checks in `testExploit`), and the `balanceLog` modifier printing the before→after balances for both tokens.

> **Note on the saved run.** [output.txt](output.txt) shows `[PASS] testExploit()` ([output.txt:452](output.txt#L452)), but no trace of the calls.

*Reference: [DefimonAlerts on X — alert tweet](https://x.com/DefimonAlerts/status/2038647146098954283).*
