# LT never charges the minimum admin fee

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/defi/fee-manipulation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62011-no-fee-enforcement-in-lt-contract-quantstamp-yield-basis-mar.md -->
<!-- date: 2025-07 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Fee receiver gets 0. The LP keeps 1000. The 10 percent floor would have taken 100 |
| **Vulnerable contract** | `LT._adminFee` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · one block · 2025-07 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `min_admin_fee` is never stored, so the fee curve has a zero floor |

## TL;DR

The LT admin fee is `1e18 - (1e18 - min_admin_fee) * sqrt(1e36 - staked * 1e36 / supply) / 1e18`. Nothing in the deployment writes `min_admin_fee`, so it stays 0. At a stake ratio of 0 the square root term is 1 and the fee is 0. With the intended 10 percent floor the same point charges 10 percent.

A 1000 token gain is charged while nothing is staked. `feePaid` is 0. The fee receiver balance is 0. The LP sweeps all 1000. The control sets `min_admin_fee` to 0.1e18, pays the receiver 100, and leaves the LP 900.

## The vulnerable code

```solidity
uint256 inside = 1e36 - (staked * 1e36) / supply;
uint256 root = _sqrt(inside);
// @> VULN: minAdminFee is never assigned on the real LT, so this floor is 0
return 1e18 - (1e18 - minAdminFee) * root / 1e18;
```

## Root cause

The curve's lower bound is a storage variable that the constructor never sets.

## Preconditions

- `min_admin_fee` is 0.
- The gain is valued while `staked` is 0 and `supply` is nonzero, which is the point where the floor is the whole fee.

## Attack walkthrough

1. Mint a 1000 gain onto LT.
2. `charge` with staked 0 and supply 1. The fee is 0, so nothing is transferred.
3. `sweep` sends 1000 to the LP. The receiver still has 0.
4. Control: the floor is 0.1e18. The receiver gets 100. The LP gets 900.

## Diagrams

```mermaid
flowchart TD
    Gain[LT holds a 1000 gain and nothing is staked] --> Curve[The fee curve reads a zero min_admin_fee]
    Curve --> Zero[Charged fee is 0]
    Zero --> Sweep[The LP sweeps all 1000]
    Sweep --> Floor[A 10 percent floor would have paid the receiver 100]
```

## Impact

The fee receiver, who is paid for ve holders, loses 100 tokens on this gain. The LP keeps the 1000 instead of 900.

## Remediation

Set `min_admin_fee` in the LT constructor, and allow governance to update it. 0.1e18 is the 10 percent floor used by the control.

## Fix

**Store the Factory default 10 percent min_admin_fee on LT.** The constructor now always writes
`minAdminFee`, using `0.1 ether` when the deployer passes 0. `_adminFee` uses that stored floor,
and falls back to `0.1 ether` if storage is still 0. Storage layout and the external interface
are unchanged. This is the floor Yield Basis shipped in
[commit 30bf611](https://github.com/yield-basis/yb-core/commit/30bf611d68363724044c281ec60afda151aeb4ca):
`Factory` initializes `min_admin_fee` to `10**17` and `LT` reads that value.

```diff
     constructor(Token t, address feeTo, uint256 minimum) {
         token = t;
         feeReceiver = feeTo;
-        if (minimum > 0) minAdminFee = minimum;
+        // FIX: Factory initializes min_admin_fee to 10**17; a zero argument still stores that floor
+        minAdminFee = minimum > 0 ? minimum : 0.1 ether;
     }
...
         uint256 root = _sqrt(inside);
-        // @> VULN: minAdminFee is never assigned on the real LT, so this floor is 0
-        return 1e18 - (1e18 - minAdminFee) * root / 1e18;
+        // FIX: unset storage still uses the Factory default floor of 10**17
+        uint256 floor = minAdminFee == 0 ? 0.1 ether : minAdminFee;
+        return 1e18 - (1e18 - floor) * root / 1e18;
```

**Why it stops the exploit.** `Exploit` still deploys `LT` with `minimum = 0` and charges a
1000 gain at stake ratio 0. The constructor now stores `minAdminFee = 0.1e18`, so `_adminFee`
returns 10 percent and `charge` pays the receiver 100. `feePaid` is 100e18, `require(feePaid == 0)`
reverts with `no fee`, and the mint, fee transfer and sweep are rolled back. After the revert
the receiver still has 0 and the LP holds 0 of that run. Replaying the same charge on the
patched `LT` pays 100 and leaves 900.

**Provenance.** Quantstamp recommended assigning `min_admin_fee` during `LT` deployment.
Yield Basis instead set `min_admin_fee = 10**17` on the Factory and made `LT` read it
([commit 30bf611](https://github.com/yield-basis/yb-core/commit/30bf611d68363724044c281ec60afda151aeb4ca)).
This PoC has no Factory, and the Exploit is the deployer, so the patch stores the same
`10**17` floor on `LT` when the constructor argument is 0.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62011-no-fee-enforcement-in-lt-contract-quantstamp-yield-basis-mar.sol](patch/src/test/62011-no-fee-enforcement-in-lt-contract-quantstamp-yield-basis-mar.sol);
[test/62011-no-fee-enforcement-in-lt-contract-quantstamp-yield-basis-mar_patch.sol](test/62011-no-fee-enforcement-in-lt-contract-quantstamp-yield-basis-mar_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: fee paid 0, LP kept 1000e18 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `no fee`; after the revert LT, LP and receiver hold 0; the same charge then pays 100e18 and leaves 900e18 |
| `test_patched_zeroStakeChargePaysFloor` (functionality) | PASS: constructor argument 0 stores 0.1e18; a 1000 gain at stake ratio 0 pays 100 and leaves 900; an explicit 0.1e18 floor is kept |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed LT. "Go to the fix" stops on the floor that is now 10 percent.

## How to reproduce

```bash
cd evm-hack-registry/62011-no-fee-enforcement-in-lt-contract-quantstamp-yield-basis-mar_exp
forge test -vv
```

## Sources

- [AuditVault finding 62011](https://github.com/Auditware/AuditVault/blob/main/findings/62011-no-fee-enforcement-in-lt-contract-quantstamp-yield-basis-mar.md)
- [Quantstamp Yield Basis audit](https://certificate.quantstamp.com/full/yield-basis/e07ecad3-524c-4609-b4f6-71ed7fdc3281/index.html)
