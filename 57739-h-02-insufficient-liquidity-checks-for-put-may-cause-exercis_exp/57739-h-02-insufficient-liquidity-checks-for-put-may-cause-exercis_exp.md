# Hyperhyper: PUT liquidity check ignores the payout token

> **Vulnerability classes:** vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable code is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/Hyperhyper-security-review_2025-03-30.md -->

## Root cause

OperationalTreasury._checkEnoughLiquidity gates a PUT open on the TOTAL stablecoin value of the pool (availableStable = _getPoolValue(true,false), the USD sum of every listed stablecoin) instead of the balance of the specific payout token pos.buyToken. With poolAmount[USDC]=0 and poolAmount[USDXL]=3500e18 the pool looks solvent (3500 USD), so a USDC PUT with sizeUSD=3500e18 opens (0 + 3500e18 !> 3500e18) even though there is 0 USDC to ever pay it. When the holder exercises the now-$500-in-the-money PUT, _payout runs strg.ledger.state.poolAmount[pos.buyToken] -= pnl = (0 - 500e18) which underflows and reverts, so the position is permanently unexercisable and the holder's rightful 500e18 (USDC) payout is stranded.

```solidity
// Synthetic, self-contained reproduction of Hyperhyper finding 57739 (H-02):
// "Insufficient liquidity checks for `PUT` may cause exercise failures".
//
// Real audited source (the vulnerable lines are reproduced VERBATIM, the primary
// vulnerable line is marked @> VULN):
```

## Why it's exploitable here

OperationalTreasury._checkEnoughLiquidity gates a PUT open on the TOTAL stablecoin value of the pool (availableStable = _getPoolValue(true,false), the USD sum of every listed stablecoin) instead of the balance of the specific payout token pos.buyToken. With poolAmount[USDC]=0 and poolAmount[USDXL]=3500e18 the pool looks solvent (3500 USD), so a USDC PUT with sizeUSD=3500e18 opens (0 + 3500e18 !> 3500e18) even though there is 0 USDC to ever pay it. When the holder exercises the now-$500-in-the-money PUT, _payout runs strg.ledger.state.poolAmount[pos.buyToken] -= pnl = (0 - 500e18) which underflows and reverts, so the position is permanently unexercisable and the holder's rightful 500e18 (USDC) payout is stranded.

## Attack path

```mermaid
flowchart TD
  S0["Setup: position ledger id counter"]
  S1["Pool valued as total stablecoin USD"]
  S2["Liquidity gate checks the wrong balance"]
  S3["USDC PUT opens with zero USDC"]
  S4["Holder exercises the in-the-money PUT"]
  H["OperationalTreasury._checkEnoughLiquidity gates a PUT open o"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b82…`:

1. **L133** — Setup: position ledger id counter: Setup: the treasury tracks option positions in a ledger keyed by an incrementing id.
2. **L172** — Pool valued as total stablecoin USD: _getPoolValue sums the USD value of every listed stablecoin (here USDXL, 3500 USD), ignoring which token a position pays out in.
3. **L184** — Liquidity gate checks the wrong balance: Root cause: the open check gates on the pool's TOTAL stablecoin value, not on the balance of the PUT's specific payout token pos.buyToken.
4. **L190** — USDC PUT opens with zero USDC: A USDC PUT of size 3500 opens because 0 + 3500 is not > 3500 — yet poolAmount[USDC] is 0, so nothing can ever pay it.
5. **L206** — Holder exercises the in-the-money PUT: Later the holder exercises the now-$500-in-the-money PUT, expecting a 500 USDC payout.
6. **L213** — Payout path reproduced verbatim: The _payout and _doTransferOut logic here is byte-for-byte the finding's embedded source.
7. **L227** — Payout debits the empty USDC pool: _payout runs poolAmount[USDC] -= pnl = 0 - 500e18 against a pool that holds no USDC.
8. **L235** — Underflow bricks the position: That subtraction underflows and reverts, so the PUT is permanently unexercisable and the holder's 500e18 payout is stranded.

## Fix

**Check a PUT against its own payout token's balance, not only the total stablecoin value.**
`OperationalTreasury` now tracks the USD locked by open PUTs per payout token (`lockedPutUSD`,
a new mapping appended after the existing state), and `_checkEnoughLiquidity` also requires
`lockedPutUSD[buyToken] + sizeUSD` to fit in the pool's balance of `buyToken`. The original
total-value check stays, nothing else changes, and the existing storage is not moved.

```diff
     uint256 public nextId;
     mapping(uint256 => Position) public positions;
+    mapping(address => uint256) public lockedPutUSD; // FIX: USD locked by open PUTs, per payout token (appended state)
 
-    function _checkEnoughLiquidity(Position memory pos, uint256 availableStable, uint256 lockedUSD) internal pure {
+    function _checkEnoughLiquidity(Position memory pos, uint256 availableStable, uint256 lockedUSD, uint256 availableBuyToken, uint256 lockedBuyToken) internal pure {
         if (pos.opType == OptionType.CALL) {
             // --- SNIPPED in the finding (CALL branch; not the vulnerable path) ---
         } else if (pos.opType == OptionType.PUT) {
-            if (lockedUSD + pos.sizeUSD > availableStable) { // @> VULN: gates on TOTAL stablecoin value, not on pos.buyToken's balance -> a USDC PUT opens while poolAmount[USDC]==0
+            if (lockedUSD + pos.sizeUSD > availableStable) { // total stablecoin value: kept, but on its own it ignores which token pays out
                 revert NotEnoughLiquidityPut(pos.sizeUSD, availableStable, lockedUSD);
             }
+            if (lockedBuyToken + pos.sizeUSD > availableBuyToken) { // FIX: the payout token alone must cover every PUT that pays out in it
+                revert NotEnoughLiquidityPut(pos.sizeUSD, availableBuyToken, lockedBuyToken);
+            }
         }
     }
 
-        _checkEnoughLiquidity(pos, availableStable, strg.ledger.state.lockedUSD);
+        _checkEnoughLiquidity(pos, availableStable, strg.ledger.state.lockedUSD, (strg.ledger.state.poolAmount[buyToken] * assetPrice[buyToken]) / 1e8, lockedPutUSD[buyToken]);
 
         strg.ledger.state.lockedUSD += sizeUSD;
+        lockedPutUSD[buyToken] += sizeUSD; // FIX: lock the notional against the payout token too
```

**Why it stops the exploit.** The attack opens a USDC PUT of 3500e18 while the pool holds 0 USDC
and 3500 USDXL. The total-value check still passes (0 + 3500e18 is not above 3500e18), but the new
check compares 0 + 3500e18 with the pool's USDC value of 0, so `openPut` reverts
`NotEnoughLiquidityPut(3500e18, 0, 0)`. No position exists, so there is no later exercise whose
`poolAmount[USDC] -= pnl` underflows, and no 500e18 payout is stranded. PUTs whose payout token is
in the pool open and pay out as before.

**Provenance.** Pashov Audit Group's recommendation for this finding: track per-`buyToken` locked
amounts and validate them against the individual balances, both when a PUT is opened and in the
withdrawal-impact check. The report lists a fixes-review commit (`a4430e7` in
`Hyperhyperfi/protocol`), but that repository is not public, so the shipped change could not be
compared. The patch implements the open-side check. The reproduction has no LP withdrawal path
(the report's Scenario 2), so the matching withdrawal check has nothing to attach to here. Like
`lockedUSD` in this reduction, the new per-token lock is not released on exercise.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57739-h-02-insufficient-liquidity-checks-for-put-may-cause-exercis.sol](patch/src/test/57739-h-02-insufficient-liquidity-checks-for-put-may-cause-exercis.sol);
[test/57739-h-02-insufficient-liquidity-checks-for-put-may-cause-exercis_patch.sol](test/57739-h-02-insufficient-liquidity-checks-for-put-may-cause-exercis_patch.sol)
runs the same `Exploit` against it.

```bash
cd 57739-h-02-insufficient-liquidity-checks-for-put-may-cause-exercis_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_putUnexercisable_strandsPayout` (control, original code) | PASS: USDC PUT opens with 0 USDC in the pool, exercise reverts, 500e18 payout stranded |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts `NotEnoughLiquidityPut(3500e18, 0, 0)`; no PUT opened, `lockedUSD` 0, nothing stranded |
| `test_patched_fundedPutOpensAndPaysOut` (functionality) | PASS: with 3500 USDC in the pool the PUT opens and the exercise pays the holder 500 USDC |
| `test_patched_putLimitIsPerPayoutToken` (functionality) | PASS: in the attack's pool (0 USDC, 3500 USDXL) USDXL PUTs open up to 3500e18 and the next one is refused |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed treasury. "Go to the fix" stops on the new per-token check in
`_checkEnoughLiquidity`, just before `openPut` reverts.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 57739-h-02-insufficient-liquidity-checks-for-put-may-cause-exercis_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
