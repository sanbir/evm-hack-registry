# RootNFTStaking — withdraw() hands back the staked NFT before it writes rewardDebt, so the receiver re-enters and is paid the reward again

> **Vulnerability classes:** vuln/reentrancy/erc1155-receiver · vuln/defi/reward-inflation · vuln/logic/checks-effects-interactions
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks BNB Chain at block 139,373,438 and `[PASS] testExploit` plus `[PASS] testControl_NoReentryNoProfit`.

---

## Key info

| | |
|---|---|
| **Loss** | **7.355330833971725325 WBNB** (~3.3K USD) — the whole WBNB balance of RootNFTStaking, the rewards owed to the real NFT stakers. The attacker keeps **7.010287804820469797 WBNB** of it after the SHARFT round-trip cost; the seedless Playground nets the same 7.010287 WBNB. |
| **Vulnerable contract** | RootNFTStaking [`0x9B64414532837CE2A72c19e4F7DfDaB8d234BEC2`](https://bscscan.com/address/0x9b64414532837ce2a72c19e4f7dfdab8d234bec2#code) |
| **Victim** | Stakers of the ROOT ERC-1155 NFTs [`0x7Ac8bF2a85F3f6a108c99C783c2229Abd75cC9cf`](https://bscscan.com/address/0x7ac8bf2a85f3f6a108c99c783c2229abd75cc9cf) — the WBNB reward pool owed to them |
| **Attack tx** | [`0x7c4aba9e3cb08aa6e82da79d990490bdd2be2213360dee5c40be558160e7f522`](https://bscscan.com/tx/0x7c4aba9e3cb08aa6e82da79d990490bdd2be2213360dee5c40be558160e7f522) |
| **Chain / block / date** | BNB Chain / fork block **139,373,438** (one block before the attack tx) / 2026-12-14 |

## TL;DR

RootNFTStaking pays WBNB to stakers of ERC-1155 NFTs. Two things in it combine.

1. **`updatePool()` counts every WBNB that lands in the contract as fresh reward.** It does `totalReward += rewardToken.balanceOf(this) - lastRewardBalance` and folds the pool's share of that into `accRewardPerShare`. Anyone can raise `accRewardPerShare` just by sending WBNB to the contract — no honest staking required.

2. **`withdraw()` writes `rewardDebt` too late.** It pays `pending = amountStaked * accRewardPerShare / 1e12 - rewardDebt`, decrements `amountStaked`, calls `nftToken.safeTransferFrom(this, msg.sender, ...)`, and only *after* that external call writes `user.rewardDebt`. The ERC-1155 transfer invokes the receiver's `onERC1155Received`, so the receiver can call `withdraw()` again while `rewardDebt` still holds its stale pre-withdraw value and is paid the inflated reward a second time — with one fewer NFT each level of re-entry.

The attacker forges 40 NFTs out of SHARFT (flash-swapped from the SHARFT/WBNB pair), stakes them, sends ~250 WBNB into the staking contract to inflate `accRewardPerShare`, and calls `withdraw(pool, 1)`. The re-entered withdraws repeat the inflated payment with 39, 38, … NFTs until the contract's WBNB is gone — the 250 WBNB sent in plus the 7.355 WBNB that was already owed to the real stakers. The NFTs go back to SHARFT and both loans are repaid. The WBNB working capital is a PancakeSwap V3 flash loan; no market price is read — the value inflated is the contract's own reward-per-share.

Reproduction: one flash-loaned round trip drains the staking contract to **0 WBNB** and the attacker keeps **7.010287 WBNB**. The negative-control test runs the identical entry (forge, stake, donate, withdraw) with the re-entrancy disabled: one honest withdraw returns only the attacker's pro-rata share, the round trip *loses* 237 WBNB, and the staking contract keeps 244 WBNB — so the `withdraw()` re-entrancy is the entire source of the gain.

## The call

```solidity
function withdraw(uint256 _poolId, uint256 _amount) public {
    PoolInfo storage pool = poolInfo[_poolId];
    UserInfo storage user = userInfo[_poolId][msg.sender];
    require(user.amountStaked >= _amount, "Amount more than staked");
    updatePool(_poolId);
    uint256 pending = user.amountStaked.mul(pool.accRewardPerShare).div(1e12).sub(user.rewardDebt);
    if (pending > 0) {
        safeRewardTransfer(msg.sender, pending);
    }
    if (_amount > 0) {
        user.amountStaked = user.amountStaked.sub(_amount);
        nftToken.safeTransferFrom(address(this), address(msg.sender), pool.artId, _amount, ""); // @> re-enters here
    }
    user.rewardDebt = user.amountStaked.mul(pool.accRewardPerShare).div(1e12);                  // @> written AFTER the callback
    emit Withdraw(msg.sender, _poolId, _amount);
}
```

While control is inside `onERC1155Received`, `user.rewardDebt` is still the value from the last `deposit` (based on the full 40 NFTs), but `user.amountStaked` has already dropped to 39. The re-entrant `withdraw(1)` computes `pending = 39 * accRewardPerShare / 1e12 - rewardDebt`, which is still large because `accRewardPerShare` was pumped by the donation — so it is paid again. Each deeper level pays `k * accRewardPerShare / 1e12 - rewardDebt` for `k = 39, 38, …`, draining the contract.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant F as FlashPool
    participant S as SHARFT
    participant R as RootNFTStaking
    participant N as NFT
    A->>F: flash loan WBNB
    A->>S: forge 40 NFTs
    A->>R: deposit 40 NFTs
    A->>R: send WBNB to inflate reward
    A->>R: withdraw 1
    loop re-entry per NFT
        R->>N: safeTransferFrom
        N->>A: onERC1155Received
        A->>R: withdraw 1 again
    end
    R->>A: pay inflated reward until empty
    A->>F: repay flash loan
```

## Fix

**Follow checks-effects-interactions: write `rewardDebt` before handing the NFT back.** The only state that lets the re-entrant `withdraw()` see a positive `pending` is a `rewardDebt` that still reflects the pre-withdraw stake. Move the `user.rewardDebt` write ahead of the `safeTransferFrom`, so by the time the ERC-1155 receiver callback fires, `rewardDebt` already equals `amountStaked * accRewardPerShare / 1e12` for the *reduced* stake. A re-entrant `withdraw()` then computes `pending = 0` and pays nothing. No new storage, modifier or interface is needed — just ordering.

```diff
     if (_amount > 0) {
         user.amountStaked = user.amountStaked.sub(_amount);
-        nftToken.safeTransferFrom(address(this), address(msg.sender), pool.artId, _amount, "");
     }
     user.rewardDebt = user.amountStaked.mul(pool.accRewardPerShare).div(1e12);
+    if (_amount > 0) {
+        // Interaction LAST: rewardDebt already reflects the reduced stake, so the
+        // ERC-1155 receiver callback cannot re-enter withdraw() to a positive pending.
+        nftToken.safeTransferFrom(address(this), address(msg.sender), pool.artId, _amount, "");
+    }
     emit Withdraw(msg.sender, _poolId, _amount);
```

**Why it stops the exploit.** The drain needs each re-entrant `withdraw(1)` to still see `rewardDebt` from the original deposit. With the write moved before the transfer, the first `withdraw(1)` sets `rewardDebt = 39 * accRewardPerShare / 1e12` before calling the NFT. When `onERC1155Received` re-enters, `pending = 39 * accRewardPerShare / 1e12 - 39 * accRewardPerShare / 1e12 = 0`, so nothing is paid and the loop collapses to a single honest claim — exactly the negative-control outcome, where the attacker loses the donated WBNB instead of draining the contract. A belt-and-braces alternative is a `nonReentrant` guard on `deposit`/`withdraw`; the reorder is the smaller change and also fixes the sibling ordering in `deposit`.

> **Provenance.** The incident was flagged by [@_sikk718](https://x.com/_sikk718/status/2133222287130415203). RootNFTStaking's source is verified on BscScan; no fixed redeploy was found, so the Solidity above is the recommended patch, not something the project is known to have shipped. The separate reward-inflation issue — `updatePool()` crediting any WBNB sent to the contract as reward — is the enabler that makes the stolen reward large; a complete fix would also stop counting unsolicited transfers as reward (e.g. track an internal `rewardReserve` credited only by the funder).

**Verified with Foundry.** The patched source
([patch/src/RootNFTStaking.sol](patch/src/RootNFTStaking.sol)) is compiled into `RootNFTStaking`
with the on-chain contract's exact compiler settings (solc 0.5.17, optimizer off — the original
source reproduces the deployed bytecode). It is etched over the live staking contract at the fork
block ([patch/runtime/](patch/runtime/0x9b64414532837ce2a72c19e4f7dfdab8d234bec2.hex)).
[test/RootNFTStaking_patch.sol](test/RootNFTStaking_patch.sol) runs the Playground exploit
([test/2026-12-RootNFTStaking.sol](test/2026-12-RootNFTStaking.sol)) against both versions:

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsStaking` (control, original code) | PASS: attacker gains 7.010287804820469797 WBNB; staking WBNB 7.355330833971725325 → 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: the re-entrancy is closed, the flash loan cannot be repaid, the attack reverts; attacker gets nothing; staking WBNB unchanged at 7.355330833971725325 |
| `test_patched_honestStakingStillWorks` (staking still works) | PASS: an honest staker forges, stakes and withdraws; it is paid only its pro-rata share of a 20 WBNB reward (net −19.25 WBNB, no free money), the NFTs come back, and the contract keeps the other stakers' WBNB |

In the EVM Playground, the **Vulnerable | Patched** switch replays the same attack against the
fixed contract; "Go to the fix" jumps to the `rewardDebt` write in `withdraw()` that now runs
before the NFT is handed back, so the re-entrant claim is paid nothing and the drain collapses to a
single honest claim.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-RootNFTStaking_exp -vv
```

`testExploit` asserts the staking contract is drained to 0 WBNB and the attacker nets positive WBNB (measured 7.010287804820469797). `testControl_NoReentryNoProfit` runs the same forge/stake/donate/withdraw entry with the re-entrancy disabled and asserts it loses money while the staking contract keeps its balance, isolating the `withdraw()` re-entrancy as the sole source of profit.
