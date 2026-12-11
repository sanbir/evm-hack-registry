# Paraluni MasterChef Exploit — Reentrancy in `depositByAddLiquidity` via Malicious Token

> **Vulnerability classes:** vuln/reentrancy/single-function

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [ParaProxy](sources/ParaProxy_633Fa7).

---

## Key info

| | |
|---|---|
| **Loss** | ~$1.7M (USDT + BUSD drained from Paraluni MasterChef pools) |
| **Vulnerable contract** | Paraluni `MasterChef` (proxy `0x633Fa7…` / `ParaProxy`) on BSC |
| **Chain / block / date** | BSC / 13,608,182 / Mar 2022 |
| **Bug class** | Reentrancy via a malicious deposit token — `depositByAddLiquidity` transfers an attacker-controlled token *into* the pool while adding liquidity, and the token's `transferFrom` callback re-enters MasterChef to deposit again before accounting settles. |

---

## TL;DR

The attacker deploys an `EvilToken` whose `transferFrom` is hooked: whenever MasterChef pulls it during
`depositByAddLiquidity`, `EvilToken.transferFrom` calls back into MasterChef:

```solidity
function transferFrom(address, address, uint256) external returns (bool) {
    if (address(masterchef) != address(0) && msg.sender != address(masterchef)) {
        usdt.approve(address(masterchef), max);
        busd.approve(address(masterchef), max);
        masterchef.depositByAddLiquidity(18, [usdt, busd], [usdt.balanceOf(this), busd.balanceOf(this)]);
    }
    return true;
}
```

So a single `depositByAddLiquidity` for pool 18 (USDT/BUSD) recursively triggers further deposits while
the MasterChef's `userInfo`/pool accounting for the outer deposit is mid-update. The re-entry inflates
the attacker's `userInfo` stake (and the liquidity added) far beyond the capital actually committed.
The attacker then `redeem()`s (`withdrawAndRemoveLiquidity`) the inflated stake, pulling real USDT +
BUSD out of the pools.

---

## Root cause

A **CEI violation + trusting an external token transfer during a staking deposit**. MasterChef's
`depositByAddLiquidity` swaps/adds liquidity using caller-supplied tokens, which means it executes
`token.transferFrom(…)` on tokens the caller chooses. For a malicious token, that `transferFrom` is a
reentry point, and because MasterChef updates the user's staked position *after* the liquidity add
(the external call), the nested deposit sees/creates a larger position than it should.

Same family as the Cream, Hundred, and many "malicious token reentrancy" staking-pool bugs.

---

## Preconditions

- MasterChef pool that accepts arbitrary/token-pair deposits via `depositByAddLiquidity`.
- Seed USDT/BUSD to fund the initial liquidity (flash-loanable).

---

## Diagrams

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker
    participant M as MasterChef
    participant E as EvilToken (transferFrom hook)
    participant P as USDT/BUSD pool 18

    A->>M: depositByAddLiquidity(18, [EvilToken, …], amounts)
    M->>E: transferFrom(...)  (during liquidity add)
    E->>M: depositByAddLiquidity(18, [USDT,BUSD], …)  ⚠️ re-enter before accounting settles
    M->>P: add more liquidity#59; userInfo[attacker] inflates
    M-->>E: return
    A->>M: withdrawAndRemoveLiquidity(inflated stake)
    M-->>A: real USDT + BUSD out
```

```mermaid
flowchart TD
    D["depositByAddLiquidity(pool, [evilToken,…])"] --> TF["evilToken.transferFrom → hook"]
    TF --> RE["re-enter depositByAddLiquidity (USDT/BUSD)<br/>userInfo/liquidity inflates"]
    RE --> W["withdrawAndRemoveLiquidity(inflated)"]
    W --> OUT(["USDT + BUSD drained"])

    style TF fill:#fff3e0,stroke:#ef6c00
    style RE fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style OUT fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **`nonReentrant`** on all deposit/withdraw functions.
2. **CEI**: update `userInfo` / pool accounting **before** the external token transfer / liquidity add.
3. **Whitelist deposit tokens** — never accept arbitrary caller-supplied token addresses in a staking
   deposit path.
4. **Invariant checks** (total staked == sum of userInfo) after each deposit.

---

## Fix

**Only add liquidity with the pool pair's own two tokens.** `addLiquidityInternal` now requires
the two deposit tokens to be the pool LP pair's `token0` / `token1` (in either order) before it
approves the router and measures its LP balance around `paraRouter.addLiquidity`. The check sits
in the helper shared by `depositByAddLiquidity`, `depositByAddLiquidityETH` and `depositSingle`.
Nothing else changes: no storage layout change, no interface change, no constructor or immutable.

```diff
     function addLiquidityInternal(address _lpAddress, address _user, address[2] memory _tokens, uint256[2] memory _amounts) internal returns (uint){
         //Stack too deep, try removing local variables
         DepositVars memory vars;
+        require(_isPoolPair(_lpAddress, _tokens), "deposit: not the pool tokens"); // FIX: only the pool pair's own tokens
         approveIfNeeded(_tokens[0], address(paraRouter), _amounts[0]);
         approveIfNeeded(_tokens[1], address(paraRouter), _amounts[1]);
         vars.oldBalance = IERC20(_lpAddress).balanceOf(address(this));
         (vars.amountA, vars.amountB, vars.liquidity) = paraRouter.addLiquidity(_tokens[0], _tokens[1], _amounts[0], _amounts[1], 1, 1, address(this), block.timestamp + 600);
         vars.newBalance = IERC20(_lpAddress).balanceOf(address(this));
         require(vars.newBalance > vars.oldBalance, "B:E");
         vars.liquidity = vars.newBalance.sub(vars.oldBalance);
         addChange(_user, _tokens[0], _amounts[0].sub(vars.amountA));
         addChange(_user, _tokens[1], _amounts[1].sub(vars.amountB));
         return vars.liquidity;
+    }
+
+    // FIX: the tokens must be the pool LP pair's token0/token1 (either order)
+    function _isPoolPair(address _lpAddress, address[2] memory _tokens) private view returns (bool) {
+        address t0 = IParaPair(_lpAddress).token0();
+        address t1 = IParaPair(_lpAddress).token1();
+        return (_tokens[0] == t0 && _tokens[1] == t1) || (_tokens[0] == t1 && _tokens[1] == t0);
     }
```

**Why it stops the exploit.** `addLiquidityInternal` credits the caller with
`newBalance - oldBalance` of the pool's LP token, measured around a `paraRouter.addLiquidity` call
on whatever tokens the caller passed. The attacker passed two EvilTokens, so that call added
liquidity to a different (EvilToken) pair, and the router's `transferFrom` on the EvilToken
re-entered `depositByAddLiquidity` with the real USDT/BUSD. The nested deposit's pool-18 LP was
credited to the EvilToken, and then counted a second time as the outer call's LP delta for the
attacker. With the fix, the outer deposit reverts with `deposit: not the pool tokens` before any
router call, because EvilTokens are not pool 18's USDT/BUSD. The hook never runs, the flash swap
unwinds, nothing is credited and pool 18 keeps all 200,265.99 LP. Honest USDT/BUSD deposits pass
the check and are credited exactly the LP MasterChef received.

**Provenance.** BlockSec's analysis
([Not All Tokens Are Good](https://blocksec.com/blog/not-all-tokens-are-good-the-quick-analysis-of-the-paraluni-attack))
names the missing check that the pool's reserve tokens equal the passed tokens as a root cause,
next to the re-entrant deposit it enables. No code fix from Paraluni was found, and the MasterChef
proxy was never upgraded (its implementation slot on BSC still points at `0xa386f308…`), so this code
change is ours. It is remediation item 3 above, applied as "only the pool's own pair tokens"
rather than a separate whitelist. A `nonReentrant` guard (item 1) would also stop this attack but
needs a new storage slot behind the proxy; the token check removes the double count with no layout change.

**Verified with Foundry.** The patched source ([patch/src/MasterChef.sol](patch/src/MasterChef.sol))
is compiled with the on-chain implementation's exact compiler settings and etched over the
`MasterChef` implementation behind the `ParaProxy` at the fork block
([patch/runtime/](patch/runtime/0xa386f30853a7eb7e6a25ec8389337a5c6973421d.hex)).
[test/Paraluni_patch.sol](test/Paraluni_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2022-03-Paraluni_exp --match-path test/Paraluni_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPool18` (control, original code) | PASS: attacker nets 9,846.38 USDT + 9,874.94 BUSD; MasterChef's pool-18 LP drops from 200,265.99 to 190,347.07 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `deposit: not the pool tokens`; pool-18 LP stays at 200,265.99, `poolsTotalDeposit(18)` unchanged, attacker gets 0 USDT / 0 BUSD |
| `test_patched_honestDepositAndWithdrawStillWork` (deposits still work) | PASS: a 2,000 USDT + 2,000 BUSD deposit is credited 1,983.78 LP (exactly the LP received); withdrawing it returns 3,980.01 USDT+BUSD (less the withdraw fee) |

The original `test/Paraluni_exp.sol` fails on the saved fork state with `CreateCollision` (the
state already has code at the test contract's first CREATE address); the patch test deploys its
attack contract with CREATE2 to avoid that.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed MasterChef. "Go to the fix" stops on the new token check in
`addLiquidityInternal`, where the deposit with the two EvilTokens reverts.

---

## How to reproduce

```bash
_shared/run_poc.sh 2022-03-Paraluni_exp -vvvvv
```

- RPC: BSC archive. `foundry.toml` uses `bnb.api.onfinality.io/public`.
- Result: `[PASS]` — `redeem()` pulls inflated USDT + BUSD to the attacker.

---

*Reference: Paraluni MasterChef reentrancy via malicious token, BSC, Mar 2022 (~$1.7M).*
