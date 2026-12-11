# Music Protocol: redeeming a removed artist still pays 1,000 RECORD

> **Vulnerability classes:** vuln/logic/reward-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/59402-redeeming-does-not-discount-tokens-of-removed-artists-leadin.md -->
<!-- date: 2024-02 -->


`redeem` calls `_calcSinceLastPosition` only while the artist is still verified. After `removeArtist`, a full redeem zeroes the user's stake and leaves `artistStake` at 1,000. A 2,000 RECORD pot split by stake therefore mints 1,000 RECORD to the removed artist. The still-verified artist, who also has 1,000 stake, should have received the whole pot.

```solidity
if (live) {
    _calcSinceLastPosition(artist, _stake[artist][user].amount, false);
}
if (!live) skippedRedeem += _stake[artist][user].amount; // @> VULN
```

## Diagrams

```mermaid
flowchart TD
    A["Two verified artists each have 1,000 stake"] --> B["Owner removes the first artist"]
    B --> C["Staker redeems the full 1,000"]
    C --> D["artistStake is not reduced because the artist is not verified"]
    D --> E["getReward splits a 2,000 RECORD pot by the stale stake"]
    E --> F["Removed artist is minted 1,000 RECORD"]
```

## Impact

The removed artist receives 1,000 RECORD. Their `artistStake` is still 1,000. The fixed redeem subtracts the stake even after removal, so that artist is minted 0 and the active artist receives the full 2,000 RECORD.

## PoC

```bash
cd 59402-redeeming-does-not-discount-tokens-of-removed-artists-leadin_exp
forge test -vv
```

## Fix

**Discount the redeemed stake whether or not the artist is still verified.** `redeem()` now
calls `_calcSinceLastPosition(artist, amount, false)` unconditionally. The `if (live)` branch,
the unused `live` local and the `skippedRedeem` bookkeeping line it fed are gone; the
`skippedRedeem` state variable stays, so the storage layout and the interface are unchanged.
This is the `redeem` change Music Protocol shipped in
[record-token commit 992783e](https://github.com/Music-Protocol/record-token/commit/992783e5724f7ee97a84004f8d556960dfbc9e0f).

```diff
     function redeem(address artist, address user) external {
-        bool live = _verifiedArtists[artist];
-        // verified artists are discounted; removed artists are not
-        if (live) {
-            _calcSinceLastPosition(artist, _stake[artist][user].amount, false);
-        }
-        if (!live) skippedRedeem += _stake[artist][user].amount; // @> VULN:
+        // FIX: the redeemed stake is discounted whether or not the artist is still verified
+        _calcSinceLastPosition(artist, _stake[artist][user].amount, false);
         _stake[artist][user].amount = 0;
     }
```

**Why it stops the exploit.** The inflated payout needs the removed artist's `artistStake` to
stay at 1,000 after the staker has redeemed. With the fix the redeem subtracts the 1,000 even
though `removeArtist` has cleared the verified flag, so the stake is 0. The run's check that the
stake was not discounted (`require(staking.artistStake(REMOVED) == STAKE)`) reverts with
`not discounted`, `getReward` is never reached and the removed artist is minted 0 RECORD.
Replaying the same steps on the patched contract and calling `getReward` for both artists mints
0 RECORD to the removed artist and the full 2,000 RECORD to the active one.

**Provenance.** Quantstamp recommended deducting redeemed amounts regardless of the artist's
status, and checking that the artist is verified in `increaseAmountStaked()`, `extendStake()`
and for `newArtist` in `changeArtistStaked()`. Music Protocol's fix commit drops the verified
check around `_calcSinceLastPosition` in `redeem()`, adds `onlyVerifiedArtist` to
`increaseAmountStaked()` and `extendStake()`, claims the artist's reward before clearing the
verified flag, and stops reward accrual while an artist is unverified. The PoC models only the
stake, removal, redeem and reward paths, so the patch applies the `redeem()` part of that commit.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/59402-redeeming-does-not-discount-tokens-of-removed-artists-leadin.sol](patch/src/test/59402-redeeming-does-not-discount-tokens-of-removed-artists-leadin.sol);
[test/59402-redeeming-does-not-discount-tokens-of-removed-artists-leadin_patch.sol](test/59402-redeeming-does-not-discount-tokens-of-removed-artists-leadin_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_removed_artist_mints_1000` (control, original code) | PASS: removed artist's stake stays 1,000; it is minted 1,000 RECORD |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `not discounted`; replayed by hand, the removed artist's stake is 0 and `getReward` mints it 0 RECORD, the active artist 2,000 RECORD |
| `test_patched_redeemAndRewardsStillWork` (functionality) | PASS: redeeming from a verified artist removes only that staker's 400 of 1,000; a repeat redeem is a no-op; the pot splits 600/1,600; redeeming from a removed artist lowers its stake to 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed contract. "Go to the fix" stops on the `_calcSinceLastPosition` call
that now runs for the removed artist.
