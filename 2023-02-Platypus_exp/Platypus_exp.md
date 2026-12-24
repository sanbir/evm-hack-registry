# Platypus Finance Exploit — `emergencyWithdraw()` Checks Solvency Before the Collateral Leaves

> **Vulnerability classes:** vuln/logic/incorrect-order-of-operations · vuln/logic/wrong-order

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Vulnerable source: `MasterPlatypusV4` at
> [`0xc007f27b…6ec7`](https://snowtrace.io/address/0xc007f27b757a782c833c568f5851ae1dfe0e6ec7#code), shown against
> its fix in [patch/fix.diff](patch/fix.diff). The lending side is
> [PlatypusTreasure](sources/PlatypusTreasure_bcd679/contracts_lending_PlatypusTreasure.sol), and the stableswap is
> [Pool](sources/Pool_359e51).

---

## Key info

| | |
|---|---|
| **Loss** | ~$8.5M — the attacker borrowed **41,794,533 USP** against 44M USDC of LP collateral, took the collateral back while the debt stayed open, and swapped part of the USP into the stableswap pool's other reserves (USDC/USDC.e/USDT/USDT.e/BUSD/DAI.e). Final attacker balances: **USP 33,044,533**, plus **2,403,762 USDC**, **1,946,900 USDC.e**, **1,552,550 USDT**, **1,217,581 USDT.e**, **687,369 BUSD**, **691,984 DAI.e** ([output.txt tail](output.txt)). |
| **Vulnerable contract** | `MasterPlatypusV4` impl — [`0xc007f27b757a782c833c568f5851ae1dfe0e6ec7`](https://snowtrace.io/address/0xc007f27b757a782c833c568f5851ae1dfe0e6ec7#code) (proxy `0xfF6934aAC9C94E1C39358D4fDCF70aeca77D0AB0`), function `emergencyWithdraw()` |
| **Lending contract** | `PlatypusTreasure` impl — [`0xbcd6796177aB8071F6a9ba2C3e2E0301Ee91BEf5`](https://snowtrace.io/address/0xbcd6796177aB8071F6a9ba2C3e2E0301Ee91BEf5#code) (proxy `0x061da45081ACE6ce1622b9787b68aa7033621438`). It worked as designed |
| **Victim pool / vault** | Platypus main stableswap `Pool` `0x66357dCaCe80431aee0A7507e2E361B7e2402370` (drained of multi-asset liquidity) + `PlatypusTreasure` (left with unbacked USP debt) |
| **Attacker EOA / contract** | Attack contract `ContractTest` `0x7FA9385bE102ac3EAc297483Dd6233D62b3e1496` (live EOA `0x3534…` per PeckShield) |
| **Attack tx** | [`0x1266a937c2ccd970e5d7929021eed3ec593a95c68a99b4920c2efa226679b430`](https://snowtrace.io/tx/0x1266a937c2ccd970e5d7929021eed3ec593a95c68a99b4920c2efa226679b430) |
| **Chain / block / date** | Avalanche / fork block **26,343,613** / Feb 16, 2023 |
| **Compiler** | PlatypusTreasure **Solidity v0.8.15**, optimizer **enabled (1)**, **200 runs** (per [_meta.json](sources/PlatypusTreasure_bcd679/_meta.json)); PoC compiles with Solc 0.8.34, `evm_version = cancun` |
| **Bug class** | Check in the wrong order — `emergencyWithdraw()` asks whether the borrower is solvent while the collateral is still there, then hands the collateral back |

---

## TL;DR

Platypus let a borrower take back all of their collateral while the loan was still open. `emergencyWithdraw()` did check that the borrower was solvent, but it checked **before** the collateral left, so the answer was always about a position that was about to stop existing.

Platypus is a stableswap on Avalanche. Depositors receive LP tokens and can stake them in `MasterPlatypus`. A second contract, `PlatypusTreasure`, lends the stablecoin **USP** against those staked LP tokens. The LP tokens never move to Treasure. Treasure asks `MasterPlatypus` how much the user has staked, each time it needs to know.

The attacker:

1. **Flash-borrowed 44,000,000 USDC** from Aave ([output.txt:1619](output.txt)), deposited it into the Platypus pool ([output.txt:1649](output.txt)) and staked the 44,000,100 LP tokens ([output.txt:1912](output.txt)).
2. **Borrowed the maximum, 41,794,533 USP** ([output.txt:1996](output.txt)). This was a normal loan: collateral fairly valued at $43.99M, with a 95% limit.
3. **Called `emergencyWithdraw(4)`** ([output.txt:2064](output.txt)). The function asked Treasure `isSolvent?` ([output.txt:2066](output.txt)). All the LP tokens were still staked, so the answer was yes. Only then did it send them back ([output.txt:2092](output.txt)) and set the stake to zero.
4. **Redeemed the LP tokens for ~44,000,000 USDC** ([output.txt:2121](output.txt)), enough to repay Aave. The 41.79M USP debt now had no collateral at all.
5. **Swapped 8.75M of the USP** for USDC, USDC.e, USDT, USDT.e, BUSD and DAI.e in the Platypus pool, taking ~$8.5M of other people's deposits and breaking USP's peg. The other 33.04M USP stayed with the attacker.

Net result: **~$8.5M** in stablecoins, for a flash-loan fee of 22,000 USDC.

## Background — what Platypus does

`Platypus` is an Avalanche **single-sided stableswap**. Liquidity providers deposit a single stablecoin
(USDC, USDT, BUSD, DAI, …) into the main `Pool` and receive a protocol LP-asset token (e.g. `LPUSDC`,
`0xAEf735B1E7EcfAf8209ea46610585817Dc0a2E16`). LPs can additionally stake their LP tokens in
`MasterPlatypus` (`0xfF6934aAC9C94E1C39358D4fDCF70aeca77D0AB0`, pid 4 for USDC) to farm PTP rewards.

On top of the AMM sits `PlatypusTreasure` — a **CDP lending market**. A user who has staked LP tokens in
`MasterPlatypus` can borrow the Platypus-native stablecoin **USP** (`0xdaCDe03d7Ab4D81fEDdc3a20fAA89aBAc9072CE2`)
against that LP position. The collateral is *not* held by Treasure; Treasure reads it live from
`MasterPlatypus.getUserInfo(pid, user).amount`
([:1094-1101](sources/PlatypusTreasure_bcd679/contracts_lending_PlatypusTreasure.sol#L1094-L1101)).

This splits one responsibility over two contracts. **Treasure knows the debt; MasterPlatypus controls the
collateral.** Treasure cannot stop a withdrawal, so every function in MasterPlatypus that releases LP tokens
has to ask Treasure whether the borrower can afford it. Two functions do: `withdraw()` and
`emergencyWithdraw()`.

On-chain parameters at the fork block (read from the trace):

| Parameter | Value | Source |
|---|---|---|
| `positionView.borrowLimitUSP` | 41,794,533,641,783,253,909,672,000 wei (41,794,533 USP) | [output.txt:1994-1995](output.txt) |
| `positionView.liquidateLimitUSP` | 42,894,389 USP | [output.txt:1994-1995](output.txt) |
| `positionView.collateralUSD` | 43,994,245 USP-equiv | [output.txt:1994-1995](output.txt) |
| `positionView.collateralAmount` (LP) | 44,000,100,592,104 (44,000,100 LP-USDC) | [output.txt:1994-1995](output.txt) |
| USDC oracle price (`getAssetPrice`) | 99,986,923 (8 dp → $0.99986923) | [output.txt:1937](output.txt) |
| `LPUSDC.totalSupply` | 48,056,475,516,420 (48.06M LP) | [output.txt:1940](output.txt) |
| `LPUSDC.liability` | `0x2bb4fe9a931d` = 48,056,365,650,717 (48.06M USDC), so one LP token is worth 0.999998 USDC | [output.txt:1944](output.txt) |
| Aave v3 flash loan (USDC) | 44,000,000 USDC, premium 22,000 USDC (0.05%) | [output.txt:1619](output.txt) |
| MasterPlatypus pid used | 4 (USDC LP) | [output.txt:1912](output.txt) |

The numbers `borrowLimitUSP (41.79M) ≈ collateralUSD (43.99M) × collateralFactor` confirm the
collateralFactor for LPUSDC ≈ 95%. The valuation was fair: the attacker redeemed the same LP tokens for
~44.0M USDC a moment later.

---

## The vulnerable code

### 1. `emergencyWithdraw()` checks first and removes the collateral second (the root cause)

```solidity
/// @notice Withdraw without caring about rewards. EMERGENCY ONLY.
function emergencyWithdraw(uint256 _pid) public nonReentrant {
    PoolInfo storage pool = poolInfo[_pid];
    UserInfo storage user = userInfo[_pid][msg.sender];

    if (address(platypusTreasure) != address(0x00)) {
        (bool isSolvent, ) = platypusTreasure.isSolvent(msg.sender, address(poolInfo[_pid].lpToken), true);
        require(isSolvent, 'remaining amount exceeds collateral factor');   // ← nothing has been removed yet
    }

    // reset rewarder before we update lpSupply and sumOfFactors
    ...
    // SafeERC20 is not needed as Asset will revert if transfer fails
    pool.lpToken.transfer(address(msg.sender), user.amount);                // ← now the collateral leaves

    // update non-dialuting factor
    pool.sumOfFactors -= user.factor;

    user.amount = 0;                                                        // ← now Treasure would see 0
    user.factor = 0;
    user.rewardDebt = 0;

    emit EmergencyWithdraw(msg.sender, _pid, user.amount);
}
```
(`MasterPlatypusV4.sol:578-604` at [`0xc007f27b…6ec7`](https://snowtrace.io/address/0xc007f27b757a782c833c568f5851ae1dfe0e6ec7#code))

The error message says what the check was meant to test: "**remaining** amount exceeds collateral factor".
At this point the remaining amount is still the full amount.

### 2. `withdraw()` does the same check in the right order

```solidity
function withdraw(uint256 _pid, uint256 _amount) external override nonReentrant whenNotPaused
    returns (uint256 reward, uint256[] memory additionalRewards)
{
    (reward, additionalRewards) = _withdrawFor(_pid, msg.sender, msg.sender, _amount);   // ← remove first

    if (address(platypusTreasure) != address(0x00)) {
        (bool isSolvent, ) = platypusTreasure.isSolvent(msg.sender, address(poolInfo[_pid].lpToken), true);
        require(isSolvent, 'remaining amount exceeds collateral factor');                // ← then check
    }
}
```
([MasterPlatypusV4.sol:548-561](patch/src/contracts/MasterPlatypusV4.sol#L548-L561))

The two functions sit 17 lines apart with an identical check. Only its position differs. The same attack
through `withdraw()` would have reverted.

### 3. `isSolvent` answers correctly for the moment it is asked

```solidity
function _isSolvent(address _user, ERC20 _token, bool _open)
    internal view returns (bool solvent, uint256 debtAmount)
{
    uint256 debtShare = userPositions[_token][_user].debtShare;
    if (debtShare == 0) return (true, 0);

    debtAmount = (debtShare * (totalDebtAmount + _interestSinceLastAccrue())) / totalDebtShare;
    solvent = debtAmount <= (_open ? _borrowLimitUSP(_user, _token) : _liquidateLimitUSP(_user, _token));
}
```
([contracts_lending_PlatypusTreasure.sol:1073-1086](sources/PlatypusTreasure_bcd679/contracts_lending_PlatypusTreasure.sol#L1073-L1086))

`_borrowLimitUSP` depends on `_getCollateralAmount`, which reads the stake live:

```solidity
function _getCollateralAmount(ERC20 _token, address _user) internal view returns (uint256) {
    CollateralSetting storage setting = collateralSettings[_token];
    if (setting.isLp) {
        return setting.masterPlatypus.getUserInfo(setting.pid, _user).amount;   // ← still 44,000,100 LP
    } else {
        return userPositions[_token][_user].collateralAmount;
    }
}
```
([contracts_lending_PlatypusTreasure.sol:1094-1101](sources/PlatypusTreasure_bcd679/contracts_lending_PlatypusTreasure.sol#L1094-L1101))

In the trace, `getUserInfo` returns `0x2804925da9e8` = 44,000,100,592,104, the full stake, inside the
`isSolvent` call ([output.txt:2068-2070](output.txt)). The debt equals the borrow limit, so the position is
exactly at the limit and `isSolvent` returns true. A moment later the stake is zero.

---

## Root cause — why it was possible

**A check placed before the change it is supposed to judge.** A solvency check has to run on the state that
will exist *after* the action. `emergencyWithdraw()` ran it on the state before, where it could never fail
for a borrower within their limit. The check looked like protection and gave none.

What made the mistake easy to make and hard to see:

1. **The debt and the collateral live in different contracts.** Reading Treasure alone, collateral appears to
   be enforced. Reading `emergencyWithdraw()` alone, a solvency check is there. The bug shows only when you
   ask what Treasure will read at the exact moment of the call.
2. **"Checks first" is usually good advice.** Checks-Effects-Interactions tells you to validate inputs before
   changing state. A check on the *result* is different: it belongs after the change.
3. **Emergency functions get less attention.** They are written to be short and to skip the normal steps.
   This one follows the common MasterChef pattern, where staked tokens back no debt, with a solvency check
   added at the top.

**What was not the cause.** Treasure prices an LP token as `price × liability / totalSupply`. That formula
ignores withdrawal losses, but it made no difference: the ratio was 0.999998
([output.txt:1940-1944](output.txt)). Using the pool's `cash` instead
([output.txt:1822](output.txt)) would have given 0.9995, and a borrow
limit only about 0.05% lower.

The [Omniscia post-mortem](https://medium.com/@omniscia.io/platypus-finance-incident-post-mortem-7b71a0a47a5e)
and [Immunefi's analysis](https://immunefi.com/blog/industry-trends/platypus-finance-hack-analysis/) name the
same cause, and it is what Platypus changed in its redeployed contract.

---

## Preconditions

- `emergencyWithdraw()` is callable by a user who has an open USP loan, and its solvency check runs first.
- A `MasterPlatypus` pid whose LP token is whitelisted as Treasure collateral (USDC LP, pid 4 ✓).
- `marketSetting.borrowPaused == false` (verified — the borrow succeeded at [output.txt:1996](output.txt)).
- Working capital to mint a large LP position. The attacker used **44,000,000 USDC** flash-borrowed from
  **Aave v3** (`flashLoanSimple`, premium 0.05% = 22,000 USDC, [output.txt:1619](output.txt)), repaid
  intra-transaction from the recovered collateral. Hence **flash-loanable** — no upfront capital required.
- The pool had enough non-USDC reserves (USDC.e, USDT, USDT.e, BUSD, DAI.e) to absorb the USP dump — it did.

---

## Attack walkthrough (with on-chain numbers from the trace)

All amounts are raw wei from the trace; human approximations follow the `[N.NeX]` shown by Foundry.

| # | Step | Amount (raw wei) | ~Human | Pool / Treasure state | Source |
|---|------|------------------:|-------:|-----------------------|--------|
| 0 | **Aave flash loan** — `flashLoanSimple(USDC, 44,000,000e6)` | 44,000,000,000,000 | 44,000,000 USDC | Attacker has 44M USDC to deploy | [output.txt:1619](output.txt) |
| 1 | **`Pool.deposit(USDC, 44M)`** → mints LP-USDC | receives 44,000,100,592,104 LP | 44,000,100 LP | Pool +44M USDC; attacker holds 44.0M LPUSDC | [output.txt:1649](output.txt) |
| 2 | **`MasterPlatypus.deposit(4, LP)`** — stake LP as Treasure collateral | 44,000,100,592,104 | 44,000,100 LP | MasterPlatypus holds LP; Treasure sees 44.0M collateral | [output.txt:1912](output.txt) |
| 3 | **`Treasure.positionView`** → `borrowLimitUSP` | 41,794,533,641,783,253,909,672,000 | 41,794,533 USP | Collateral valued at 43.99M USP; CF ≈ 95% | [output.txt:1994-1995](output.txt) |
| 4 | **`Treasure.borrow(LPUSDC, 41.79M USP)`** — mint USP against the LP | 41,794,533,641,783,253,909,672,000 | 41,794,533 USP | Treasure owes attacker 41.79M USP; debt recorded | [output.txt:1996](output.txt) |
| 5a | **`MasterPlatypus.emergencyWithdraw(4)`** — asks `Treasure.isSolvent` | stake still 44,000,100,592,104 | 44,000,100 LP | Returns **true**: debt equals the borrow limit | [output.txt:2064-2066](output.txt) |
| 5b | …then sends the LP back and zeroes `user.amount` | 44,000,100,592,104 LP back | 44,000,100 LP | Treasure would now read **0** collateral; debt 41.79M USP left unbacked ⚠️ | [output.txt:2092](output.txt) |
| 6 | **`Pool.withdraw(USDC, 44,000,100 LP)`** — redeem LP back to USDC | 44,000,100,592,104 LP → USDC | ≈44,000,000 USDC | Attacker recovers its full collateral | [output.txt:2121](output.txt) |
| 7 | **`swapUSPToOtherToken`** — dump 8.75M of the borrowed USP through the pool: | | | USP depegs; honest reserves drained | PoC L128-136 |
| 7a | `swap(USP→USDC, 2.5M USP)` | out 2,425,762,268,061 | 2,425,762 USDC | | [output.txt:2344](output.txt) |
| 7b | `swap(USP→USDC.e, 2.0M USP)` | out 1,946,900,836,223 | 1,946,900 USDC.e | | [output.txt:2467](output.txt) |
| 7c | `swap(USP→USDT, 1.6M USP)` | out 1,552,550,943,906 | 1,552,550 USDT | | [output.txt:2586](output.txt) |
| 7d | `swap(USP→USDT.e, 1.25M USP)` | out 1,217,581,624,092 | 1,217,581 USDT.e | | [output.txt:2709](output.txt) |
| 7e | `swap(USP→BUSD, 0.7M USP)` | out 687,369,440,244,482,886,082,500 | 687,369 BUSD | | [output.txt:2828](output.txt) |
| 7f | `swap(USP→DAI.e, 0.7M USP)` | out 691,984,961,226,933,170,047,020 | 691,984 DAI.e | | [output.txt:2951](output.txt) |
| 8 | **Repay Aave** — 44M USDC principal + 22,000 USDC premium (= 44,022,000 USDC) from the recovered collateral | 44,022,000,000,000 | 44,022,000 USDC | Flash loan closed | [output.txt:1619](output.txt) (premium 2.2e10) |

After step 7 the attacker still holds **33,044,533 USP** (the un-dumped portion of the 41.79M borrow,
[output.txt tail](output.txt)) — a debt it never intends to repay because the collateral is already gone.
The pool is left short of USDC.e/USDT/USDT.e/BUSD/DAI.e and USP is depegged.

### Profit / loss accounting

The attacker's *book* profit is the value of assets it walked away with that it did not provide. It
provided 44M USDC (borrowed) and returned 44.022M USDC (recovered collateral); the 22,000 USDC premium is
the cost of capital. It gained the 41.79M USP debt (unbacked, never repaid) plus the swapped stables.
Summing the drained stablecoin output of step 7:

| Asset received | ~Human | Source |
|---|---:|---|
| USDC | 2,425,762 | [output.txt:2344](output.txt) |
| USDC.e | 1,946,900 | [output.txt:2467](output.txt) |
| USDT | 1,552,550 | [output.txt:2586](output.txt) |
| USDT.e | 1,217,581 | [output.txt:2709](output.txt) |
| BUSD | 687,369 | [output.txt:2828](output.txt) |
| DAI.e | 691,984 | [output.txt:2951](output.txt) |
| **Subtotal drained stables** | **~8,522,146** | |
| Plus retained USP (post-depeg, final balance) | 33,044,533 USP | [output.txt tail](output.txt) |
| Less flash-loan premium paid | (22,000 USDC) | [output.txt:1619](output.txt) |

The PoC's final `log_named_decimal_uint` lines print the attacker's residual balances directly
([output.txt tail](output.txt)): `Attacker USP balance 33,044,533`, `USDC 2,403,762` (≈ 2,425,762 drained
minus the 22,000 USDC flash-loan premium), `USDC.e 1,946,900`, `USDT 1,552,550`, `USDT.e 1,217,581`,
`BUSD 687,369`, `DAI.e 691,984`. The hard-drained stablecoin value (~$8.52M) plus the unbacked USP
debt's residual market value reconciles to the publicly reported **~$8.5M** incident loss.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker (ContractTest)
    participant FL as Aave v3
    participant P as Platypus Pool
    participant MP as MasterPlatypus (pid 4)
    participant T as PlatypusTreasure
    participant USP as USP token

    rect rgba(55, 162, 241, 0.16)
    Note over A,FL: Step 0 — flash-loan working capital
    A->>FL: flashLoanSimple(USDC, 44,000,000)
    FL-->>A: 44,000,000 USDC
    end

    rect rgba(55, 168, 64, 0.16)
    Note over A,MP: Steps 1-2 — build LP collateral
    A->>P: deposit(USDC, 44M) → mint LPUSDC
    P-->>A: 44,000,100 LPUSDC
    A->>MP: deposit(4, 44,000,100 LP)
    Note over T: positionView → collateral 43.99M, borrowLimit 41.79M USP
    end

    rect rgba(255, 55, 85, 0.16)
    Note over A,USP: Steps 3-4 — a normal loan, up to the 95% limit
    A->>T: borrow(LPUSDC, 41,794,533 USP)
    T->>MP: how much LP is staked?
    MP-->>T: 44,000,100 LP, so the limit is 41.79M USP
    T->>USP: mint 41,794,533 USP to attacker
    end

    rect rgba(255, 178, 55, 0.16)
    Note over A,P: Steps 5-6 — strip the collateral out
    A->>MP: emergencyWithdraw(4)
    MP->>T: isSolvent(attacker)?
    T->>MP: how much LP is staked?
    MP-->>T: 44,000,100 LP (nothing removed yet)
    T-->>MP: true ⚠️
    MP-->>A: 44,000,100 LP, stake set to 0
    A->>P: withdraw(USDC, 44,000,100 LP) → ~44,000,000 USDC
    Note over T: 41.79M USP debt left fully UNBACKED ⚠️
    end

    rect rgba(163, 55, 178, 0.16)
    Note over A,USP: Step 7 — dump USP, drain the pool
    loop 6 swaps (USP → USDC / USDC.e / USDT / USDT.e / BUSD / DAI.e)
    A->>P: swap(USP, …)
    P-->>A: drained stablecoins (~8.5M)
    end
    end

    A->>FL: repay 44,022,000 USDC (44M + 0.05% premium)
    Note over A: Net: ~8.5M drained + 33M unbacked USP kept
```

### Pool / Treasure state evolution

```mermaid
flowchart TD
    S0["Stage 0 - Initial<br/>Pool: balanced multi-stable reserves<br/>Treasure: attacker has no position"]
    S1["Stage 1 - After Pool.deposit<br/>Pool: +44M USDC<br/>Attacker: 44,000,100 LPUSDC"]
    S2["Stage 2 - After Master.deposit<br/>MasterPlatypus holds LP<br/>Treasure: collateral 43.99M, borrowLimit 41.79M USP"]
    S3["Stage 3 - After Treasure.borrow<br/>Treasure: debt 41.79M USP (backed by staked LP)<br/>Attacker: +41.79M USP"]
    S4["Stage 4 - After emergencyWithdraw + Pool.withdraw<br/>Treasure: debt 41.79M USP, collateral 0 (UNBACKED)<br/>Attacker: +44M USDC recovered"]
    S5["Stage 5 - After USP dump<br/>Pool: drained of USDC.e/USDT/USDT.e/BUSD/DAI.e, USP depegged<br/>Attacker: +~8.5M stables, keeps 33M USP"]

    S0 -->|"44M USDC flash-loan, deposit"| S1
    S1 -->|"stake LP in MasterPlatypus"| S2
    S2 -->|"borrow the maximum USP"| S3
    S3 -->|"emergencyWithdraw passes its early check, redeem LP to USDC"| S4
    S4 -->|"swap 8.75M USP into pool"| S5

    style S4 fill:#ffcdd2,stroke:#c62828,stroke-width:2px,color:#1a1a1a
    style S5 fill:#c8e6c9,stroke:#2e7d32,color:#1a1a1a
```

### The order of the check: vulnerable and fixed

```mermaid
flowchart TD
    A["emergencyWithdraw is called<br/>stake 44.0M LP, debt 41.79M USP"]
    A -->|"vulnerable"| V1["1. isSolvent?<br/>stake still 44.0M LP: true"]
    V1 --> V2["2. send the LP back, stake = 0"]
    V2 --> V3["debt 41.79M USP<br/>collateral 0"]
    A -->|"fixed"| F1["1. send the LP back, stake = 0"]
    F1 --> F2["2. isSolvent?<br/>stake is 0: false"]
    F2 --> F3["revert, everything undone"]

    style V1 fill:#ffcdd2,stroke:#c62828,stroke-width:2px,color:#1a1a1a
    style V3 fill:#ffcdd2,stroke:#c62828,stroke-width:2px,color:#1a1a1a
    style F2 fill:#c8e6c9,stroke:#2e7d32,color:#1a1a1a
    style F3 fill:#c8e6c9,stroke:#2e7d32,color:#1a1a1a
```

---

## Why each magic number

- **`44_000_000 * 1e6` (Aave flash loan):** sized to mint a single large `LPUSDC` position big enough
  that the 41.79M USP borrow meaningfully depegs USP and drains multiple pool assets. It is fully repaid
  intra-tx from the recovered collateral, so it costs only the 0.05% (22,000 USDC) premium.
- **`Master.deposit(4, …)` (pid 4):** pid 4 is the `MasterPlatypus` pool for the USDC LP token; staking
  here is what makes `Treasure._getCollateralAmount` (`isLp` branch) see the position as collateral.
- **`borrowAmount = Position.borrowLimitUSP` (41,794,533 USP):** the PoC borrows the *entire* borrow limit
  ([test/Platypus_exp.sol:118-120](test/Platypus_exp.sol#L118-L120)), maximising the unbacked mint. The
  exact figure is whatever `_borrowLimitUSP` returns on-chain — `collateralUSD × collateralFactor`.
  Borrowing right up to the limit is safe for the attacker because the early `isSolvent` check allows
  `debt == limit`.
- **`9_000_000 * 1e18` (USP approve for swaps):** headroom allowance; only **8.75M USP** is actually
  swapped (2.5M + 2.0M + 1.6M + 1.25M + 0.7M + 0.7M = 8.75M), and the remaining **33,044,533 USP**
  (= 41,794,533 − 8,750,000) stays in the attacker's wallet as the final logged balance.
- **Swap split (2.5M / 2.0M / 1.6M / 1.25M / 0.7M / 0.7M USP):** these sum to **8.75M USP** swapped,
  spreads the dump across the pool's six non-USP asset tranches (USDC, USDC.e, USDT, USDT.e, BUSD, DAI.e)
  to extract value from each, minimising slippage on any single tranche and depegging USP as a side
  effect. The remaining **33,044,533 USP** (= 41,794,533 − 8,750,000) stays in the attacker's wallet as
  the final logged balance.

---

## Remediation

1. **Check solvency after the collateral has left.** Move the `isSolvent` check in `emergencyWithdraw()` below
   the transfer and `user.amount = 0`. This is the fix Platypus shipped, shown below.
2. **Put the check in one place.** `withdraw()` and `emergencyWithdraw()` each had their own copy, and only one
   was right. A shared modifier that runs the check after the function body (`_; _requireSolvent(msg.sender);`)
   cannot be placed wrongly.
3. **Or hold the collateral in the lending contract.** If Treasure had custody of the LP tokens, no function in
   MasterPlatypus could release them.
4. **Write the invariant as a test.** "After any call, every account with debt is solvent" is one line in an
   invariant test. It fails on this code with the sequence stake, borrow, `emergencyWithdraw`.
5. **Review every exit when an asset becomes collateral.** Turning staked LP into collateral changed what
   `emergencyWithdraw()` means. List each function that can reduce a stake, and run the attack against each.
6. **Cap new debt.** A limit on USP minted per position or per block would have bounded the loss.

---

## Fix

**Check solvency after the collateral leaves MasterPlatypus, not before.** `emergencyWithdraw()`
in `MasterPlatypusV4` asked `PlatypusTreasure.isSolvent` whether the caller's position was healthy
*before* it sent the staked LP back and zeroed `user.amount`. Treasure reads LP collateral live
from `MasterPlatypus.getUserInfo().amount`, so the check always saw the collateral that was about
to leave. The patch moves the unchanged check block below the transfer and the `user.amount = 0`
reset. This is the fix Platypus shipped: the redeployed `MasterPlatypusV4` implementation
([`0x6f6fcbcc…85c3b`](https://snowtrace.io/address/0x6f6fcbcc00f9afbd2c266631087798740c685c3b#code),
now behind the MasterPlatypus proxy `0xfF6934…`) makes exactly this move. Nothing else changes:
same storage layout, same interface, and `PlatypusTreasure` is untouched.

```diff
     function emergencyWithdraw(uint256 _pid) public nonReentrant {
         PoolInfo storage pool = poolInfo[_pid];
         UserInfo storage user = userInfo[_pid][msg.sender];
-
-        if (address(platypusTreasure) != address(0x00)) {
-            (bool isSolvent, ) = platypusTreasure.isSolvent(msg.sender, address(poolInfo[_pid].lpToken), true);
-            require(isSolvent, 'remaining amount exceeds collateral factor');
-        }
 
         // reset rewarder before we update lpSupply and sumOfFactors
         IBoostedMultiRewarder rewarder = pool.rewarder;
@@
         user.factor = 0;
         user.rewardDebt = 0;
 
+        if (address(platypusTreasure) != address(0x00)) {
+            (bool isSolvent, ) = platypusTreasure.isSolvent(msg.sender, address(poolInfo[_pid].lpToken), true);
+            require(isSolvent, 'remaining amount exceeds collateral factor');
+        }
+
         emit EmergencyWithdraw(msg.sender, _pid, user.amount);
     }
```

**Why it stops the exploit.** The attack needs `emergencyWithdraw(4)` to return the 44,000,100
LP-USDC that backs the 41,794,533 USP it has just borrowed. In the original implementation the
solvency check ran while that LP was still staked, so it passed ([output.txt:2066](output.txt):
`isSolvent` is called before the LP `transfer` at [:2092](output.txt)). With the patch the check
runs after `user.amount` is 0: Treasure values the position at 0 LP against 41,794,533 USP of
debt, `isSolvent` returns false, and the call reverts with `remaining amount exceeds collateral
factor`. The revert unwinds the borrow and the whole flash loan: no USP is minted and the
attacker leaves with none of the ~8.5M of Pool stablecoins.

**Provenance.** The protocol's own redeploy (above), created at Avalanche block 26,506,300,
after the attack block 26,343,613. Post-incident analyses name the same cause: the
[Omniscia post-mortem](https://medium.com/@omniscia.io/platypus-finance-incident-post-mortem-7b71a0a47a5e)
traces it to the solvency check in `emergencyWithdraw()` running before the stake is cleared, and
[Immunefi's analysis](https://immunefi.com/blog/industry-trends/platypus-finance-hack-analysis/)
to a solvent borrower being able to pull all of its LP collateral. The redeploy also added `whenNotPaused` to
`emergencyWithdraw()` and dropped the non-zero check in `setPlatypusTreasure()`; neither is part
of this bug and both are left out.

**Verified with Foundry.** The patched source ([patch/src/contracts/MasterPlatypusV4.sol](patch/src/contracts/MasterPlatypusV4.sol))
compiles with the on-chain implementation's exact settings (solc 0.8.15, via-IR, optimizer 200
runs; the original source reproduces the deployed bytecode) and is etched over the implementation
`0xc007f27b…6ec7` that the MasterPlatypus proxy delegatecalls into at the fork block
([patch/runtime/](patch/runtime/0xc007f27b757a782c833c568f5851ae1dfe0e6ec7.hex)).
[test/Platypus_patch.sol](test/Platypus_patch.sol) runs the PoC's attack against both versions at
block 26,343,613:

```bash
_shared/run_poc.sh 2023-02-Platypus_exp --match-path test/Platypus_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_unbackedDebtDrainsPool` (control, original code) | PASS: 41,794,533.64 USP minted; the attacker's debt is 41,794,533.64 USP against 0 LP of collateral; it keeps 33,044,533.64 USP plus 7,120,795.59 USDC/USDC.e/USDT/USDT.e and 1,379,354.40 BUSD/DAI.e |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `remaining amount exceeds collateral factor`; 0 USP minted, 0 debt, 0 stablecoins drained, MasterPlatypus's LP balance unchanged |
| `test_patched_emergencyWithdrawWithoutDebt` (functionality) | PASS: a staker with no debt gets all 100,000.228618 LP-USDC back |
| `test_patched_borrowerMustRepayBeforeEmergencyWithdraw` (functionality) | PASS: after borrowing 50,000 USP, `emergencyWithdraw` reverts and the LP stays staked; after repaying the debt it returns all 100,000.228618 LP-USDC |

The PoC's own `testExploit` still passes on the original code.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" jumps to the moved `require(isSolvent, ...)`
in `emergencyWithdraw()`, which now runs after the stake is cleared and reverts.

---

## How to reproduce

The PoC is run offline via the shared harness, which serves the fork from a local `anvil_state.json`
snapshot pinned at Avalanche block **26,343,613** (`createSelectFork("http://127.0.0.1:8551", 26_343_613)`
in [test/Platypus_exp.sol:66](test/Platypus_exp.sol#L66)):

```bash
_shared/run_poc.sh 2023-02-Platypus_exp --mt testExploit -vvvvv
```

- **RPC:** none required — the harness forks from the local anvil snapshot (port 8551). No public
  Avalanche archive endpoint is contacted.
- **EVM:** `evm_version = 'cancun'` (per [foundry.toml](foundry.toml)); Solc 0.8.34 compiles the PoC.
- Result: `[PASS] testExploit()`; the test logs the attacker's residual balances after dumping USP.

Expected tail ([output.txt](output.txt)):

```
  Attacker USP balance after exploit: 33044533.641783253909672
  Attacker USDC balance after exploit: 2403762.189097
  Attacker USDC_E balance after exploit: 1946900.836223
  Attacker USDT balance after exploit: 1552550.943906
  Attacker USDT_E balance after exploit: 1217581.624092
  Attacker BUSD balance after exploit: 687369.4402444828860825
  Attacker DAI_E balance after exploit: 691984.96122693317004702

Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 42.95s (42.04s CPU time)

Ran 1 test suite in 43.36s (42.95s CPU time): 1 tests passed, 0 failed, 0 skipped (1 total tests)
```

---

*Reference: PeckShield alert — https://twitter.com/peckshield/status/1626367531480125440 (Platypus Finance, Avalanche, ~$8.5M, Feb 16 2023); tx https://snowtrace.io/tx/0x1266a937c2ccd970e5d7929021eed3ec593a95c68a99b4920c2efa226679b430.*
