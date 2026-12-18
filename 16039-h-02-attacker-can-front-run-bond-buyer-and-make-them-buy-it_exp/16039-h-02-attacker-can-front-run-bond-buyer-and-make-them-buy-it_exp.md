# [H-02] Attacker can front-run a MuteBond buyer and lower their payout

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/16039-h-02-attacker-can-front-run-bond-buyer-and-make-them-buy-it.md -->

**Protocol:** Mute.io — bond sale (Code4rena `2023-03-mute`)
**Vulnerable file:** `contracts/bonds/MuteBond.sol` @ `4d8b13add2907b17ac14627cfa04e0c3cc9a2bed`
**Source finding:** AuditVault `#16039`, reporter 0xA5DF.

## Root cause

`MuteBond` prices a bond as a function of the time elapsed in the current epoch:

```solidity
function bondPrice() public view returns (uint) {
    uint timeElapsed = block.timestamp - epochStart;   // grows through the epoch
    uint priceDelta  = maxPrice - startPrice;
    if (timeElapsed > epochDuration) timeElapsed = epochDuration;
    return timeElapsed.mul(priceDelta).div(epochDuration).add(startPrice);
}
```

`bondPrice()` is the **payout-per-LP** the buyer receives (a *higher* price is *better* for
the buyer). After every purchase, `deposit()` advances `epochStart` forward by ~5% of the
elapsed time:

```solidity
uint timeElapsed = block.timestamp - epochStart;
epochStart = epochStart.add(timeElapsed.mul(5).div(100));   // <-- lowers the price for the NEXT buyer
```

Advancing `epochStart` shrinks `timeElapsed` for the next `bondPrice()`, so **each purchase
lowers the price for the following buyer**. Crucially, `deposit(value, depositor, max_buy)`
takes **no minimum-payout / minimum-price argument** — the buyer cannot bound what they
receive. An attacker (or simply another buyer, or an owner config change) can therefore
front-run a victim's `deposit` with a burst of minimum-size purchases and force the victim's
transaction to settle at a materially lower price.

## Exploit walkthrough (real numbers)

Deployment matches `test/bonds.ts`: `startPrice = 100e18`, `maxPrice = 200e18`, one 7-day
epoch, `maxPayout = 1_000_000e18`.

1. One epoch elapses, so `bondPrice()` reaches its max, `200e18`. The victim broadcasts a
   `deposit(10e18, victim, false)` expecting `payoutFor(10e18) = 2000e18` MUTE.
2. The attacker front-runs with **20 minimum-size purchases** (`payout` just above the
   `0.01e18` floor, `value ≈ 1e14` LP each). Every purchase runs the audited
   `epochStart += 5% * timeElapsed`, so after 20 buys `timeElapsed = 7d * 0.95^20 ≈ 0.3585 * 7d`.
3. `bondPrice()` is now `0.3585 * (200-100) + 100 = 135.85e18` — about **68% of the 200 the
   victim quoted (a ~32% reduction)**.
4. The victim's `deposit` settles at `135.85e18`, paying **`1358.5e18` MUTE** instead of the
   `2000e18` they expected. The shortfall is measured on-chain through the real `dMute`
   accounting: `dMute.GetUnderlyingTokens(victim) == 1358.5e18`.

**Harm:** the victim loses **`641.5e18` MUTE (~32%)** of their intended payout. This is a
buyer loss (no direct attacker extraction), exactly the impact class described in the report.

```
expected price (max)         : 200.000000000000000000
actual price after front-run : 135.849537037037037037
expected payout (MUTE)       : 2000.000000000000000000
victim payout   (MUTE)       : 1358.495370370370370370
victim payout LOSS (MUTE)    :  641.504629629629629630
```

## What is deployed (no mocks on the exploit path)

The registry test deploys the **real audited stack**, unmodified, compiled from the pinned
commit:

- `MuteBond` (vulnerable) — `contracts/bonds/MuteBond.sol`
- `BondTreasury` (whitelist + payout gate) — `contracts/bonds/BondTreasury.sol`
- `dMute` + `dSoulBound` (payout lock / accounting) — `contracts/dao/dMute.sol`, `dSoulBound.sol`
  (with OpenZeppelin 4.8.1 `EIP712`/`ECDSA`/`Strings`/`Math`, the versions the repo pins)
- `ERC20Default` (real MUTE / LP tokens) — `contracts/test/ERC20Default.sol`

The victim's reduced payout is proven through the real `dMute` lock accounting, not a stub.

```mermaid
sequenceDiagram
    participant A as Attacker
    participant B as MuteBond (vulnerable)
    participant T as BondTreasury
    participant D as dMute
    participant V as Victim
    Note over B: epoch elapsed -> bondPrice = 200 (max)<br/>victim expects payoutFor(10 LP) = 2000 MUTE
    loop 20x minimum-size front-run buys
        A->>B: deposit(minValue, attacker, false)
        B->>T: sendPayoutTokens(payout)
        B->>D: LockTo(payout, 7d, attacker)
        Note over B: epochStart += 5% * timeElapsed<br/>-> bondPrice drops
    end
    Note over B: bondPrice now ~135.85 (~68% of 200)
    V->>B: deposit(10 LP, victim, false)
    B->>T: sendPayoutTokens(1358.5)
    B->>D: LockTo(1358.5, 7d, victim)
    Note over V,D: victim underlying = 1358.5 MUTE<br/>LOSS = 641.5 MUTE (~32%)
```

## Fix

**Let the bond buyer set a minimum payout and revert below it.** `deposit` gets a `min_payout`
parameter and reverts with `Bond payout below minimum` when the payout it computed (after the
`max_buy` branch) is lower. Pricing, the ~5% `epochStart` adjustment, the storage layout and the
other functions are unchanged. The patch is applied to the PoC's single-file copy of `MuteBond`
(the Playground source); the audited `src/mute/bonds/MuteBond.sol` used by the control test is left
as it was.

```diff
-    function deposit(uint value, address _depositor, bool max_buy) external returns (uint) {
+    function deposit(uint value, address _depositor, bool max_buy, uint min_payout) external returns (uint) {
         uint payout = payoutFor(value);
         if (max_buy == true) {
             value = maxPurchaseAmount();
@@
             require(payout <= maxPayout, "Bond too large");
             require(payout <= maxDeposit(), "Deposit too large");
         }
+        require(payout >= min_payout, "Bond payout below minimum"); // FIX: the buyer bounds the payout it accepts
 
         totalDebt = totalDebt.add(value);
         totalPayoutGiven = totalPayoutGiven.add(payout);
@@
         epochStart = epochStart.add(timeElapsed.mul(5).div(100)); // @> VULN: front-run purchases move epochStart and lower later payouts
-        // FIX: accept a minimum-payout/price argument in deposit and revert if the realised payout is below it.
         if (epochStart >= clock)
             epochStart = clock;
```

The patched copy of the PoC's `Exploit` still sends the same `deposit(uint256,address,bool)`
calldata. It goes through a one-function interface (`IMuteBondV1`, declared at the end of the file),
because the patched bond no longer declares that function:

```diff
-            bond.deposit(minPurchaseValue, address(this), false);
+            IMuteBondV1(address(bond)).deposit(minPurchaseValue, address(this), false);
@@
-        victimPayout = bond.deposit(VICTIM_VALUE, VICTIM, false);
+        victimPayout = IMuteBondV1(address(bond)).deposit(VICTIM_VALUE, VICTIM, false);
```

**Why it stops the exploit.** The attack works because the victim's `deposit` accepts whatever
payout the bond computes when it executes. With the fix the victim signs its quote into the call:
2,000 MUTE for 10 LP, or 1,980 MUTE with 1% slippage. The twenty minimum-size front-run purchases
still move `epochStart` and drag `bondPrice()` from 200 to 135.85, but the victim's deposit would
now pay only 1,358.5 MUTE, below its floor, so it reverts and the victim keeps its 10 LP. The
three-argument entry point without a floor is gone, so the unchanged `Exploit` reverts at its first
front-run purchase and `run()` reverts with it: nothing is bonded, `epochStart` never moves and the
victim is never filled.

**Provenance.** Code4rena recommended exactly this: "Add a min payout parameter so that users can
specify the expected payout", reverting when the actual payout is lower
([report](https://code4rena.com/reports/2023-03-mute), H-02, issue #24); the sponsor confirmed the
issue. No fix commit, mitigation review or fixed redeploy was found, so the patch implements the
recommendation. The check sits after the `max_buy` branch, so it bounds the payout on both paths.
The ~5% `epochStart` adjustment is the sponsor's intended demand mechanism (issue #9) and is not
removed.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/16039-h-02-attacker-can-front-run-bond-buyer-and-make-them-buy-it.sol](patch/src/test/16039-h-02-attacker-can-front-run-bond-buyer-and-make-them-buy-it.sol);
[test/16039-h-02-attacker-can-front-run-bond-buyer-and-make-them-buy-it_patch.sol](test/16039-h-02-attacker-can-front-run-bond-buyer-and-make-them-buy-it_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `testRealMuteBondFrontRunLowersVictimPayout` (control, original audited code) | PASS: price 200 → 135.85 after 20 front-run buys; victim paid 1,358.5 MUTE instead of 2,000 (loss 641.5) |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts at the first front-run purchase; no LP bonded, no MUTE paid out, `epochStart` unchanged, victim's dMute underlying 0 |
| `test_patched_frontRunVictimDepositRevertsBelowMinPayout` | PASS: victim's `min_payout` is 1,980 MUTE; after 20 front-run buys (price 135.85, payout 1,358.5) its deposit reverts with `Bond payout below minimum` and it keeps its LP |
| `test_patched_depositWithMinPayoutStillWorks` | PASS: a buyer passing its quote gets 2,000 MUTE locked in dMute; the next buyer gets its own fresh 1,950 MUTE quote |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed bond. "Go to the fix" stops on the first front-run purchase, which now
reverts.

## Reproduce

```bash
_shared/run-poc/run_poc.sh 16039-h-02-attacker-can-front-run-bond-buyer-and-make-them-buy-it_exp -vvvvv
```

Expected: `[PASS] testRealMuteBondFrontRunLowersVictimPayout()`.

## Mitigation

Add a minimum-payout (or minimum-price) parameter to `deposit()` and revert when the realised
payout is below it, so a front-run cannot silently degrade the buyer's terms.

Sources: [MuteBond audited source](https://github.com/code-423n4/2023-03-mute/blob/4d8b13add2907b17ac14627cfa04e0c3cc9a2bed/contracts/bonds/MuteBond.sol), [AuditVault finding #16039](https://github.com/Auditware/AuditVault/blob/main/findings/16039-h-02-attacker-can-front-run-bond-buyer-and-make-them-buy-it.md).
