# MORE Markets — flash loan borrows at a stale e-mode category

<!-- non-defihacklabs -->

> **Vulnerability classes:** vuln/logic/stale-parameter · vuln/defi/liquidation
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this project folder](.). Full verbose trace: [output.txt](output.txt). The trace forks Flow EVM at block 85,326,750 and `[PASS] testExploit` moves 4,547,469.353476318970231022 WFLOW to the attacker.

---

## Key info

| | |
|---|---|
| **Loss** | **4,547,469.353476318970231022 WFLOW** to the attacker in this transaction. The aWFLOW reserve falls by **5,924,534.690155713161770772 WFLOW**. Blockaid put the whole incident, across about eleven transactions, near **$308K** |
| **Pool** | MORE Pool [`0xbc92aac2dbbf42215248b5688eb3d3d2b32f2c8d`](https://evm.flowscan.io/address/0xbC92aaC2DBBF42215248B5688eB3D3d2b32F2c8d), proxy to Pool `0x91eb147463a84112a57dad27a180cdfdd628806b` |
| **Reserve** | mFlowWFLOW aToken [`0x02bf4bd075c1b7c8d85f54777eaaa3638135c059`](https://evm.flowscan.io/address/0x02BF4bd075c1b7C8D85F54777eaAA3638135c059) |
| **Attacker** | [`0xe1ea6f2365215389f9dcd50a51c974313bf6785c`](https://evm.flowscan.io/address/0xe1eA6F2365215389f9DCd50a51c974313BF6785C) |
| **Helper** | [`0x9a8cc604b3534eaa1a8627c1d6f6084857bf2765`](https://evm.flowscan.io/address/0x9a8cC604b3534eAA1A8627c1D6f6084857Bf2765) |
| **Attack tx** | [`0xdf9e3ed4858103569f684166d9833e1980b6ba96334c9a8ec172b4e2aa1d15d8`](https://evm.flowscan.io/tx/0xdf9e3ed4858103569f684166d9833e1980b6ba96334c9a8ec172b4e2aa1d15d8), block 85,326,751 |
| **Chain / block / date** | Flow EVM / fork block **85,326,750** / 2026-11-16 |

## TL;DR

MORE is an Aave V3 fork. `Pool.flashLoan` copies the borrower's e-mode category into the flash-loan parameters before it runs the callback. A flash loan opened with `interestRateMode = 2` does not ask for the tokens back. After the callback it books them as variable debt, and it checks that debt against the copied category.

The helper's callback calls `setUserEMode(0)` before that booking. The borrow is still allowed at the e-mode loan-to-value. `liquidationCall` then reads the live category, which is 0, so the position is under the normal liquidation threshold. Liquidation burns the ankrFLOW collateral and repays only as much WFLOW as that collateral covers. The unpaid WFLOW stays with the borrower and is withdrawn from the reserve.

One round of the traced call borrows 17,805,278.511233457984911430 WFLOW against 15,000,000 ankrFLOW, repays 17,318,726.216895982259318145 WFLOW, and seizes 14,915,094.339622641509433962 ankrFLOW. The helper repeats that on a fresh borrower until 4,547,469.353476318970231022 WFLOW has reached the attacker.

## The calls

`Pool.flashLoan` snapshots the category, then `FlashLoanLogic` books the debt with that snapshot. `liquidationCall` reads storage again.

```solidity
userEModeCategory: _usersEModeCategory[onBehalfOf],
```

```solidity
BorrowLogic.executeBorrow(
    ...
    userEModeCategory: params.userEModeCategory,
```

```solidity
userEModeCategory: _usersEModeCategory[user],
```

## Diagrams

```mermaid
sequenceDiagram
    participant H as Helper
    participant B as Fresh borrower
    participant P as MORE Pool
    participant R as aWFLOW reserve

    H->>B: deploy and call
    B->>P: setUserEMode 1
    B->>P: flash-borrow ankrFLOW and supply it
    B->>P: flash-borrow WFLOW as variable debt
    B->>P: setUserEMode 0 inside the callback
    Note over P: borrow is checked at the copied e-mode category
    B->>P: liquidationCall on itself
    P->>R: repay only the WFLOW the collateral covers
    Note over B: the unpaid WFLOW debt remains
    H->>H: forward the kept WFLOW to the attacker
```

## Remediation

1. Read `_usersEModeCategory` again after the flash-loan callback, and pass that value into `executeBorrow`.
2. Do not open debt at an e-mode loan-to-value when the stored category is 0.
3. A liquidation that seizes collateral must leave no debt the seized collateral did not pay for. Add a post-liquidation check that the user's health factor is at least 1, or that the debt decreased by the full borrowed amount when the caller just opened it.

## Fix

**Read the borrower's e-mode category after the flash-loan callback.** The change is in the
`FlashLoanLogic` library that the Pool delegatecalls
([`0xbea39a60…cd17b`](https://evm.flowscan.io/address/0xbeA39a60a6265D3Fd2E0C0C222f6cc27909Cd17b)).
When a flash loan is kept as debt, `executeFlashLoan` now asks the pool for the borrower's
current category instead of using the copy `Pool.flashLoan` took before the callback. One import
and one argument change; the Pool, its storage and every external interface stay as they are.

```diff
 import {IAToken} from '../../../interfaces/IAToken.sol';
+import {IPool} from '../../../interfaces/IPool.sol';
 ...
             oracle: IPoolAddressesProvider(params.addressesProvider).getPriceOracle(),
-            userEModeCategory: params.userEModeCategory,
+            userEModeCategory: IPool(address(this)).getUserEMode(params.onBehalfOf).toUint8(),
             priceOracleSentinel: IPoolAddressesProvider(params.addressesProvider)
               .getPriceOracleSentinel()
```

**Why it stops the exploit.** Each round's callback calls `setUserEMode(0)` before the WFLOW
flash loan is booked as variable debt. With the fix, `executeBorrow` validates that debt at
category 0, where ankrFLOW has a 78.5% loan-to-value instead of e-mode 1's 97%. The first
round's 17,805,278.51 WFLOW borrow against 15,000,000 ankrFLOW fails `validateBorrow` with `36`
(`COLLATERAL_CANNOT_COVER_NEW_BORROW`) and the whole helper call reverts: the attacker gains
0 WFLOW and the aWFLOW reserve keeps all 18,629,352.93 WFLOW. Accounts that stay in e-mode still
open flash-loan debt at the e-mode loan-to-value.

**Provenance.** Derived from upstream Aave. No MORE Markets post-mortem, fix commit or fixed
redeploy was found. MORE runs Aave V3.0 code, where `FlashLoanLogic` passes
`params.userEModeCategory`. From v3.1 on, Aave's own
[`FlashLoanLogic`](https://github.com/aave-dao/aave-v3-origin/blob/main/src/contracts/protocol/libraries/logic/FlashLoanLogic.sol)
books this debt with `IPool(params.pool).getUserEMode(params.onBehalfOf).toUint8()`, the same
change as Remediation item 1 above. MORE's `FlashloanParams` has no `pool` field, and adding one
would also change `Pool.sol`, so the patch uses `address(this)`: the library runs by delegatecall
from the Pool, so that is the same pool address v3.1 passes. Upstream also re-reads
`reservesCount` at this point; that is a separate staleness and is left out.

**Verified with Foundry.** The library is verified on Flowscan and Sourcify, and its source
recompiles to the on-chain runtime apart from the metadata hash.
[patch/build-runtime.py](patch/build-runtime.py) checks that, compiles
[patch/src/contracts/protocol/libraries/logic/FlashLoanLogic.sol](patch/src/contracts/protocol/libraries/logic/FlashLoanLogic.sol)
with the deployed settings (solc 0.8.10, 100,000 optimizer runs, berlin, `BorrowLogic` linked)
and writes
[patch/runtime/0xbea39a60a6265d3fd2e0c0c222f6cc27909cd17b.hex](patch/runtime/0xbea39a60a6265d3fd2e0c0c222f6cc27909cd17b.hex).
[test/MORE_patch.sol](test/MORE_patch.sol) etches that runtime over the library and replays
the incident call:

```bash
python3 patch/build-runtime.py            # from this folder
_shared/run_poc.sh 2026-11-MORE_exp -vv    # from the registry root
```

| Test | Result |
|---|---|
| `test_vulnerable_selfLiquidationDrainsReserve` (control, original code) | PASS: attacker gains 4,547,469.353476318970231022 WFLOW; the reserve loses 5,924,534.690155713161770772 WFLOW |
| `test_vulnerable_leaveEModeInCallbackBorrowsAtEModeLtv` (control, original code) | PASS: an account that leaves e-mode in the callback still books 1,100 WFLOW of debt on 1,000 ankrFLOW, 89.87% of the collateral value |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: the helper call reverts with `36`; attacker gains 0 WFLOW, the reserve keeps 18,629,352.927922184645677240 WFLOW |
| `test_patched_eModeFlashDebtStillWorks` (functionality) | PASS: an account that stays in e-mode 1 books the same 1,100 WFLOW flash-loan debt (89.87%) |
| `test_patched_leaveEModeInCallbackUsesNormalLtv` (functionality) | PASS: after leaving e-mode in the callback, 1,100 WFLOW reverts with `36`, while 900 WFLOW (73.53%) is booked at category 0 |

The EVM Playground above has no **Patched** mode for this hack: the page's bundle has no source
view for the MORE contracts, so the patched library cannot be shown or recompiled there.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-11-MORE_exp -vv
```

`testExploit` calls the incident helper with the original calldata and asserts the attacker's WFLOW gain and the reserve's WFLOW loss.
