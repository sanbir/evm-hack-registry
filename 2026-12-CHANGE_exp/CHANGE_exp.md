# CHANG'E — a swap helper pays invite rewards on a fake buy routed through a caller-supplied router

> **Vulnerability classes:** vuln/input-validation/caller-controlled-router · vuln/defi/reward-pool-drain · vuln/logic/balance-growth-as-bought
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks BNB Chain at block 141,037,952 and `[PASS] testExploit` plus `[PASS] testControl_NoInviteDrainNoProfit`.

---

## Key info

| | |
|---|---|
| **Loss** | **2,011,912.57 CHANG'E** — the invite reward pool's entire balance — sold into the CHANG'E/USDT pair, which lost **5,893.37 USDT** (6,293.88 → 400.52). The attacker kept **5,858.512565472497960840 USDT**. The seedless Playground nets the same 5,858.51 USDT. |
| **Vulnerable contract** | Swap helper proxy [`0xcD0d033ca72be1C04A770Fe05E7B2b5dBdAF4345`](https://bscscan.com/address/0xcd0d033ca72be1c04a770fe05e7b2b5dbdaf4345) (`safeSwapWithInvite`; implementation `0xc148…d37f`, unverified) |
| **Victim** | Invite reward pool [`0x4DdA929704E6af16AB8345487c8Ea5503fC9880f`](https://bscscan.com/address/0x4dda929704e6af16ab8345487c8ea5503fc9880f) and the CHANG'E/USDT PancakeSwap pair [`0x81ea55f33bF1ec9bF994a353D0c004F2528cC5F0`](https://bscscan.com/address/0x81ea55f33bf1ec9bf994a353d0c004f2528cc5f0) |
| **Attack tx** | [`0x3ec5bf22170dfc567ffe01f8c1f4b2fa87e2a9cdf48c083cf34765525cca28ee`](https://bscscan.com/tx/0x3ec5bf22170dfc567ffe01f8c1f4b2fa87e2a9cdf48c083cf34765525cca28ee) |
| **Chain / block / date** | BNB Chain / fork block **141,037,952** (one block before the attack tx) / 2026-12-23 |

## TL;DR

CHANG'E ships a swap helper with an "invite" incentive. `safeSwapWithInvite(router, path, amountIn, …, to, inviter)` pulls `amountIn` of `path[0]` from the caller, approves and calls **the router the caller names**, and then treats the growth of the helper's *own* `path[1]` balance as "the amount bought". It sends 0.3% of that to a fee address and the rest to `to`, and then tells the invite reward pool to pay 5% of the rest to the buyer and 20% (capped at 100,000 CHANG'E a call) to the inviter, **out of the pool's own CHANG'E**. The router is never checked against PancakeSwap and the inviter can be any address.

So the "buy" never has to happen. The attacker points `router` at a contract that performs no swap and instead moves the attacker's *own* CHANG'E into the helper. The helper sees its CHANG'E balance rise, counts it as bought, returns it less the 0.3% fee, and the reward pool tops it up by 25% (5% buyer + 20% inviter). Each call costs 1 wei of USDT and leaves the attacker with ~24.6% more CHANG'E than before — pure reward-pool emission. After 40 calls the pool's 2,011,912 CHANG'E is gone.

The working capital is a no-fee Lista Moolah flash loan of 100 USDT: buy 99 USDT of CHANG'E as the seed, compound it 40 times through the helper until the reward pool is empty, sell the whole 2,011,912 CHANG'E into the CHANG'E/USDT pair for 5,893.37 USDT, and repay. The round trip nets **5,858.51 USDT**.

A benign buy-and-sell of the same 99 USDT with no `safeSwapWithInvite` step only pays swap and token fees and *loses* 63.57 USDT — so the invite-reward drain is the entire source of the gain.

## The call

The implementation is unverified; this is the behaviour reconstructed from the trace:

```solidity
function safeSwapWithInvite(
    address router, address[] calldata path, uint256 amountIn, uint256 amountOutMin,
    uint256, address to, uint256 deadline, address inviter
) external {
    IERC20(path[0]).transferFrom(msg.sender, address(this), amountIn);
    uint256 before = IERC20(path[1]).balanceOf(address(this));
    IERC20(path[0]).approve(router, amountIn);
    IRouter(router).swapExactTokensForTokensSupportingFeeOnTransferTokens(   // @> calls the CALLER's router
        amountIn, amountOutMin, path, address(this), deadline);
    uint256 bought = IERC20(path[1]).balanceOf(address(this)) - before;      // @> balance growth == "bought"
    uint256 rest = bought - bought * 3 / 1000;                               // 0.3% to the fee address
    IERC20(path[1]).transfer(to, rest);
    rewardPool.payInvite(to, inviter, rest);   // 5% to buyer, 20% (<=100000) to inviter, from the pool's CHANG'E
}
```

Because `router` is caller-supplied and `bought` is just the helper's balance delta, a router that sends the attacker's own CHANG'E to the helper makes `bought` equal that CHANG'E for 1 wei of USDT. The invite payout is then emitted against CHANG'E the attacker never actually bought, so each call is a 25% draw on the reward pool.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant M as Moolah
    participant P as Pair
    participant H as Helper
    participant R as RewardPool
    A->>M: flash loan 100 USDT no fee
    A->>P: buy 99 USDT of CHANGE as seed
    loop 40 calls until pool empty
        A->>H: safeSwapWithInvite with fake router
        H->>A: return CHANGE less 0.3 percent
        R->>A: pay 5 percent buyer plus 20 percent inviter
    end
    A->>P: sell all CHANGE for USDT
    A->>M: repay flash loan
```

## Fix

**Only route through a trusted router.** The helper hands `approve` and the swap call to whatever `router` the caller passes, which is what lets the attacker substitute a contract that performs no swap. Restrict `router` to the canonical PancakeSwap router (or a stored allow-list set by an admin). One line:

```diff
 function safeSwapWithInvite(
     address router, address[] calldata path, uint256 amountIn, uint256 amountOutMin,
     uint256 unused, address to, uint256 deadline, address inviter
 ) external {
+    require(router == PANCAKE_ROUTER, "router not allowed");
     IERC20(path[0]).transferFrom(msg.sender, address(this), amountIn);
     uint256 before = IERC20(path[1]).balanceOf(address(this));
     IERC20(path[0]).approve(router, amountIn);
     IRouter(router).swapExactTokensForTokensSupportingFeeOnTransferTokens(
         amountIn, amountOutMin, path, address(this), deadline);
     ...
 }
```

**Why it stops the exploit.** The drain needs the helper to credit CHANG'E that was never bought with the supplied `amountIn`. With the swap forced through the real PancakeSwap router, 1 wei of USDT buys essentially 0 CHANG'E, so `bought` is ~0 and the invite payout is ~0; the reward pool is never tapped. The attacker's own CHANG'E can no longer be laundered into the helper's balance delta because the fake router is rejected before any approval or call is made. An honest buyer who really swaps `amountIn` through PancakeSwap still earns the invite reward on the CHANG'E they genuinely bought, so the feature keeps working.

A stronger version additionally stops trusting the raw balance delta: measure "bought" from the router's returned output for `path`, and require `path[0]` to be the fee/USDT token and `path[1]` to be CHANG'E, so a caller cannot nominate CHANG'E as the input and feed its own tokens in. The router allow-list above is the smaller change and already removes the only untrusted call in the function.

> **Provenance.** The incident was flagged by [@_sikk718](https://x.com/_sikk718/status/2136152986527412726). Both the swap-helper implementation (`0xc148…d37f`) and the reward-pool implementation (`0x5b15…d9d8`) are unverified on BscScan, so the Solidity above is reconstructed from the on-chain trace and is the recommended patch, not something the project is known to have shipped.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-CHANGE_exp -vv
```

`testExploit` asserts the attacker nets exactly 5,858.512565472497960840 USDT, that `safeSwapWithInvite` is called 40 times, and that the reward pool's CHANG'E goes from 2,011,912.57 to 0. `testControl_NoInviteDrainNoProfit` runs the same buy-and-sell round trip without the `safeSwapWithInvite` step and asserts it loses money, isolating the vulnerable call as the sole source of profit.
