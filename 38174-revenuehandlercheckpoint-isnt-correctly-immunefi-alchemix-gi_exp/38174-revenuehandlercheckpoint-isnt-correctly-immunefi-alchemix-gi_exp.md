# Alchemix — `RevenueHandler.checkpoint` isn't correct when `poolAdapter` is 0

> **Vulnerability classes:** vuln/accounting/double-counting · vuln/reward-calculation/wrong-amount · vuln/loss-of-funds/direct-drain

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/38174-revenuehandlercheckpoint-isnt-correctly-immunefi-alchemix-gi_exp.sol](test/38174-revenuehandlercheckpoint-isnt-correctly-immunefi-alchemix-gi_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/38174-revenuehandlercheckpoint-isnt-correctly-immunefi-alchemix-gi.md -->
<!-- date: 2023-11 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — three checkpoints with only one real deposit inflate a holder's claimable revenue to 3x the contract's actual balance |
| **Protocol** | [Alchemix](https://alchemix.fi) — `alchemix-v2-dao` (`RevenueHandler.sol`) |
| **Vulnerable code** | `RevenueHandler.checkpoint()` — the `poolAdapter == address(0)` (non-alchemic-token) branch |
| **Bug class** | Double-counting: the running balance is mistaken for newly-arrived revenue |
| **Finding** | Immunefi — Alchemix DAO · #38174 · reporter **jasonxiale** |
| **Report** | [alchemix-finance/alchemix-v2-dao — RewardsDistributor.sol / RevenueHandler.sol](https://github.com/alchemix-finance/alchemix-v2-dao/blob/main/src/RevenueHandler.sol) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/38174-revenuehandlercheckpoint-isnt-correctly-immunefi-alchemix-gi.md) |
| **Status** | Bug bounty finding — reported responsibly (not exploited on-chain). Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is a **bug-bounty finding**, not a historical on-chain incident. This finding
and [#38111](../38111-insolvency-in-revenuehandlersol-because-unclaimed-revenue-is_exp/38111-insolvency-in-revenuehandlersol-because-unclaimed-revenue-is_exp.md)
were reported independently against the exact same vulnerable line — this
reproduction matches jasonxiale's own three-checkpoint PoC output
(`1000, 2000, 3000`) exactly.

---

## TL;DR

1. `RevenueHandler.checkpoint()`, for a revenue token with `poolAdapter ==
   address(0)` (a plain, non-alchemic token like DAI), sets `amountReceived =
   thisBalance` and does `epochRevenues[currentEpoch][token] += amountReceived`.
2. `thisBalance` is `IERC20(token).balanceOf(address(this))` — the contract's
   **entire current balance**, not "revenue that arrived since the last checkpoint".
3. Any revenue recorded in an earlier epoch but not yet claimed is still part of
   that balance — so it gets recorded **again** every single checkpoint.
4. **Harm:** with exactly `1000 DAI` deposited once, three checkpoints (no new DAI
   ever arriving) push claimable revenue to `1000 → 2000 → 3000` — the contract
   only ever held `1000`.

---

## The vulnerable code

Verbatim, `RevenueHandler.checkpoint` (from the finding's own quoted lines):

```solidity
function checkpoint() public {
    // only run checkpoint() once per epoch
    if (block.timestamp >= currentEpoch + WEEK /* && initializer == address(0) */) {
        currentEpoch = (block.timestamp / WEEK) * WEEK;

        uint256 length = revenueTokens.length;
        for (uint256 i = 0; i < length; i++) {
            ...
@>          uint256 thisBalance = IERC20(token).balanceOf(address(this));

            // If poolAdapter is set, the revenue token is an alchemic-token
            if (tokenConfig.poolAdapter != address(0)) {
                ...
            } else {
                // If the revenue token doesn't have a poolAdapter, it is not an alchemic-token
@>              amountReceived = thisBalance;  // <<<--- thisBalance is IERC20(token).balanceOf(address(this))
@>              epochRevenues[currentEpoch][token] += amountReceived; // <<<--- += is used here
            }

            emit RevenueRealized(currentEpoch, token, tokenConfig.debtToken, amountReceived, treasuryAmt);
        }
    }
}
```

---

## Root cause

`amountReceived` is supposed to represent revenue that just arrived — the delta
since the previous checkpoint. Instead, for tokens with `poolAdapter ==
address(0)`, it is simply the contract's total balance at checkpoint time. As long
as any prior epoch's revenue sits unclaimed in the contract (the normal case between
consecutive epochs, since claiming is user-initiated), that balance is counted again
in full. Because `epochRevenues` accumulates via `+=` per epoch, and `claimable()`
sums across every recorded epoch, this repeats and compounds every checkpoint.

## Preconditions

- A revenue token is configured with `poolAdapter == address(0)` (a plain token,
  not an alchemic-token) — the exact case the original finding names.
- At least one prior epoch's revenue remains unclaimed when the next `checkpoint()`
  runs.

## Attack walkthrough

From [output.txt](output.txt), matching the finding's own reported log exactly:

1. `1000 DAI` is deposited into `RevenueHandler` once.
2. `checkpoint()` #1: `epochRevenues[e1][DAI] = 1000`. `claimable = 1000` (correct).
3. No new DAI ever arrives. `checkpoint()` #2: `thisBalance` is still `1000` —
   recorded again. `claimable = 2000`.
4. `checkpoint()` #3: `thisBalance` is still `1000` — recorded a third time.
   `claimable = 3000`.
5. **HARM:** the real DAI balance in the contract never left `1000`, but the
   position's claimable total is now `3000` — three times the real balance, a
   `2000 DAI` shortfall the contract has no way to honor.

## Diagrams

```mermaid
flowchart TD
    A["1000 DAI deposited once (poolAdapter == 0)"] --> B["checkpoint() #1: thisBalance = 1000 -> claimable = 1000"]
    B --> C["No new DAI ever arrives"]
    C --> D["checkpoint() #2: thisBalance STILL 1000 -> claimable = 2000"]
    D --> E["checkpoint() #3: thisBalance STILL 1000 -> claimable = 3000"]
    E --> F["Real DAI balance: 1000. Claimable: 3000. Shortfall: 2000"]
```

```mermaid
sequenceDiagram
    participant D as Depositor
    participant R as RevenueHandler
    D->>R: transfer 1000 DAI (once)
    R->>R: checkpoint() #1 -- epochRevenues[e1] += 1000
    Note over R: claimable == balance == 1000 (correct)
    R->>R: checkpoint() #2 -- epochRevenues[e2] += balanceOf(this) = 1000 AGAIN
    Note over R: claimable == 2000
    R->>R: checkpoint() #3 -- epochRevenues[e3] += balanceOf(this) = 1000 AGAIN
    Note over R: claimable == 3000, balance == 1000 -- 2000 DAI shortfall
```

## Remediation

Track the balance already accounted for as of the last checkpoint
(`lastCheckpointedBalance[token]`) and record only the delta —
`thisBalance - lastCheckpointedBalance[token]` — as `amountReceived`, then update
`lastCheckpointedBalance[token] = thisBalance`.

## Fix

**Record only the balance that arrived since the last checkpoint.** `checkpoint()` now records
`thisBalance - lastCheckpointedBalance[token]` as the epoch's revenue and then stores `thisBalance`
in a new `lastCheckpointedBalance` mapping, declared after `epochRevenues` (appended to the
storage layout). The external interface is unchanged apart from the new mapping's public getter.

```diff
     mapping(uint256 => mapping(address => uint256)) public epochRevenues;
-
+    mapping(address => uint256) public lastCheckpointedBalance; // FIX: balance already recorded as revenue
     constructor(address _token) {
...
             // poolAdapter == address(0): the revenue token is not an alchemic-token
-            uint256 amountReceived = thisBalance;
+            uint256 amountReceived = thisBalance - lastCheckpointedBalance[token]; // FIX: only what arrived since
 
-            // @> VULN: thisBalance is the WHOLE current balance -- it still contains
-            //          any revenue recorded (but unclaimed) in earlier epochs, so it
-            //          gets recorded AGAIN as if it were freshly-arrived revenue.
+            // FIX: revenue recorded in an earlier epoch but not yet claimed is still in
+            //      thisBalance; it is already counted in lastCheckpointedBalance, so
+            //      only the newly-arrived difference is recorded for this epoch.
             epochRevenues[currentEpoch][token] += amountReceived;
-            // FIX: amountReceived = thisBalance - lastCheckpointedBalance[token]; lastCheckpointedBalance[token] = thisBalance;
+            lastCheckpointedBalance[token] = thisBalance; // FIX: remember what has been recorded
```

**Why it stops the exploit.** The attack relies on the second and third checkpoints recording the
same unclaimed 1000 DAI again. With the fix the first checkpoint records 1000 and sets the tracker
to 1000; the second checkpoint computes `1000 - 1000 = 0`, so epoch 2's revenue is 0 and
`claimable` stays at 1000, equal to the real balance. `run()`'s check that claimable doubled to
2000 fails, and the call reverts with `harm not demonstrated: claimable should double after
checkpoint #2`. Revenue that really arrives between checkpoints is still recorded once.

**Provenance.** Derived. jasonxiale's report (Immunefi Alchemix Boost #31253) gives no fix, and
`alchemix-v2-dao` still has `amountReceived = thisBalance` in `RevenueHandler.checkpoint()` on
`main`; no public branch changes the file after 2024-04-16, before the May 2024 report, so there is
no shipped fix to copy.
A duplicate report of the same bug
([#31263](https://reports.immunefi.com/alchemix/31263-sc-critical-revenuehandlercheckpoint-counts-unclaimed-rewar...))
recommends recording only the newly received balance instead of the whole balance; the patch
implements that as a delta against the balance recorded at the previous checkpoint, as the
Remediation above describes. This reduction has no `claim()`: in the full contract `claim()` must
also subtract the amount paid out from `lastCheckpointedBalance[token]`, or the next checkpoint
would underflow once users have claimed.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/38174-revenuehandlercheckpoint-isnt-correctly-immunefi-alchemix-gi.sol](patch/src/test/38174-revenuehandlercheckpoint-isnt-correctly-immunefi-alchemix-gi.sol);
[test/38174-revenuehandlercheckpoint-isnt-correctly-immunefi-alchemix-gi_patch.sol](test/38174-revenuehandlercheckpoint-isnt-correctly-immunefi-alchemix-gi_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_threeCheckpointsTripleCountRevenue` (control, original code) | PASS: claimable 3000 DAI against a real balance of 1000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts at the harm check; replaying the three checkpoints records 1000, 0, 0, so claimable == balance == 1000 |
| `test_patched_newRevenueIsRecordedOnce` (functionality) | PASS: 1000 then 500 new DAI are recorded as 1000 and 500; claimable 1500 == balance 1500 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed handler. "Go to the fix" stops on the second checkpoint's
`amountReceived` line, which now records only the difference (0).

## How to reproduce

```bash
cd ~/RustroverProjects/audits/evm-hack-registry/38174-revenuehandlercheckpoint-isnt-correctly-immunefi-alchemix-gi_exp
forge test -vvv
# Fully local — no fork, no RPC, no anvil_state required.
# Expected: all 3 tests PASS:
#   test_exploit_threeCheckpointsTripleCountRevenue (full attack: 1000 -> 3000)
#   test_buggyHandler_progression1000_2000_3000     (isolates the exact progression)
#   test_control_newDepositIsCountedOnTopCorrectly   (control: bug persists alongside real deposits)
```

PoC source: [test/38174-revenuehandlercheckpoint-isnt-correctly-immunefi-alchemix-gi_exp.sol](test/38174-revenuehandlercheckpoint-isnt-correctly-immunefi-alchemix-gi_exp.sol)
— the verbatim vulnerable accounting plus a minimal `RevenueHandler` reduction and
the exact 3-checkpoint progression from the original PoC's log output.

> Note: `claimable()` is reduced to a single-holder-owns-100%-of-supply model (the
> real veALCX derives a proportional share per epoch) and the once-per-epoch guard
> is driven by an explicit scaffold flag rather than real `block.timestamp`/`WEEK`
> arithmetic (no time-warp cheatcodes) — out of scope for this reduction, but the
> vulnerable re-counting of `thisBalance` and its resulting shortfall are verbatim
> and faithful, reproducing the finding's own `1000, 2000, 3000` log output exactly.

---

*Reference: finding **#38174** by **jasonxiale** via [Immunefi](https://immunefi.com) against [alchemix-finance/alchemix-v2-dao](https://github.com/alchemix-finance/alchemix-v2-dao) · curated by [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/38174-revenuehandlercheckpoint-isnt-correctly-immunefi-alchemix-gi.md)*
