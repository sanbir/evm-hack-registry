# Nested Finance — tokens sent directly to the FeeSplitter inflate the payout of newly issued shares

> **Vulnerability classes:** vuln/defi/donation-inflated-payout · vuln/logic/balance-based-accounting · vuln/access-control/unprotected-function
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks Polygon at block 99,344,964 and `[PASS] testExploit` plus `[PASS] testControl_NoDonationNoProfit`.

---

## Key info

| | |
|---|---|
| **Loss** | **11,871.449356 USDC.e** drained from the Nested FeeSplitter in this transaction (it held 11,917.264973 USDC.e and was left with 45.815617); the attacker kept **11,291.830236 USDC.e** after repaying the flash loan. The campaign ran 13 txs across Polygon, BSC and Ethereum for ~20K USD in total. The seedless Playground nets the same 11,291.830236 USDC.e. |
| **Vulnerable contract** | Nested FeeSplitter [`0x449D088C9f184AF598fe72d26742A58A11c5200f`](https://polygonscan.com/address/0x449d088c9f184af598fe72d26742a58a11c5200f#code) |
| **Victim** | the FeeSplitter's shareholders — the NFT owners, Nested treasury and buybacker whose fees were sitting unclaimed in the contract |
| **Attack tx** | [`0xd362a3d5fdd4048d2987d947558ded1685d55d3f5b63671cc579485603605735`](https://polygonscan.com/tx/0xd362a3d5fdd4048d2987d947558ded1685d55d3f5b63671cc579485603605735) |
| **Chain / block / date** | Polygon / fork block **99,344,964** (one block before the attack tx) / 2026-12-19 |

## TL;DR

`FeeSplitter` is an OpenZeppelin-style payment splitter: it keeps a share count per token and pays each account `getAmountDue = totalReceived * shares / totalShares - released`. The flaw is that `totalReceived` is computed as `totalReleased + token.balanceOf(this)` — it reads the contract's **raw token balance**. Every legitimate fee that arrives through `sendFees`/`sendFeesWithRoyalties` adds exactly one share per token unit, so shares and balance move together and the ratio stays honest. But tokens transferred **straight to the contract** raise the balance (and therefore `totalReceived`) without minting any shares, so every existing share is suddenly worth more than the unit that bought it.

`sendFeesWithRoyalties(royaltiesTarget, token, amount)` has no access control and accepts **any** `royaltiesTarget`, which is credited `amount * royaltiesWeight / totalWeights` shares. The attacker flash-borrows USDC.e from Aave V3, donates `36 x totalShares(USDC.e)` directly to the FeeSplitter to inflate the pot, then repeats 18 times: deploy a fresh contract, name it the royalties target of a fee of `1.5 x` the original `totalShares`, and have it call `releaseTokensNoETH`. Because the fee is a large slice of the now-inflated balance, the fresh account claims several times what it paid in. 18 rounds pull the donated tokens back out **together with** the 11,871.45 USDC.e that belonged to the real shareholders. The Aave loan is repaid with its 0.05% premium and the attacker keeps 11,291.83 USDC.e.

Reproduction: one flash-loaned transaction drains the FeeSplitter from 11,917.26 USDC.e down to 45.82 USDC.e. A benign participant that pays a fee and claims without the direct donation only ever gets its diluted pro-rata back — strictly less than the fee — so the negative control *loses* 22,984.76 USDC.e, isolating the donation as the entire source of the gain.

## The call

```solidity
function getAmountDue(address _account, IERC20 _token) public view returns (uint256) {
    TokenRecords storage _tokenRecords = tokenRecords[address(_token)];
    uint256 _totalShares = _tokenRecords.totalShares;
    if (_totalShares == 0) return 0;

    uint256 totalReceived = _tokenRecords.totalReleased + _token.balanceOf(address(this)); // @> counts raw balance
    return
        (totalReceived * _tokenRecords.shares[_account]) /
        _totalShares -
        _tokenRecords.released[_account];
}
```

`totalReceived` is derived from `_token.balanceOf(address(this))`, so any USDC.e sent to the contract without going through a fee function is split among whatever shares already exist. Minting a big block of fresh shares right after a large donation lets the new account skim both the donation and everyone else's unclaimed balance.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant V as AaveV3
    participant F as FeeSplitter
    A->>V: flash loan USDC
    A->>F: donate 36x totalShares directly
    loop 18 rounds
        A->>F: sendFeesWithRoyalties fresh target
        F->>A: releaseTokensNoETH inflated payout
    end
    A->>V: repay loan plus premium
```

## Fix

**Pay each account its shares minus what it already released, not a cut of the token balance.** `sendFees` and `sendFeesWithRoyalties` mint one share for every token unit they receive, so the share count already says how much an account is owed. `getAmountDue` now returns `shares[account] - released[account]` (0 when nothing is left) and no longer reads `token.balanceOf(this)`. Only the body of this one view changes: no storage, interface or constructor change.

```diff
     function getAmountDue(address _account, IERC20 _token) public view returns (uint256) {
         TokenRecords storage _tokenRecords = tokenRecords[address(_token)];
-        uint256 _totalShares = _tokenRecords.totalShares;
-        if (_totalShares == 0) return 0;
+        // Every share is minted for one token unit paid in through sendFees or
+        // sendFeesWithRoyalties, so an account is owed its shares minus what it has
+        // already released. The contract's token balance is no longer an input:
+        // tokens transferred straight to the contract belong to no share.
+        uint256 accountShares = _tokenRecords.shares[_account];
+        uint256 accountReleased = _tokenRecords.released[_account];
 
-        uint256 totalReceived = _tokenRecords.totalReleased + _token.balanceOf(address(this));
-        return
-            (totalReceived * _tokenRecords.shares[_account]) /
-            _totalShares -
-            _tokenRecords.released[_account];
+        return accountShares > accountReleased ? accountShares - accountReleased : 0;
     }
```

**Why it stops the exploit.** The drain needs the direct transfer to raise what a share pays. On the original code, after 1,103,268.708504 USDC.e (36 x `totalShares`) is transferred in, a fresh royalties target that paid a 45,969.529521 USDC.e fee is paid 353,965.384660 USDC.e. On the patched code the same target is paid 22,984.764760 USDC.e: the shares its fee minted (`royaltiesWeight` 20 of `totalWeights` 40), the same amount it gets with no direct transfer at all. Each round now costs the attacker half a fee, so after round 1 the attack contract holds 32,984.764760 USDC.e, cannot pay the second fee, and USDC.e rejects the `transferFrom` with `ERC20: transfer amount exceeds balance`. The flash-loaned transaction reverts, the attacker gets nothing and the FeeSplitter keeps its 11,917.264973 USDC.e. Tokens that reach the contract outside the two fee functions, and the rounding dust of the per-shareholder split, stay in the contract and belong to no share; the patch adds no way to sweep them.

**Provenance.** The fix is derived by us; Nested shipped none. The FeeSplitter is not upgradeable, no fixed redeploy was found, and `getAmountDue` on the master branch of [NestedFi/nested-core-lego](https://github.com/NestedFi/nested-core-lego/blob/master/contracts/FeeSplitter.sol) is the same code as the deployed contract (only the pragma and the line wrapping differ). The Code4rena reports for Nested ([2021-11](https://code4rena.com/reports/2021-11-nested), [2022-02](https://code4rena.com/reports/2022-02-nested)) have no finding about the balance-based `totalReceived`. The incident was flagged by [@_sikk718](https://x.com/_sikk718/status/2136151801942712476). An earlier version of this section sketched a new `totalReceived` accumulator inside `TokenRecords`. That does not work on the deployed contract: a field added between `totalReleased` and `shares` moves the two mappings to other storage slots, and wherever it is added it starts at 0 for every token, so no existing shareholder could claim without a migration. `shares` is already incremented by exactly the token units received (rounded down per shareholder), so `shares - released` gives the same payout with no new state. At the fork block `totalReleased + balance` is 24,507 units (0.024507 USDC.e) of rounding dust above `totalShares(USDC.e)`, so an account that already claimed under the old formula can have `released` a few units above `shares`; the patched view returns 0 for it instead of underflowing.

**Verified with Foundry.** The patched source ([patch/src/contracts/FeeSplitter.sol](patch/src/contracts/FeeSplitter.sol)) is compiled with the on-chain contract's exact settings (solc 0.8.11; the original source reproduces the deployed bytecode, so the patched runtime differs only by the fix, with the `weth` immutable carried over) and etched over the FeeSplitter at the fork block ([patch/runtime/](patch/runtime/0x449d088c9f184af598fe72d26742a58a11c5200f.hex)). `vm.etch` replaces only the code, so the contract's storage is preserved. [test/NestedFinance_patch.sol](test/NestedFinance_patch.sol) runs the Playground exploit ([test/2026-12-NestedFinance.sol](test/2026-12-NestedFinance.sol)) against both versions:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-NestedFinance_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsFeeSplitter` (control, original code) | PASS: FeeSplitter 11,917.264973 → 45.815617 USDC.e; attacker gains 11,291.830236 USDC.e |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `ERC20: transfer amount exceeds balance`; attacker gains 0; FeeSplitter balance, `totalShares` and `totalReleased` unchanged |
| `test_patched_directTransferDoesNotInflatePayout` (root cause, no flash loan) | PASS: after the 36 x `totalShares` transfer the original pays the fresh target 353,965.384660 USDC.e for a 45,969.529521 fee; the patched code pays 22,984.764760, the same as with no transfer |
| `test_patched_feesAndRoyaltiesStillWork` (functionality) | PASS: a 2,000 USDC.e fee with royalties and a 1,000 USDC.e fee without split by weight as before; the royalties target releases 1,000 USDC.e once, a second release reverts with `FS: NO_PAYMENT_DUE`, and a later 500 USDC.e fee makes 250 more claimable |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" jumps to the `return` in `getAmountDue` where the fresh target is found to be owed only its 22,984.764760 USDC.e of shares.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-NestedFinance_exp -vv
```

`testExploit` reproduces the attack tx: it asserts the FeeSplitter loses exactly 11,871.449356 USDC.e and the attacker nets exactly 11,291.830236 USDC.e. `testControl_NoDonationNoProfit` runs the same fee-and-claim path **without** the direct donation and asserts it loses money, isolating the donation-inflated payout as the sole source of profit.
