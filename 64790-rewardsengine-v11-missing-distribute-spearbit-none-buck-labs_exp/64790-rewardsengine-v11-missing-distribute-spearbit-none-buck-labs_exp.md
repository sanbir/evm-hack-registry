# Buck Labs RewardsEngine — V1.1 never distributes

> **Vulnerability classes:** vuln/logic/missing-check · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64790-rewardsengine-v11-missing-distribute-spearbit-none-buck-labs.md -->
<!-- date: 2026-01 -->

## Key info

| | |
|---|---|
| **Protocol** | Buck Labs |
| **Finding** | Spearbit, January 2026, AuditVault 64790 |
| **Vulnerable code** | `RewardsEngineV1_1.claimFor` (no `distribute`) |
| **Harm** | 1000 coupon tokens stay in the proxy. `claimFor` returns 0. The V1 control pays the user 1000. |
| **Chain** | local synthetic |

**AuditVault taxonomy:** lang/solidity · platform/spearbit · sector/account · severity/high · genome: upgradeable-contract · permanent · upgrade-safety

## TL;DR

The upgrade runbook calls `distribute(uint256)` after the RewardsEngine proxy moves to V1.1. The V1.1 implementation in the review is a standalone contract. It adds `claimFor` and `batchClaimFor` and does not inherit V1, so `distribute` is not on it. The call reverts. The 1000 coupon tokens that were funded into the proxy stay there, `pending` stays 1000, and `claimFor` returns 0. Keeping the V1 implementation, `distribute` credits the beneficiary and `claim` pays 1000.

## The vulnerable code

V1.1 as reviewed. The OpenZeppelin bases named in the report (`Initializable`, `AccessControlUpgradeable`, `PausableUpgradeable`, `MulticallUpgradeable`, `UUPSUpgradeable`) are omitted. The shape is the same: this contract is not a child of V1, and `distribute` is absent.

```solidity
function claimFor(address user, address recipient) external returns (uint256 amount) {
    amount = claimable[user]; // @> VULN: V1.1 has no distribute, so the coupon was never credited
    claimable[user] = 0;
    if (amount != 0) require(rewardToken.transfer(recipient, amount), "PAY");
    return amount;
}
```

V1, which the control keeps, does have the runbook entrypoint:

```solidity
function distribute(uint256 coupon) external {
    require(coupon > 0 && coupon <= pending, "COUPON");
    pending -= coupon;
    claimable[beneficiary] += coupon;
}
```

## Root cause

The migration treats V1.1 as a strict superset of V1. The implementation that was reviewed is not. After `upgradeTo`, the proxy's code no longer exposes `distribute(uint256)`. The coupon was already pulled into the proxy by `fund`, which only increases `pending`. Nothing moves `pending` into `claimable`, so the later claim reads zero.

## Preconditions

The proxy is upgraded to V1 first, so `initialize` and `fund` succeed and the proxy holds 1000 of the coupon token. `pending` is 1000 and `claimable` is 0. The proxy is then upgraded to V1.1. The beneficiary is the caller. No timestamp warp. The implementation pointer sits in the EIP-1967 slot so it does not collide with the reward storage.

## Attack walkthrough

1. Mint 1000 coupon tokens and approve the proxy.
2. Point the proxy at V1. Initialize it for the beneficiary and fund 1000. The tokens now sit on the proxy and `pending` is 1000.
3. Point the proxy at V1.1.
4. Call `distribute(1000)`, the exact runbook signature. The call returns failure. `pending` is still 1000.
5. `claimFor` reads `claimable[beneficiary]`, gets 0, and returns 0. The proxy balance is still 1000. The beneficiary's balance is 0.

The control stops after the fund, while the proxy still points at V1. `distribute(1000)` credits the beneficiary. `claim` transfers 1000 to that user and leaves the proxy at 0.

## Diagrams

```mermaid
flowchart TD
    A["Proxy is funded with 1000 coupon tokens on V1"] --> B["Upgrade points the proxy at standalone V1.1"]
    B --> C["Runbook calls distribute of 1000"]
    C --> D["Selector is missing and the call reverts"]
    D --> E["pending stays 1000 and claimable stays 0"]
    E --> F["claimFor returns 0"]
    F --> G["1000 tokens remain stuck in the proxy"]
```

## Impact

The beneficiary receives 0 of the 1000 coupon tokens. The full 1000 is stuck in the proxy until another upgrade restores `distribute` or some other payout path. That is the migration break the review describes: the distribution step cannot run, and the claim that follows pays nothing. The V1 control pays the same 1000 out.

## Remediation

Make V1.1 inherit the V1 implementation and add only `claimFor` and `batchClaimFor`, so `distribute(uint256)` is still present after the upgrade. Re-run the runbook, including `distribute`, against the upgraded proxy before shipping it. The control above is that V1 path.

## Fix

**Make RewardsEngine V1.1 inherit V1 so distribute survives the upgrade.** `RewardsEngineV1_1` now
extends `RewardsEngineV1` instead of only `RewardsStorage`. The proxy keeps `initialize`, `fund`,
`distribute` and `claim` after the upgrade and gains `claimFor` and `batchClaimFor`. The storage
layout does not change, because V1 declares no state beyond `RewardsStorage`. The new functions'
bodies are as before; the other changed lines are comments.

```diff
-/// @dev Standalone V1.1. No distribute. Same storage prefix as V1.
-contract RewardsEngineV1_1 is RewardsStorage {
+/// @dev V1.1 inherits V1 and only adds claimFor and batchClaimFor. Same storage layout as V1.
+contract RewardsEngineV1_1 is RewardsEngineV1 { // FIX: strict superset of V1, so distribute is still there
     function claimFor(address user, address recipient) external returns (uint256 amount) {
-        amount = claimable[user]; // @> VULN: V1.1 has no distribute, so the coupon was never credited
+        amount = claimable[user]; // credited by the inherited distribute
         claimable[user] = 0;
         if (amount != 0) require(rewardToken.transfer(recipient, amount), "PAY");
         return amount;
```

**Why it stops the exploit.** The harm comes from the runbook's `distribute(1000)` failing on the
upgraded proxy, which leaves the 1000 coupon in `pending` and `claimFor` paying 0. On the patched
V1.1 the selector resolves to the inherited `distribute`: `pending` drops to 0 and
`claimable[beneficiary]` becomes 1000. The PoC's `run()` requires that call to fail, so it now
reverts with `distribute still present` and nothing is left in the proxy. Running the same
sequence on the patched contracts without that check, `claimFor` pays the beneficiary 1000 and
the proxy ends with 0.

**Provenance.** Spearbit recommends making V1.1 a strict superset of V1 by inheriting the full V1
implementation and adding only the batch claim functions. Buck Labs fixed it in commit `22968a5`
and Cantina verified that `RewardsEngineV1_1` is now a strict superset of V1 and includes
`distribute` ([Spearbit review](https://github.com/spearbit/portfolio/blob/master/pdfs/Buck-Labs-Spearbit-Security-Review-January-2026.pdf)).
The commit is not linked from the report and was not inspected. The patch applies the verified
shape of that fix, inheriting V1, to this PoC's reduced contracts (no OpenZeppelin bases or access
control).

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64790-rewardsengine-v11-missing-distribute-spearbit-none-buck-labs.sol](patch/src/test/64790-rewardsengine-v11-missing-distribute-spearbit-none-buck-labs.sol);
[test/64790-rewardsengine-v11-missing-distribute-spearbit-none-buck-labs_patch.sol](test/64790-rewardsengine-v11-missing-distribute-spearbit-none-buck-labs_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_v11_leaves_coupon_stuck_and_claim_returns_zero` (control, original code) | PASS: claimed 0, 1000 stuck in the proxy, user 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `distribute still present`, proxy holds 0; the runbook sequence then pays `claimFor` 1000 and leaves the proxy at 0 |
| `test_patched_v1EntrypointsAndBatchClaimWork` (functionality) | PASS: `fund`, `distribute` (with its `COUPON` bound), `claim`, `batchClaimFor` and `claimFor` to another recipient all work on the patched V1.1 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed V1.1. "Go to the fix" stops in the inherited `distribute`, where the
1000 moves from `pending` into the beneficiary's `claimable`.

## How to reproduce

```bash
cd 64790-rewardsengine-v11-missing-distribute-spearbit-none-buck-labs_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/64790-rewardsengine-v11-missing-distribute-spearbit-none-buck-labs.md
- Spearbit review: https://github.com/spearbit/portfolio/blob/master/pdfs/Buck-Labs-Spearbit-Security-Review-January-2026.pdf
- Reviewed files named in the report: `RewardsEngineV1_1.sol`, `buckUpgradeProcedure.md`
- Fix noted by the report: commit `22968a5`, where V1.1 becomes a strict superset of V1
