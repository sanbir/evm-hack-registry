# Arcadia RebalancerSpot — Unvalidated `swapData` → Arbitrary `router.call`

<!-- non-defihacklabs -->

> **Vulnerability classes:** vuln/input-validation/missing · vuln/dependency/unsafe-external-call · vuln/access-control/broken-logic · vuln/logic/missing-validation

> **Reproduction:** isolated Foundry project at [this project folder](.) · full run log: [output.txt](output.txt).
> Verified source: [sources/RebalancerSpot_C72921/](sources/RebalancerSpot_C72921/)
> (critical line: [`src_rebalancers_libraries_SwapLogic.sol:140`](sources/RebalancerSpot_C72921/RebalancerSpot_C72921/src_rebalancers_libraries_SwapLogic.sol)).

---

## Key info

| | |
|---|---|
| **Loss** | **~$2.5–3.6M** total (multi-tx; ~1203 ETH bridged). This PoC primary victim ≈ **197.72 WETH** |
| **Vulnerable contract** | `RebalancerSpot` — [`0xC729213B9b72694F202FeB9cf40FE8ba5F5A4509`](https://basescan.org/address/0xC729213B9b72694F202FeB9cf40FE8ba5F5A4509#code) |
| **Victim Arcadia Account** | [`0x9529E5988ceD568898566782e88012cf11C3Ec99`](https://basescan.org/address/0x9529E5988ceD568898566782e88012cf11C3Ec99) |
| **Fake / dummy Account** | [`0xa6c64642b546026c768d3c20ab9d2bcbbad88712`](https://basescan.org/address/0xa6c64642b546026c768d3c20ab9d2bcbbad88712) |
| **AccountV1 impl** | [`0xbea2B6d45ACaF62385877D835970a0788719cAe1`](https://basescan.org/address/0xbea2B6d45ACaF62385877D835970a0788719cAe1) |
| **Attacker EOA** | [`0x0fa54E967a9CC5DF2af38BAbC376c91a29878615`](https://basescan.org/address/0x0fa54E967a9CC5DF2af38BAbC376c91a29878615) |
| **Attack contract** | [`0x6250DFD35ca9eee5Ea21b5837F6F21425BEe4553`](https://basescan.org/address/0x6250DFD35ca9eee5Ea21b5837F6F21425BEe4553) |
| **Attack tx** | [`0x06ce76eae6c12073df4aaf0b4231f951e4153a67f3abc1c1a547eb57d1218150`](https://basescan.org/tx/0x06ce76eae6c12073df4aaf0b4231f951e4153a67f3abc1c1a547eb57d1218150) @ Base **32881499** |
| **Chain / block / date** | Base / fork **32881498** / Jul 15 2025 |
| **Compiler** | Solidity **0.8.22** |
| **Bug class** | Unvalidated `swapData` → arbitrary low-level `router.call(data)` with `msg.sender == Rebalancer` (AssetManager of victims) |

> **Do not confuse** with registry `2023-07-ArcadiaFi_exp` (different year/class, Optimism).

---

## TL;DR

Arcadia’s `RebalancerSpot` is an Asset Manager for user Accounts. Initiators call `rebalance(account, …, swapData)`. When `swapData` is non-empty, `SwapLogic._swapViaRouter` **decodes an arbitrary `router` + `data` and does `router.call(data)`** with **no allowlist**. Because `msg.sender` is the Rebalancer — already authorized as AssetManager on victim Accounts — the attacker can nest a `flashAction` against the **victim** Account inside that call, withdraw LP NFTs + ERC20s, and repay Morpho flash + debt from the loot.

---

## Background

Arcadia Accounts are composable margin vaults. Users optionally grant Asset Managers (rebalancers, compounders) permission to call `flashAction`, which can withdraw assets, run external logic, and redeposit — ending with a health check.

`RebalancerSpot` rebalances Uniswap V3 / Slipstream CL positions owned by an Account:

1. Initiator must be registered via `setAccountInfo` by the Account owner.
2. `rebalance` stores `account`, builds `actionData` (including `swapData`), calls `IAccount(account).flashAction(address(this), actionData)`.
3. Account withdraws the LP NFT to the Rebalancer and calls `executeAction`.
4. Rebalancer burns liquidity, optionally swaps, mints a new range, returns deposit data.

---

## The vulnerable code

`SwapLogic._swapViaRouter` (verified multi-file source):

```solidity
// sources/.../src_rebalancers_libraries_SwapLogic.sol
function _swapViaRouter(...) internal returns (uint256 balance0, uint256 balance1) {
    (address router, uint256 amountIn, bytes memory data) = abi.decode(swapData, (address, uint256, bytes));
    address tokenToSwap = zeroToOne ? position.token0 : position.token1;
    ERC20(tokenToSwap).safeApproveWithRetry(router, amountIn);
    (bool success, bytes memory result) = router.call(data); // ← unvalidated
    require(success, string(result));
    // ... refresh sqrtPrice + balances
}
```

Call chain (CertiK):

```
RebalancerSpot.rebalance()
  → AccountV1.flashAction(actionTarget=Rebalancer)
    → Rebalancer.executeAction() → SwapLogic._swap()
      → _swapViaRouter() → router.call(data)   // router & data from swapData
```

Neither `router` nor `data` is checked against a DEX allowlist.

---

## Root cause

**Missing input validation on `swapData`** combined with **trusting `msg.sender == Rebalancer` as sufficient AssetManager auth** on victim Accounts. The protocol assumed `router` would always be a DEX; the attacker made `router` the **victim Account** and `data` a privileged `flashAction` that drains it.

---

## Preconditions

1. Victim Account has already set `RebalancerSpot` as AssetManager (normal UX for rebalancing).
2. Attacker owns dummy Arcadia Accounts and registers self as initiator via `setAccountInfo`.
3. Attacker can flash-borrow enough to (a) mint a small LP “pretense” position and (b) **repay victim debt** so the post-`flashAction` health check on the victim passes after collateral is removed.
4. Initiator info (tolerance / fee / minLiquidityRatio) is set so rebalance mint checks can be satisfied (attacker donates leftovers for remint).

---

## Attack walkthrough (primary tx / this PoC)

From CertiK + QuillAudits + live calldata (`start(...)` selector `0x60ba0ee3` on `0x6250…4553`):

1. **Morpho flashloan** — large WETH + cbBTC.
2. **Wire dummy account** — set Rebalancer as AssetManager; attacker as initiator; mint small Slipstream LP + deposit.
3. **Repay victim debt** — ~14.4 cbBTC on `darcV2cbBTC` for Account `0x9529…` so health checks pass after theft (`output.txt`: victim USDC/AERO/USDS go **0 → empty**).
4. **`rebalance(fakeAccount, …, swapData)`** — `swapData` decodes to `router = victim`, `data = flashAction(...)` withdrawing StakedSlipstream NFT + ERC20s to attacker.
5. Nested **`router.call`** runs as Rebalancer → victim `flashAction` succeeds (`onlyAssetManager`).
6. Attacker **removes LP liquidity**, swaps to WETH, repays flash; residual profit on attack contract.

### PoC numbers (`output.txt`)

| Metric | Value |
|--------|--------|
| Victim USDC before → after | `15777161780` → `0` |
| Victim AERO before → after | `~964.5e18` → `0` |
| Victim USDS before → after | `~821.8e18` → `0` |
| Attack-contract / PoC WETH | **197719502517350362221** (~**197.72 WETH**) |

---

## Diagrams

```mermaid
sequenceDiagram
  participant A as Attacker
  participant AC as AttackContract
  participant R as RebalancerSpot
  participant Fake as FakeAccount
  participant V as VictimAccount

  A->>AC: start(victim, rebalancer, ...)
  AC->>AC: Morpho flash WETH/cbBTC
  AC->>V: repay debt (cbBTC)
  AC->>R: rebalance(fake, ..., swapData)
  R->>Fake: flashAction(R, actionData)
  Fake->>R: executeAction(rebalanceData)
  R->>R: burn LP#59; _swapViaRouter(swapData)
  Note over R,V: router = V#59; data = flashAction(drain)
  R->>V: call(flashAction...)
  V->>AC: withdraw NFT + ERC20s
  R->>Fake: redeposit new LP
  AC->>AC: removeLiquidity#59; repay flash
```

---

## Remediation

1. **Allowlist routers** in `_swapViaRouter` (Uniswap / Slipstream / 1inch only).
2. Reject `router` that is an Arcadia Account / AssetManager / self.
3. Do not grant AssetManager power that can be re-entered via untrusted external calls during rebalance.
4. Bound `swapData` length / selector allowlists for nested actions.

---

## Fix

**Refuse a custom-swap router that is an Arcadia Account.** `SwapLogic._swapViaRouter()` asks the
Arcadia Factory whether the router decoded from `swapData` is an Account and reverts with
`InvalidRouter()` if it is, before approving or calling it. Only `SwapLogic.sol` changes: an import,
the error and the check. No storage, constructor or interface change; the Factory address is the
existing `ArcadiaLogic.FACTORY` constant.

```diff
+import { ArcadiaLogic } from "./ArcadiaLogic.sol";
 import { ERC20, SafeApprove } from "./SafeApprove.sol";
@@
 library SwapLogic {
     using SafeApprove for ERC20;
 
+    // Thrown when the router of a custom swap is an Arcadia Account.
+    error InvalidRouter();
+
@@
     ) internal returns (uint256 balance0, uint256 balance1) {
         // Decode the swap data.
         (address router, uint256 amountIn, bytes memory data) = abi.decode(swapData, (address, uint256, bytes));
+        // The router is called with this contract as msg.sender, and this contract is an Asset Manager of Arcadia Accounts.
+        if (ArcadiaLogic.FACTORY.isAccount(router)) revert InvalidRouter();
 
         // Approve token to swap.
         address tokenToSwap = zeroToOne ? position.token0 : position.token1;
```

**Why it stops the exploit.** The attack needs `router.call(data)` to reach the victim Account
`0x9529…` with `RebalancerSpot` as `msg.sender`, because the Account trusts `RebalancerSpot` as its
Asset Manager and lets it run `flashAction`. The Accounts that granted `RebalancerSpot` this role are
the only contracts that give it any authority, so refusing every Account as a router removes the
privilege the attack borrows. In the replay, `isAccount(router)` is true for the victim, the
rebalance reverts with `InvalidRouter()`, and the revert unwinds the whole transaction (flash loans,
debt repayment, dummy position): the victim keeps its 15,777.16 USDC, 964.51 AERO and 821.76 USDS and
the attack contract gains no WETH (vulnerable run: all three drained, 197.72 WETH to the attacker).

**Provenance.** Arcadia's [post-mortem](https://arcadiafinance.notion.site/Arcadia-Post-Mortem-15-07-2025-23104482afa780fdb291cd3f41b7fc99)
gives the root cause (the initiator could hijack the Asset Manager's `msg.sender` to call a victim
Account that had enabled it) and two mitigations: check that the router is not an Arcadia Account, or,
better, make the router call from an intermediate contract with no permissions on Arcadia. This patch
is the first, applied in place. Arcadia shipped the second in Asset Managers v2.1
([Additional Security Measures](https://arcadiafinance.notion.site/Additional-Security-Measures-23804482afa780b9a703f0ba928127da),
[commit 31f7709](https://github.com/arcadia-finance/asset-managers/commit/31f77095956b80d76ebbbbd9956dc770dbe5ada1)):
the rebalancer sends `tokenIn` to a `RouterTrampoline`, which approves and calls the router and sends
both tokens back. That needs a new contract and a constructor immutable pointing to it, which a patch
etched over the deployed `RebalancerSpot` cannot add. The Remediation section's router allowlist
(item 1) is not what Arcadia did; its v2.1 notes explicitly chose the trampoline over white- and
blacklists of router addresses.

**Verified with Foundry.** The patched source
([patch/src/src/rebalancers/libraries/SwapLogic.sol](patch/src/src/rebalancers/libraries/SwapLogic.sol))
is compiled with the on-chain contract's exact compiler settings, immutables carried over, and etched
over the live `RebalancerSpot` at the fork block
([patch/runtime/](patch/runtime/0xc729213b9b72694f202feb9cf40fe8ba5f5a4509.hex)).
[test/ArcadiaRebalancer_patch.sol](test/ArcadiaRebalancer_patch.sol) replays the live attack call
against both versions:

```bash
_shared/run_poc.sh 2025-07-ArcadiaRebalancer_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_victimAccountDrained` (control, original code) | PASS: victim USDC 15,777.16 → 0 (AERO, USDS → 0); attack contract gains 197.72 WETH |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `InvalidRouter()`; victim keeps 15,777.16 USDC, 964.51 AERO, 821.76 USDS; attacker gains 0 WETH |
| `test_patched_rebalanceViaRouterStillWorks` (functionality) | PASS: an honest initiator rebalances a USDC/cbBTC position held in an Account through a non-Account router (1,773.46 USDC swapped for 0.0153 cbBTC); new position 19403402 with liquidity 3,115,317,579 goes back to the Account |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same
attack against the fixed `RebalancerSpot`. "Go to the fix" jumps to the `isAccount` check in
`_swapViaRouter()` where the replay reverts.

---

## How to reproduce

```bash
export PATH="$HOME/.foundry/bin:$PATH"
unset ETH_RPC_URL FOUNDRY_ETH_RPC_URL
cd 2025-07-ArcadiaRebalancer_exp
# Offline (anvil_state.json):
../../_shared/run_poc.sh 2025-07-ArcadiaRebalancer_exp -vv
# Or online archive:
# forge test --match-contract ArcadiaRebalancer -vv --gas-limit 50000000
```

Expected: `[PASS] testExploit` with ~**197.72 WETH** profit and victim ERC20s emptied.

---

*Reference: [CertiK Arcadia Incident Analysis](https://www.certik.com/blog/arcadia-incident-analysis-arbitrary-swapData) · [SolidityScan](https://blog.solidityscan.com/arcadia-finance-hack-analysis-a03a722e554d/) · [QuillAudits](https://www.quillaudits.com/blog/hack-analysis/arcadia-finance-hack-analysis) · [Cyvers](https://x.com/CyversAlerts/status/1945011492203421697)*
