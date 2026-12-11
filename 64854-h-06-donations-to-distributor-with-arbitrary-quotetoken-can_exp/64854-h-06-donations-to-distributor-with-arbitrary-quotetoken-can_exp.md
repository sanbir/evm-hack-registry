# GTE — Distributor addRewards with fake quoteToken drains real rewards

> **Vulnerability classes:** missing-validation · direct-drain · reward-theft

> **Reproduction:** self-contained Foundry PoC with only `forge-std`.
> Full trace: [output.txt](output.txt). PoC:
> [test/64854-h-06-donations-to-distributor-with-arbitrary-quotetoken-can_exp.sol](test/64854-h-06-donations-to-distributor-with-arbitrary-quotetoken-can_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64854-h-06-donations-to-distributor-with-arbitrary-quotetoken-can.md -->
<!-- date: 2025-08 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `has/github` · `has/poc` · `severity/high` · `sector/dex` · `sector/launchpad` · genome: `direct-drain` · `reward-theft` · `reward-accounting`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — inflate quote rewards with fake token; claim real quote |
| **Protocol** | [GTE](https://code4rena.com/reports/2025-08-gte-perps-and-launchpad) |
| **Vulnerable code** | `Distributor.addRewards` |
| **Bug class** | Missing quoteAsset validation |
| **Finding** | Code4rena 2025-08 GTE · #64854 · H-06 · newspacexyz |
| **Report** | [Code4rena report](https://code4rena.com/reports/2025-08-gte-perps-and-launchpad) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/64854-h-06-donations-to-distributor-with-arbitrary-quotetoken-can.md) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `addRewards(launch, fake, 0, amount)` accepts any token1.
2. Fake `transferFrom` succeeds; `pendingQuoteRewards` inflates.
3. Claims pay the **registered** real quote token.
4. HARM: attacker with stake drains real USDC rewards.

---

## The vulnerable code

```solidity
if (quoteAssetAmount > 0) {
    rs.addQuoteRewards(launchAsset, quoteAsset, quoteAssetAmount); // @> VULN: quoteAsset unvalidated
    quoteAsset.safeTransferFrom(msg.sender, address(this), uint256(quoteAssetAmount));
}
```

**Fix:** require provided quote equals the pool's registered `quoteAsset`.

---

## Root cause

Accounting updates use the caller-supplied quote address; payouts use storage `rs.quoteAsset`.

---

## Preconditions

- Existing reward pool with stakers and real quote inventory.
- Attacker holds some shares.

---

## Attack walkthrough

1. Stake a small share.
2. `addRewards` with malicious token1 and large amount1.
3. `claimRewards` → receive real quote.

---

## Diagrams

```mermaid
flowchart TD
  A["addRewards launch + fake quote"] --> B["pendingQuoteRewards inflated"]
  B --> C["claimRewards"]
  C --> D["Real quote paid out"]
```

---

## Impact

Theft of distributor quote balances; can brick further claims for honest stakers.

---

## Fix

**Reject reward donations in any quote token other than the pool's registered one.** Right
after `addRewards` resolves the reward pool (and the token order), it now checks that the quote
side of the call is the pool's registered `quoteAsset`. The launch side is already pinned by
the pool lookup, so both sides of a donation are now validated. Two comments that described the
bug are reworded in place; no line moves, and the storage layout and interface are unchanged.

```diff
         if (token0 != launchAsset) {
             (launchAsset_, quoteAsset_, launchAssetAmount, quoteAssetAmount) = (token1, token0, amount1, amount0);
         }
-
+        if (quoteAsset_ != quoteAsset) revert("InvalidQuoteAsset"); // FIX: only the registered quote
         if (totalShares == 0) revert("NoSharesToIncentivize");
 
         if (launchAssetAmount > 0) {
             // not used in this PoC
             launchAssetAmount;
         }
 
         if (quoteAssetAmount > 0) {
-            // @> VULN: no validation that quoteAsset_ == registered quoteAsset
+            // quoteAsset_ is the registered quoteAsset here (checked after the pool lookup)
             pendingQuoteRewards += quoteAssetAmount;
             totalPending[quoteAsset_] += quoteAssetAmount;
-            // pulls from msg.sender on the PROVIDED quoteAsset_ (may be a fake token)
+            // pulls from msg.sender on the PROVIDED quoteAsset_ (only the registered quote reaches here)
             require(MockERC20(quoteAsset_).transferFrom(msg.sender, address(this), uint256(quoteAssetAmount)), "tf");
-            // FIX: require(quoteAsset_ == quoteAsset, "bad quote");
+            // (the FIX check above runs before any reward accounting)
         }
```

**Why it stops the exploit.** The attack needs `addRewards(launch, FakeQuote, 0, 10_000e18)` to
raise `pendingQuoteRewards` without any real USDC coming in. With the fix that call reverts with
`InvalidQuoteAsset` before any accounting, so the reward index is never inflated and the claim
has nothing to pay. In the PoC the whole `run()` reverts: the attacker gets 0 USDC instead of
5,000. Putting the fake token on the `token0` side does not help either; after the order swap it
is still the quote side and is rejected the same way. Donations in the real quote token work as
before, in either token order.

**Provenance.** The Code4rena report's recommended mitigation is to validate both the launch
asset and the quote asset in `addRewards`. The report shows no sponsor fix commit or mitigation
review for this finding, so the patch implements that recommendation: the quote-side check is
the missing half, against the pool's registered quote (`rs.quoteAsset` in GTE's code).

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64854-h-06-donations-to-distributor-with-arbitrary-quotetoken-can.sol](patch/src/test/64854-h-06-donations-to-distributor-with-arbitrary-quotetoken-can.sol);
[test/64854-h-06-donations-to-distributor-with-arbitrary-quotetoken-can_patch.sol](test/64854-h-06-donations-to-distributor-with-arbitrary-quotetoken-can_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the attacker claims 5,000 real USDC (`stolen` = 5e21) after donating only the fake token |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `InvalidQuoteAsset`; nothing stolen, no rewards booked; replayed step by step with 10,000 USDC in the pool, the fake donation is rejected in both token orders, the attacker's claim pays 0 and the distributor keeps all 10,000 |
| `test_patched_realQuoteRewardsStillDistributed` (functionality) | PASS: two 4,000 USDC donations (both token orders) are pulled and paid pro rata, 2,000 to a 100-share staker and 6,000 to a 300-share staker |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Distributor. "Go to the fix" stops on the new quote-token check in
`addRewards`, where the fake-token donation now reverts.

---

## Sources

- AuditVault: https://github.com/Auditware/AuditVault/blob/main/findings/64854-h-06-donations-to-distributor-with-arbitrary-quotetoken-can.md
- Report: https://code4rena.com/reports/2025-08-gte-perps-and-launchpad
- Repo@commit: https://github.com/code-423n4/2025-08-gte-perps/blob/f43e1eedb65e7e0327cfaf4d7608a37d85d2fae7/contracts/launchpad/Distributor.sol#L106-L132
