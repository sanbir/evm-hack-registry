# PREDICT — a trojaned balanceOf view lets Uniswap v4 difference-settlement credit a payment that never happened

> **Vulnerability classes:** vuln/defi/difference-settlement · vuln/dependency/trojaned-erc20 · vuln/logic/threshold-gated-view
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks BNB Chain at block 138,432,318 and `[PASS] testExploit` plus `[PASS] testControl_HonestSettleReverts`.

---

## Key info

| | |
|---|---|
| **Loss** | **14.599298967413452269 BNB** drained from the PREDICT/BNB Uniswap v4 pool on the single constructor transaction (the 1,245 later copycat swaps that drained the refilled pool are out of scope). The seedless Playground nets the same 14.599298967413452269 BNB. |
| **Vulnerable contract** | PREDICT token [`0xfAb8d3b7830ACEEC3475cdaB5d5Fd7A482d52C57`](https://bscscan.com/address/0xfab8d3b7830aceec3475cdab5d5fd7a482d52c57#code) (non-standard ERC20) |
| **Victim pool** | PREDICT/BNB via the Uniswap v4 PoolManager [`0x28e2Ea090877bF75740558f6BFB36A5ffeE9e9dF`](https://bscscan.com/address/0x28e2ea090877bf75740558f6bfb36a5ffee9e9df) |
| **Attack tx** | [`0xd9e4401f1e39b5c894fcc38ac53be8cd51458fb603df57e2b4a132712b01ab82`](https://bscscan.com/tx/0xd9e4401f1e39b5c894fcc38ac53be8cd51458fb603df57e2b4a132712b01ab82) |
| **Chain / block / date** | BNB Chain / fork block **138,432,318** (parent of the attack block) / 2026-12-10 |

## TL;DR

PREDICT imports a file named `@openzeppelin/contracts@5.7.0/token/ERC20/ERC20.sol` that is **not** the real OpenZeppelin ERC20. Its only change is the `balanceOf` *view*: it returns the real balance when `_balances[account] >= 800,000e18` and returns `0` otherwise. `transfer`, `_update` and `_balances` are a normal ERC20, so real balances always move correctly — only the view lies.

Uniswap v4 settles ERC20 payments **by difference**. Inside an `unlock`, a payer calls `sync(currency)` (which snapshots `currency.balanceOf(PoolManager)`), transfers tokens in, then calls `settle()`, and the manager credits `balanceOf(now) - snapshot`. For PREDICT both reads go through the trojaned `balanceOf`, so both cross the 800,000 cliff.

At the fork block the PREDICT/BNB pool (currency0 = native BNB, currency1 = PREDICT, fee 75, tickSpacing 1, no hook) holds **1,151,981.020357906994052522 PREDICT** in the PoolManager, above the cliff, so it reads truthfully. Inside one `unlock` the attacker:

1. sells that entire PREDICT reserve for **14.599298967413452269 native BNB**, opening a PREDICT debt equal to the amount sold and a positive BNB credit;
2. covers the PREDICT debt with two `sync`/`settle` cycles that each **borrow PREDICT from the PoolManager with `take()`** (dropping its real balance just below 800,000 so `balanceOf` reads 0), snapshot 0 with `sync()`, **return the borrowed PREDICT with `transfer()`** (manager back above the cliff), and `settle()` credits `balanceOf(now) - 0` = the manager's whole real balance against a near-zero net deposit. The two credits sum to exactly the swap debt, so the PREDICT delta closes at zero while the manager's real PREDICT balance is left untouched (borrow-and-return);
3. `take(native BNB, 14.599298967413452269)` to keep the coins.

`take`, `swap` and `settle` are all permissionless inside `unlock`, so the threshold-crossing PREDICT is a flash borrow from the PoolManager itself, not a privileged holding, and no PREDICT is minted to the attacker.

Reproduction: one unlock takes **14.599298967413452269 BNB** and leaves the manager's real PREDICT balance exactly as it was. The negative control runs the same sell-and-take without the cliff-crossing phantom credit; the PREDICT debt can never be covered for free, so the whole unlock reverts with `CurrencyNotSettled` — `balanceOf`'s trojaned cliff is the entire source of the gain.

## The call

```solidity
// PREDICT's verified source: the only change from OpenZeppelin ERC20 is this view.
function balanceOf(address account) public view virtual returns (uint256) {
    if  (_balances[account] >= 800000 * 10**18) { return _balances[account]; } // @> above the cliff: truthful
    else { return 0; }                                                          // @> below the cliff: lies, reads 0
}
```

v4 reads this view for the `sync` snapshot and again at `settle`. Borrow the PREDICT below 800,000 and the snapshot reads 0; return it and `settle` credits the manager's whole balance for a near-zero net deposit.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant M as PoolManager
    participant P as PREDICT
    A->>M: unlock
    A->>M: swap sell all PREDICT for BNB
    loop two phantom credit cycles
        A->>M: take PREDICT below 800k
        A->>P: balanceOf reads 0
        A->>M: sync snapshot 0
        A->>M: transfer PREDICT back
        A->>M: settle credits full balance
    end
    A->>M: take 14 point 6 BNB
    A->>A: keep the BNB
```

## Fix

**Make `balanceOf` honest: return the real stored balance, like the real OpenZeppelin ERC20.** The one-point change removes the 800,000 threshold branch from the view. With a truthful `balanceOf`, v4's difference settlement credits only what is actually delivered: borrowing PREDICT below the cliff no longer makes the `sync` snapshot read 0, so each `take`/`sync`/`transfer`/`settle` cycle credits exactly the amount returned (net zero), the swap debt can never be paid for free, and the whole unlock reverts — exactly as the negative-control test shows.

```diff
     function balanceOf(address account) public view virtual returns (uint256) {
-    if  (_balances[account] >= 800000 * 10**18) {
-        return _balances[account];
-    } else {
-        return 0;
-    }
+        return _balances[account];
     }
```

**Why it stops the exploit.** The drain depends on `sync` snapshotting `0` while the manager actually holds the reserve. That only happens because `balanceOf` returns `0` once the real balance is dropped below 800,000 by `take()`. A truthful `balanceOf` snapshots the real (reduced) balance, so `settle` credits `balanceOf(now) - snapshot = amount returned`, never the manager's whole balance. The two credits then sum to a few PREDICT instead of the full `reserve`, the swap's PREDICT debt stays open, and v4 reverts the unlock with `CurrencyNotSettled`. No BNB leaves the pool.

> **Note.** PREDICT is a deliberately trojaned token — the threshold-gated `balanceOf` is the mechanism the deployer used to make the pool mis-settle, not an accidental bug. The honest `balanceOf` above is the only change that makes PREDICT behave as the standard ERC20 it claims to import; a protocol that lists arbitrary tokens in a v4 pool cannot assume `balanceOf` is faithful, so the defensive counterpart is to never settle third-party tokens purely by trusting their `balanceOf` difference. The source is verified on BscScan; no fixed redeploy exists (the token is the attacker's own), so the Solidity above is the corrective patch, not something the project shipped.

**Verified with Foundry.** The patched source ([patch/src/@openzeppelin/contracts@5.7.0/token/ERC20/ERC20.sol](patch/src/@openzeppelin/contracts@5.7.0/token/ERC20/ERC20.sol)) is compiled with the on-chain token's exact settings (solc 0.8.34, evm `default`; the original source reproduces the deployed bytecode, so the patched runtime differs only by the fix) and etched over PREDICT at the fork block ([patch/runtime/](patch/runtime/0xfab8d3b7830aceec3475cdab5d5fd7a482d52c57.hex)). `vm.etch` replaces only the code, so PREDICT's storage — including the pool's reserve — is preserved. [test/PREDICT_patch.sol](test/PREDICT_patch.sol) runs the Playground exploit against both versions:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-PREDICT_exp --match-path test/PREDICT_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPool` (original code) | PASS: attacker nets 14.599298967413452269 BNB; manager PREDICT unchanged |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts (`CurrencyNotSettled`); attacker gets 0 BNB; pool BNB and PREDICT untouched |
| `test_patched_balanceOfHonest` (token still works) | PASS: a sub-800,000 balance now reads truthfully and ordinary transfers still move real balances |

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-PREDICT_exp -vv
```

`testExploit` asserts the attacker nets 14.599298967413452269 BNB and that the PoolManager's real PREDICT balance is unchanged (borrow-and-return). `testControl_HonestSettleReverts` runs the same sell-and-take without the cliff-crossing phantom credit and asserts the unlock reverts (`CurrencyNotSettled`), isolating the trojaned `balanceOf` cliff as the sole source of profit.
