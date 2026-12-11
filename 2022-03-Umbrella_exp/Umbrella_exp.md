# Umbrella Network RewardPool Exploit — Integer Underflow in `withdraw`

> **Vulnerability classes:** vuln/arithmetic/underflow

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [StakingRewards](sources/StakingRewards_B3FB1D).

---

## Key info

| | |
|---|---|
| **Loss** | ~$700K (UniLP tokens drained from the Umbrella reward/staking pool) |
| **Vulnerable contract** | `StakingRewards` — [`0xB3FB1D01B07A706736Ca175f827e4F56021b85dE`](https://etherscan.io/address/0xB3FB1D01B07A706736Ca175f827e4F56021b85dE) |
| **Attacker** | `0x1751e3e1aaf1a3e7b973c889b7531f43fc59f7d0` (contract `0x89767960…`) |
| **Attack tx** | `0x33479bcfbc792aa0f8103ab0d7a3784788b5b0e1467c81ffbed1b7682660b4fa` |
| **Chain / block / date** | Ethereum mainnet / 14,421,983 / Mar 2022 |
| **Bug class** | Integer underflow — `_withdraw` computes `_totalSupply - amount` and `_balances[user] - amount` without SafeMath (pre-0.8 / using unchecked math), so withdrawing more than your stake **underflows** to a huge number and the contract sends you the LP tokens. |

---

## TL;DR

The vulnerable code (quoted in the PoC):

```solidity
function _withdraw(uint256 amount, address user, address recipient) internal nonReentrant updateReward(user) {
    require(amount != 0, "Cannot withdraw 0");
    // not using safe math ...
    _totalSupply = _totalSupply - amount;          // ⚠️ underflows if amount > _totalSupply
    _balances[user] = _balances[user] - amount;    // ⚠️ underflows
    IERC20(stakingToken).safeTransfer(recipient, amount);
    ...
}
```

There is **no check that the caller has actually staked `amount`**. The attacker, who staked nothing,
calls `StakingRewards.withdraw(8_792_873_290_680_252_648_282)` (8,792 LP). On a pre-0.8 contract
`0 - amount` wraps to `type(uint256).max - amount + 1`, so the arithmetic "succeeds", and
`safeTransfer(recipient, amount)` hands the attacker 8,792 UniLP tokens straight out of the staking
pool's balance.

`After exploiting, Attacker UniLP Balance: 8792873290680252648282` — the full drain.

---

## Root cause

A **missing-balance-check + unchecked subtraction** (integer underflow) on a withdrawal path. Canonical
`StakingRewards` (Synthetix) checks `require(amount > 0)` and implicitly relies on
`_balances[msg.sender] >= amount` via SafeMath's revert. This fork dropped both the SafeMath and the
balance check, so a withdraw of any `amount` from an un-staked account underflows the accounting and
pays out real stakingToken.

---

## Preconditions

- None beyond the ability to call `withdraw(amount)` with `amount` exceeding your stake. The contract
   must be compiled pre-0.8 (or use unchecked math) so the underflow does not revert.

---

## Diagrams

```mermaid
flowchart TD
    A(["attacker (stake=0): withdraw(8_792 LP)"]) --> C["require(amount!=0) ✓"]
    C --> U1["_totalSupply = 0 - 8_792 → underflows to huge"]
    U1 --> U2["_balances[attacker] = 0 - 8_792 → underflows to huge"]
    U2 --> T["stakingToken.safeTransfer(attacker, 8_792)"]
    T --> OUT(["+8,792 UniLP drained"])

    style U1 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style T fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style OUT fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Check `_balances[msg.sender] >= amount`** before subtracting (or use Solidity 0.8+ checked math).
2. **Use OZ SafeMath / `SafeERC20`** consistently; never hand-roll subtraction on balances.
3. **Invariant test:** withdraw must revert if `amount > stake`.
4. **Cap withdrawal to the user's actual staked balance.**

---

## Fix

**Require the caller's stake to cover the withdrawal.** `_withdraw()` reads `_balances[user]`
and requires it to be at least `amount` (`"withdraw amount to high"`) before any subtraction.
After that check neither subtraction can underflow. Nothing else changes: no storage layout
change, no interface change. This is the check Umbrella shipped in its redeployed Polar 2.0
`StakingRewards` ([`0xa67cbdad…`](https://etherscan.io/address/0xa67cbdad80c34e50f5de96730f658910f52b2f8c#code)).

```diff
     function _withdraw(uint256 amount, address user, address recipient) internal nonReentrant updateReward(user) {
         require(amount != 0, "Cannot withdraw 0");
 
+        uint256 userBalance = _balances[user];
+        require(userBalance >= amount, "withdraw amount to high");
+
         // not using safe math, because there is no way to overflow if stake tokens not overflow
         _totalSupply = _totalSupply - amount;
-        _balances[user] = _balances[user] - amount;
+        // not useing safe math because of check "withdraw amount to high"
+        _balances[user] = userBalance - amount;
+
         // not using safe transfer, because we working with trusted tokens
         require(stakingToken.transfer(recipient, amount), "token transfer failed");
```

**Why it stops the exploit.** The attack is a single `withdraw(8,792.87 UniLP)` from an
address that staked nothing. With the fix, `_withdraw()` sees `userBalance == 0 < amount` and
reverts with `"withdraw amount to high"`. This happens before the subtractions that used to
underflow and before the transfer. The attacker receives 0 UniLP, the pool keeps all
8,792.873290680252648282 UniLP, and `totalSupply()` is unchanged.

**Provenance.** After the hack Umbrella had the Polar 2.0 staking contract re-audited by CertiK
([audit report](https://github.com/umbrella-network/audits/tree/main/Audit%20Reports/Staking/Polar%20v2),
Apr 18 2022). It then redeployed `StakingRewards` from the same deployer at block 14,615,575.
The redeploy's verified source adds exactly this check to `_withdraw()`, and the patch uses that
hunk verbatim. The redeploy's other changes (`rescueToken()` removed, `totalSupply()` made
`external`, extra comments) are unrelated to this bug and are left out. The original contract
was compiled with solc 0.7.5, so the patch keeps unchecked arithmetic and relies on the new
balance check. It does not switch to SafeMath. `_totalSupply` cannot underflow either, because
it is the sum of all `_balances`.

**Verified with Foundry.** The patched source ([patch/src/contracts/staking/StakingRewards.sol](patch/src/contracts/staking/StakingRewards.sol))
is compiled with the on-chain contract's exact compiler settings, immutables carried over, and
etched over the live `StakingRewards` at the fork block
([patch/runtime/](patch/runtime/0xb3fb1d01b07a706736ca175f827e4f56021b85de.hex)).
[test/Umbrella_patch.sol](test/Umbrella_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2022-03-Umbrella_exp --match-path test/Umbrella_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_unstakedWithdrawDrainsPool` (control, original code) | PASS: attacker 0 → 8,792.873290680252648282 UniLP, pool 8,792.87 → 0, attacker's recorded stake underflows |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `withdraw amount to high`; attacker 0 UniLP, pool keeps 8,792.873290680252648282 UniLP, `totalSupply()` unchanged |
| `test_patched_stakerCanWithdrawOwnStakeOnly` (staking still works) | PASS: a user stakes 100 LP, withdraws 40 then 60, gets all 100 back; withdrawing 1 wei more than the stake reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `_withdraw()`. "Go to the fix" jumps to the new balance check,
where the attacker's withdrawal reverts.

---

## How to reproduce

```bash
_shared/run_poc.sh 2022-03-Umbrella_exp --mt testExploit -vvvvv
```

- RPC: mainnet archive (block 14,421,983). Infura mainnet in `foundry.toml`.
- Result: `[PASS]` — `After exploiting, Attacker UniLP Balance: 8792873290680252648282`.

---

*Reference: Umbrella Network RewardPool integer-underflow withdraw, Mar 2022 (~$700K).*
