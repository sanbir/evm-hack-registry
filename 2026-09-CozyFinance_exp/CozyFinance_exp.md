# Cozy Finance v2 — UMA Optimistic Oracle fake YES drains the protection Set

> **Vulnerability classes:** vuln/oracle/missing-validation · vuln/oracle/missing-circuit-breaker · vuln/logic/missing-check · vuln/access-control/missing-auth

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Source test: [test/CozyFinance_exp.sol](test/CozyFinance_exp.sol).

---

## Key info

| | |
|---|---|
| **Loss** | ~$160K USDC.e. PoC: Set drained **158,148.088467 USDC.e**; attacker net **165,718.768963 USDC.e** (bond refunds) [output.txt](output.txt) |
| **Vulnerable contract** | Cozy `UMATrigger` [`0xeb6613FAc35FeD17c276e3fE45D67Da67685F1eF`](https://optimistic.etherscan.io/address/0xeb6613FAc35FeD17c276e3fE45D67Da67685F1eF) (market 5, "Did Aave v2 get hacked?") + sibling [`0xacd105fe…de27`](https://optimistic.etherscan.io/address/0xacd105feea362d5c27caaba0b45f53d91b92de27) (market 0) |
| **Victim Set** | [`0x17705474203f7ff7ba8a940c433ab43d1f58e249`](https://optimistic.etherscan.io/address/0x17705474203f7ff7ba8a940c433ab43d1f58e249) (EIP-1167 clone) |
| **UMA OOv2** | [`0x255483434aba5a75dc60c1391bB162BCd9DE2882`](https://optimistic.etherscan.io/address/0x255483434aba5a75dc60c1391bB162BCd9DE2882) |
| **Attacker EOA** | [`0x003FE7359A4E03C85Ac2f521eC699ED84C7c5ccB`](https://optimistic.etherscan.io/address/0x003FE7359A4E03C85Ac2f521eC699ED84C7c5ccB) |
| **Attack txs** | TX1 freeze [`0x53b454a3…f2cb`](https://optimistic.etherscan.io/tx/0x53b454a3f552c5498994f74ae8737faa60123cac274bdd3b0383ccb226b3f2cb) (block **156,364,035**). TX2 drain [`0x8761164b…ce60`](https://optimistic.etherscan.io/tx/0x8761164b8947a0690b57896a8e7370dd69fe8e9137ce61e0b21ff08581a2ce60) (block **156,580,507**) |
| **Chain / block / date** | Optimism / fork **156,364,034** / 2026-09 |
| **Bug class** | Permissionless UMA `proposePrice(YES=1e18)` accepted by `UMATrigger` with no check that the Aave/Curve event happened; after 5-day liveness, `runProgrammaticCheck` flips TRIGGERED and CPT bought in the same tx as the proposal pays out 1:1 |

---

## TL;DR

Cozy v2 protection markets pay out if a UMA Optimistic Oracle request settles YES. Anyone may `proposePrice`. The trigger's `priceProposed` callback **only** requires `proposedPrice == 1e18` — it does **not** verify that Aave v2 (or whatever the query names) was actually hacked.

The attacker, in TX1:

1. Buys protection (`Set.purchase`) on markets 5 and 0 covering the **entire** Set reserve (96,597 + 65,716 = 162,313 USDC.e) at a ~1.3–1.4% premium.
2. Immediately `proposePrice(..., 1e18)` on each market's UMA request. Markets freeze.

Nobody disputes for **432,000s** (5 days). TX2: `runProgrammaticCheck()` settles YES → TRIGGERED; `Set.claim` redeems the CPT for the full notional, draining the Set.

No Cozy owner, no privileged proposer. Seed capital (~10k USDC.e for premium + UMA bonds) is the attacker's own money.

---

## Background

Cozy Sets hold a reserve (here USDC.e) and sell **protection tokens (CPT)** per market. Each market has a trigger. `UMATrigger` posts a YES_OR_NO_QUERY to UMA OOv2. States: 0=ACTIVE, 1=FROZEN (proposal live), 2=TRIGGERED (YES settled).

CPT is **not snapshotted** at proposal time. Buying CPT in the same tx as the fraudulent YES is allowed.

---

## The vulnerable code

Verified UMATrigger (conceptual, from PoC comments):

```solidity
function priceProposed(...) external {
    require(msg.sender == oracle);
    require(proposedPrice == AFFIRMATIVE_ANSWER); // 1e18 — THE ONLY CHECK
    // freeze market; no "did Aave actually get hacked?"
}

function runProgrammaticCheck() external returns (uint8) {
    // settle OO; on AFFIRMATIVE -> _updateTriggerState(TRIGGERED)
}
```

UMA `proposePrice` is permissionless (post the bond).

---

## Root cause

1. **Event-based UMA query with no secondary verification.** YES is treated as ground truth after liveness.
2. **CPT can be minted after (or in the same tx as) the proposal.** No snapshot of eligible protection.
3. **5-day liveness with no watcher** on a long-tail Optimism market.

---

## Preconditions

- Markets ACTIVE; Set holds ~162k USDC.e.
- Attacker can post UMA bonds (~1k USDC each) and pay ~2.6k premium.
- No dispute during 432,000s.

---

## Attack walkthrough

| Step | Detail |
|---|---|
| TX1 | `purchase` market 5 for 96,596.967870 + market 0 for 65,715.735793; `proposePrice(YES)` on both triggers |
| Wait | warp `proposalDisputeWindow + 1` |
| TX2 | `runProgrammaticCheck` → TRIGGERED; loop `claim` until CPT burned; sweep USDC.e to EOA |

```
Set USDC.e reserve before: 162312.703663
Set USDC.e drained:        158148.088467
attacker USDC.e profit (net of seed): 165718.768963
[PASS] testExploit()
```

---

## Diagrams

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker
    participant S as Cozy Set
    participant T as UMATrigger
    participant OO as UMA OptimisticOracleV2

    A->>S: purchase CPT covering full reserve
    A->>OO: proposePrice YES 1e18
    OO->>T: priceProposed
    Note over T: accepts YES with no event check<br/>market FROZEN
    Note over A,T: 5-day liveness, no dispute
    A->>T: runProgrammaticCheck
    T->>OO: settle
    Note over T: TRIGGERED
    A->>S: claim CPT for 1 to 1 payout
    S-->>A: Set USDC.e reserve
```

```mermaid
flowchart TD
    B["Buy CPT at 1 percent premium"]
    P["proposePrice YES is permissionless"]
    V["priceProposed only checks price == 1e18"]
    L["Undisputed liveness"]
    C["claim drains the Set"]
    B --> P --> V --> L --> C
    style V fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style C fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Snapshot CPT supply / buyers at proposal time**; ignore CPT minted after.
2. **Do not freeze on a bare YES.** Require a second signal (guardian, canonical event hash, or a whitelist of proposers).
3. **Shorter liveness + bonded watchers** for event-based queries.
4. Cap protection outstanding vs reserve; pause purchase while FROZEN.

---

## Fix

**Require Cozy governance to confirm a settled YES before the trigger pays out.** `UMATrigger.priceSettled`
no longer moves the trigger to TRIGGERED when the UMA request settles with YES (`1e18`): the market
stays FROZEN. A new function, `confirmAffirmativeAnswer(bool)`, callable only by the Cozy owner
(`manager.owner()`) and only once the request has settled YES, either triggers the market (and pays
the settlement reward, as the old callback did) or rejects the answer, which returns the market to
ACTIVE and resubmits the query, as after a NO answer. Nothing else changes: same storage layout and
immutables, the existing interface is untouched, and the same patch applies to both attacked
triggers (market 5 and market 0 run the same verified source).

```diff
     if (_answer == AFFIRMATIVE_ANSWER) {
-      uint256 _rewardBalance = rewardToken.balanceOf(address(this));
-      if (_rewardBalance > 0) rewardToken.safeTransfer(refundRecipient, _rewardBalance);
-      _updateTriggerState(MarketState.TRIGGERED);
+      // An undisputed YES only shows that nobody disputed the proposal in time.
+      // The market stays FROZEN until Cozy governance has checked that the event
+      // really happened (`confirmAffirmativeAnswer`).
     } else {
       // If the answer was not affirmative, i.e. "Yes, the protocol was hacked",
       // the trigger should return to the ACTIVE state. And we need to resubmit
```

```diff
     // If the request settled as a result of this call, trigger.state will have
     // been updated in the priceSettled callback.
+    return state;
+  }
+
+  /// @notice Cozy governance's check of a settled YES answer. If the queried event
+  /// really happened the market is triggered; otherwise it returns to ACTIVE and the
+  /// query is resubmitted, exactly as after a NO answer.
+  function confirmAffirmativeAnswer(bool _eventHappened) external returns (MarketState) {
+    if (msg.sender != manager.owner()) revert Unauthorized();
+    OptimisticOracleV2Interface.Request memory _umaRequest =
+      oracle.getRequest(address(this), queryIdentifier, requestTimestamp, bytes(query));
+    if (!_umaRequest.settled || _umaRequest.resolvedPrice != AFFIRMATIVE_ANSWER) revert Unsettleable();
+
+    if (_eventHappened) {
+      uint256 _rewardBalance = rewardToken.balanceOf(address(this));
+      if (_rewardBalance > 0) rewardToken.safeTransfer(refundRecipient, _rewardBalance);
+      return _updateTriggerState(MarketState.TRIGGERED);
+    }
+    _updateTriggerState(MarketState.ACTIVE);
+    _submitRequestToOracle();
+    emit QueryResubmitted();
     return state;
   }
 }
```

**Why it stops the exploit.** The attack never proves that Aave v2 or Curve was hacked. It only
relies on nobody disputing its own YES proposal for 432,000 s, after which `runProgrammaticCheck()`
settled the request and the old callback triggered the market. With the patch, that settlement
still happens, but both markets stay FROZEN, and the attacker cannot call `confirmAffirmativeAnswer`
(it reverts with `Unauthorized()`). TX2's `Set.claim()` therefore reverts with `InvalidState()`, and
the whole drain is rolled back. In the test the Set goes from 162,312.703663 USDC.e to
164,944.467846 USDC.e (the 2,631.76 USDC.e of premiums the attacker paid in TX1 stay in the Set),
and the attacker EOA's USDC.e balance stays at 7,520.680496.

**Provenance.** No Cozy post-mortem, fix commit or patched trigger redeploy was found. Cozy's public
response (per the [Nexus Mutual roundup](https://nexusmutual.io/blog/onchain-security-roundup-aug-31-sep-6))
was operational: the affected Sets were paused for deposits and purchases and a full account was
promised; Cozy attributed the loss to the unchallenged UMA answer rather than to a contract bug. The
code fix is ours. It implements remediation item 2 above (a second, guardian signal before payout).
A proposer allowlist in `priceProposed` would not hold, because `OptimisticOracleV2.proposePriceFor`
lets any caller name an arbitrary proposer. Snapshotting CPT at proposal time (item 1) would need a
change to the Set, whose logic contract is not verified. The patch requires confirmation for every
YES, including one upheld by a UMA DVM vote; that trades payout speed for safety on a market that
nobody watches.

**Verified with Foundry.** The patched source ([patch/src/UMATrigger.sol](patch/src/UMATrigger.sol))
is compiled with the on-chain contract's exact compiler settings (solc 0.8.16), immutables carried
over, and etched over both triggers at the fork block
([patch/runtime/](patch/runtime/0xeb6613fac35fed17c276e3fe45d67da67685f1ef.hex)).
[test/CozyFinance_patch.sol](test/CozyFinance_patch.sol) runs the same attack against both versions.
Like the PoC, it forks Optimism through the `optimism` RPC alias in `foundry.toml`:

```bash
_shared/run_poc.sh 2026-09-CozyFinance_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsSet` (control, original code) | PASS: both triggers TRIGGERED, Set drained 158,148.088467 USDC.e, attacker EOA +168,198.088467 USDC.e |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: TX2 reverts with `InvalidState()`; after settlement both markets stay FROZEN; the attacker's `confirmAffirmativeAnswer(true)` reverts with `Unauthorized()`; Set keeps 164,944.467846 USDC.e, attacker EOA unchanged at 7,520.680496 |
| `test_patched_confirmedEventStillPaysOut` (functionality) | PASS: confirming before settlement reverts with `Unsettleable()`; after the owner confirms, both markets are TRIGGERED and the protection pays out 160,779.852650 USDC.e |
| `test_patched_rejectedYesReactivatesMarkets` (functionality) | PASS: the owner's rejection returns trigger and Set market 5 to ACTIVE and resubmits the query with a new request timestamp |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed triggers. "Go to the fix" stops in `priceSettled`, where the settled
fake YES no longer triggers the market; the replay then reverts at `claim()`.

---

## How to reproduce

```bash
_shared/run_poc.sh 2026-09-CozyFinance_exp --mt testExploit -vvvvv
```

Optimism fork. Expected: `[PASS] testExploit()` with Set drained > 150,000 USDC.e.

---

*Reference: https://x.com/SlowMist_Team/status/2096881310237426062*
