# Early Armada redeemers take Carol's 300,000 USDC because her unclaimed ARM is dropped from the denominator

> **Vulnerability classes:** vuln/logic/wrong-condition · vuln/logic/reward-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65988-armadaredemptioncirculatingsupply-excludes-entitled-but-uncl.md -->
<!-- date: 2026-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Carol is paid 0 instead of 300,000 USDC. Alice and Bob each receive 250,000 USDC |
| **Vulnerable contract** | `ArmadaRedemption.circulatingSupply` |
| **Attacker EOA** | `0x0000000000000000000000000000000000065988` (early redeemers) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2026-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Redemption denominator excludes entitled-but-unclaimed ARM |

## TL;DR

`circulatingSupply` subtracts the entire `RevenueLock` balance, including ARM that is already entitled to Carol and only waiting on `release`. The denominator is 1.2M instead of 3M. Alice and Bob redeem 600,000 ARM each and take 250,000 USDC each, emptying a 500,000 USDC treasury. Carol then releases 1.8M ARM and her redeem reverts. Counting her entitled ARM in the denominator pays her 300,000 USDC and limits Alice and Bob to 100,000 each.

## Background

Cyfrin's May 2026 Armada crowdfund and governance review. After wind-down, holders redeem ARM against treasury assets. The spec says crowdfund participants and revenue-lock beneficiaries can still claim and then redeem. The on-chain denominator treats their still-unclaimed ARM as if it were not in circulation.

## The vulnerable code

```solidity
function circulatingSupply() public returns (uint256 supply) {
    // @> VULN: the full RevenueLock balance is subtracted, including ARM already entitled to a user who has not released
    supply = arm.totalSupply() - arm.balanceOf(treasury) - arm.balanceOf(revenueLock) - arm.balanceOf(crowdfund)
        - arm.balanceOf(address(this));
    lastSupply = supply;
}
```

Carol's 1.8M ARM sits in `RevenueLock` because her milestone was met and she has not called `release`. Subtracting that balance shrinks the denominator from 3M eligible ARM to 1.2M.

## Root cause

Entitled ARM is already owed to a named user. Treating the lock contract's whole balance as non-circulating lets whoever redeems first consume the treasury against too small a base.

## Preconditions

- Wind-down has opened redemption. This run does not warp time. The delay has already elapsed.
- Treasury assets are 500,000 USDC.
- Alice and Bob each hold 600,000 ARM. Carol is entitled to 1.8M ARM that is still in the lock.
- `release` and `redeem` are both callable. No admin key is required to redeem.

## Attack walkthrough

1. `circulatingSupply` returns 1.2M because Carol's 1.8M is subtracted.
2. Alice redeems 600,000 ARM and is paid 250,000 USDC. Her fair share was 100,000.
3. Bob redeems 600,000 ARM and is paid the other 250,000 USDC.
4. The treasury balance is 0.
5. `RevenueLock` releases Carol's 1.8M ARM. Her redeem reverts with no assets available.
6. The control leaves her entitled ARM in the denominator. Alice and Bob get 100,000 USDC each and Carol gets 300,000.

## Diagrams

```mermaid
flowchart TD
    A["Carol is entitled to 1.8M ARM still sitting in RevenueLock"] --> B["circulatingSupply subtracts the whole lock balance"]
    B --> C["VULN: the denominator is 1.2M instead of 3M"]
    C --> D["Alice and Bob each redeem 600,000 ARM"]
    D --> E["They take 250,000 USDC each and the treasury is empty"]
    E --> F["Carol releases and her redeem reverts. She is paid 0"]
    B --> G["Control keeps her entitled ARM in the denominator"]
    G --> H["Control pays Carol 300,000 USDC and the early holders 100,000 each"]
```

## Impact

Carol loses her entire 300,000 USDC treasury share, 60 percent of the 500,000 USDC pool. Alice and Bob each receive 150,000 USDC more than the pro-rata amount. The control pays the three shares as 100,000, 100,000, and 300,000 and leaves the redemption contract empty.

## Remediation

Do not subtract ARM that is already entitled to a beneficiary. Subtract only the unentitled residue of `RevenueLock` and `ArmadaCrowdfund`, or count a pending release and claim as circulating until the user redeems.

## Fix

**Subtract only RevenueLock's locked ARM from the redemption denominator.** `circulatingSupply`
subtracts `lockedAtWindDown()`, the lock's unvested ARM, instead of `arm.balanceOf(revenueLock)`.
The model's lock (`Holder`) gains that view. Nothing else changes: the redemption contract's
storage layout, `redeem` and the payout formula are as before. This is the RevenueLock half of the
fix Armada shipped ([commit d188e7b](https://github.com/ship-armada/armada-poc/commit/d188e7b64dd965e5b984632fe55802656161b7f5)).

```diff
     function circulatingSupply() public returns (uint256 supply) {
-        // @> VULN: the full RevenueLock balance is subtracted, including ARM already entitled to a user who has not released
-        supply = arm.totalSupply() - arm.balanceOf(treasury) - arm.balanceOf(revenueLock) - arm.balanceOf(crowdfund)
+        // FIX: subtract only RevenueLock's locked (unvested) ARM; entitled ARM awaiting release() stays circulating
+        supply = arm.totalSupply() - arm.balanceOf(treasury) - IRevenueLockRedemption(revenueLock).lockedAtWindDown() - arm.balanceOf(crowdfund)
             - arm.balanceOf(address(this));
         lastSupply = supply;
     }
 
 contract Holder {
+    // FIX: the lock reports its locked (unvested) ARM. ARM already entitled to a beneficiary is not part of it.
+    uint256 public lockedAtWindDown;
+    address private immutable deployer = msg.sender;
+
+    function setLocked(uint256 amount) external {
+        require(msg.sender == deployer, "lock: not deployer");
+        lockedAtWindDown = amount;
+    }
+
     function push(Token t, address to, uint256 amount) external {
 
+// FIX: the redemption contract reads the lock's locked portion (Armada added RevenueLock.lockedAtWindDown()).
+interface IRevenueLockRedemption {
+    function lockedAtWindDown() external view returns (uint256);
+}
```

**Why it stops the exploit.** The attack relies on the denominator dropping Carol's 1.8M ARM
while it waits in the lock. Her milestone was met, so none of it is locked, and the patched
denominator is 12M - 7.8M treasury - 0 locked - 1.2M crowdfund = 3M instead of 1.2M. Alice and Bob
each get 100,000 USDC. Carol's later release does not change the denominator, and her redeem pays
her 300,000 USDC. The PoC's `run()` checks that it saw the 1.2M denominator, so it reverts with
`denom` and is rolled back: the early holders keep no USDC and the redemption contract keeps all
500,000.

**Provenance.** Armada fixed the finding in commits
[d188e7b](https://github.com/ship-armada/armada-poc/commit/d188e7b64dd965e5b984632fe55802656161b7f5)
and [f130397](https://github.com/ship-armada/armada-poc/commit/f1303976135390acdef1f0683646363f796780d7).
`circulatingSupply` now subtracts `RevenueLock.lockedAtWindDown()`, the unvested part of the
allocation, frozen at wind-down. It also subtracts only the crowdfund's unsold residue
(`balanceOf(crowdfund) - armStillOwed()`) instead of its whole balance. This PoC models the
RevenueLock variant, so the patch applies the RevenueLock half. In Armada, `lockedAtWindDown()`
is derived from the revenue milestones. In the model, the lock's deployer sets it as a stand-in
for that math. It is 0 here because Carol's milestone was met. The model's crowdfund is a plain
address whose 1.2M ARM nobody is entitled to, so subtracting its balance is still correct here.
The `armStillOwed()` half is left out.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65988-armadaredemptioncirculatingsupply-excludes-entitled-but-uncl.sol](patch/src/test/65988-armadaredemptioncirculatingsupply-excludes-entitled-but-uncl.sol);
[test/65988-armadaredemptioncirculatingsupply-excludes-entitled-but-uncl_patch.sol](test/65988-armadaredemptioncirculatingsupply-excludes-entitled-but-uncl_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_early_redeemers_take_carols_share` (control, original code) | PASS: Alice and Bob get 250,000 USDC each, Carol 0 and her redeem reverts |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `denom` and the treasury keeps 500,000 USDC. The same redemption sequence then pays Alice 100,000, Bob 100,000 and Carol 300,000 USDC |
| `test_patched_lockedArmExcludedAndReleaseInvariant` (functionality) | PASS: with 900,000 ARM still locked, the denominator is 2.1M. Releasing Carol's vested 900,000 ARM does not change it. Payouts are 142,857.142857 / 142,857.142857 / 214,285.714286 USDC |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed redemption contract. "Go to the fix" stops on the denominator
line, which now returns 3M.

## How to reproduce

```bash
cd 65988-armadaredemptioncirculatingsupply-excludes-entitled-but-uncl_exp
forge test -vv
```

`test_exploit_early_redeemers_take_carols_share` asserts Alice and Bob receive 250,000 USDC each and Carol receives 0. `test_control_entitled_arm_stays_in_the_denominator` asserts the fair 100,000 / 100,000 / 300,000 split. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/65988-armadaredemptioncirculatingsupply-excludes-entitled-but-uncl.md
- Cyfrin report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-05-13-cyfrin-armada-crowdfund-governance-v2.0.md
