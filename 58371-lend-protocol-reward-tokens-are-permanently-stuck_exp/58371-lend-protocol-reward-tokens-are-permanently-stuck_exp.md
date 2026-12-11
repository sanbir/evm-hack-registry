# Lend: liquidation `protocolReward` is permanently stuck

> **Vulnerability classes:** vuln/frozen-funds · vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable `liquidateSeizeUpdate` reward accrual is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/184 -->

## Root cause

In [`Lend-V2/src/LayerZero/CoreRouter.sol`](https://github.com/sherlock-audit/2025-05-lend-audit-contest/blob/main/Lend-V2/src/LayerZero/CoreRouter.sol#L300), every liquidation carves out `PROTOCOL_SEIZE_SHARE_MANTISSA` (2.8%) of the seized collateral and records it in `protocolReward` via `updateProtocolReward`. That mapping is only ever incremented — no function in `LendStorage.sol`, `CoreRouter.sol`, or `CrossChainRouter.sol` ever redeems, transfers, or decrements it. The vulnerable lines, reproduced verbatim:

```solidity
uint256 currentReward = mul_(seizeTokens, Exp({mantissa: lendStorage.PROTOCOL_SEIZE_SHARE_MANTISSA()}));
@>  lendStorage.updateProtocolReward(lTokenCollateral, lendStorage.protocolReward(lTokenCollateral) + currentReward);
```

`updateProtocolReward` can only raise the balance; the 2.8% share's backing collateral is left in the router with no owner and no withdrawal path. The borrower is debited the full `seizeTokens`, the liquidator is credited `seizeTokens - currentReward`, and the protocol's cut is stranded forever.

## Why it's exploitable here

Following the finding with a single 1000e18 liquidation:

1. The router custodies `1000e18` collateral backing the borrower's position; the borrower's `totalInvestment` is `1000e18`.
2. A liquidator seizes the full `1000e18`. The protocol books `currentReward = 1000e18 * 0.028 = 28e18` into `protocolReward` and credits the liquidator `972e18`.
3. The liquidator redeems its full `972e18` via `redeem`, which is keyed on `totalInvestment`.
4. The borrower's `totalInvestment` is now `0` and nobody holds a claim on the `28e18`. That collateral sits in the router with no function able to move it — a permanent loss of protocol revenue on every liquidation.

## Attack path

```mermaid
flowchart TD
  S0["Collateral token custodied by router"]
  S1["Liquidator enters liquidate()"]
  S2["Seize calculation succeeds"]
  S3["Protocol reward accrued, never paid"]
  S4["Distribute supplier LEND rewards"]
  H["2.8% seized share stranded in router forever"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xe3a787a4…`:

1. **L55** — Collateral token custodied by router: Setup: the ERC20 collateral double the router holds for suppliers, and where the seized 2.8% protocol share ends up stranded.
2. **L133** — Liquidator enters liquidate(): The liquidator calls the thin external entrypoint, which forwards straight into the verbatim internal liquidateSeizeUpdate on the position.
3. **L148** — Seize calculation succeeds: The Lendtroller returns seizeTokens (1000e18) for the liquidation and the error-code guard passes, so reward accrual proceeds.
4. **L161** — Protocol reward accrued, never paid: Root cause: 2.8% of the seized collateral is added to protocolReward, a mapping only ever incremented with no function anywhere that pays it out.
5. **L164** — Distribute supplier LEND rewards: LEND rewards flow to liquidator and borrower, but the 2.8% collateral share just booked is left untouched by any distribution.
6. **L184** — Only redeem path ignores reward: The sole collateral exit, redeem, is keyed on the caller's totalInvestment; nothing reads protocolReward, so the seized share stays stranded forever.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58371-lend-protocol-reward-tokens-are-permanently-stuck_exp && forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **seize 1000e18, credit the liquidator 972e18 and let it redeem, and prove the protocol's 28e18 (2.8%) is stranded in the router with no withdrawal path**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Pay the liquidation protocol share to the owner instead of stranding it in the router.**
`liquidateSeizeUpdate` still books the 2.8% share in `protocolReward`, then transfers that much
collateral from the router to the router's `owner`. The real `CoreRouter` is `Ownable` with its
deployer as owner. The synthetic router has no `Ownable`, so the patch adds an `owner` immutable
set to `msg.sender` in the constructor. No storage variable is added, moved or retyped, and the
external functions are unchanged apart from the new `owner()` getter.

```diff
     IERC20 public immutable collateral;
+    address public immutable owner; // FIX: the protocol admin/treasury (CoreRouter is Ownable, owner = deployer)
 ...
         collateral = collateral_;
+        owner = msg.sender; // FIX
     }
 ...
         // Update protocol reward
-        lendStorage.updateProtocolReward(lTokenCollateral, lendStorage.protocolReward(lTokenCollateral) + currentReward); // @> VULN: 2.8% seized share accrued to protocolReward, which has no withdrawal path -> permanently stuck
+        lendStorage.updateProtocolReward(lTokenCollateral, lendStorage.protocolReward(lTokenCollateral) + currentReward); // ledger of protocol revenue paid out below
+        collateral.transfer(owner, currentReward); // FIX: pay the 2.8% protocol share to the owner (treasury) instead of stranding it in the router
```

**Why it stops the exploit.** The harm is collateral left in the router that no
`totalInvestment` backs. Before the fix, a 1000e18 seizure debits the borrower 1000e18, credits
the liquidator 972e18 and leaves 28e18 with no owner. With the fix, the 28e18 goes to the owner
inside the same liquidation, so after the liquidator redeems its 972e18 the router holds 0. The
run's check that 28e18 is still stranded (`require(stuckInRouter == stuckReward)`) reverts with
`stuck collateral != stranded reward`, the run is rolled back and nothing is marked at the sink.
Replaying the same liquidation with a separate owner: owner 28e18, liquidator 972e18, router 0,
and `protocolReward` still records 28e18.

**Provenance.** The finding's recommendation is to move the seized protocol share into a reserve
or a governance-controlled use ([issue #184](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/184)).
Sherlock's thread lists a protocol fix commit (`tenfinance/Lend-V2@3b9fd73`), but that repository
is not public (GitHub returns 404), so its content could not be checked or adopted. The patch
implements the recommendation the way Compound's `seize` handles its protocol seize share: the
share leaves the user-owned balances at seize time and goes to the protocol. In the real router
the custodied collateral is lTokens, so the same change would transfer `currentReward` lTokens of
`lTokenCollateral` to `owner()`; the synthetic router holds the collateral token 1:1, so it
transfers that.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58371-lend-protocol-reward-tokens-are-permanently-stuck.sol](patch/src/test/58371-lend-protocol-reward-tokens-are-permanently-stuck.sol);
[test/58371-lend-protocol-reward-tokens-are-permanently-stuck_patch.sol](test/58371-lend-protocol-reward-tokens-are-permanently-stuck_patch.sol)
runs the same `Exploit` against it.

```bash
cd 58371-lend-protocol-reward-tokens-are-permanently-stuck_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_protocolReward_permanentlyStuck` (control, original code) | PASS: 1000e18 seized, liquidator redeems 972e18, 28e18 stranded in the router |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `stuck collateral != stranded reward`; sink 0; same liquidation replayed: owner 28e18, liquidator 972e18, router 0 |
| `test_patched_liquidationSplitsAndSuppliersRedeem` (functionality) | PASS: two partial liquidations pay the owner 7e18 + 2.8e18, the liquidator, the borrower and an unrelated supplier redeem their full claims, the router ends at 0, the `Insufficient collateral` guard still reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed router. "Go to the fix" stops on the transfer that pays the 2.8% share
to the owner.
