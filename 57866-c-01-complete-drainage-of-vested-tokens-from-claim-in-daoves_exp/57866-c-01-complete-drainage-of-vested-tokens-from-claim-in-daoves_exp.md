# Daos.live DaosVesting — claim() drains the vested token pot

> **Vulnerability classes:** vuln/logic/missing-validation · vuln/access-control/missing-auth

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57866-c-01-complete-drainage-of-vested-tokens-from-claim-in-daoves.md -->
<!-- date: 2025-06 -->

## Key info

| | |
|---|---|
| **Protocol** | Daos.live |
| **Finding** | Shieldify C-01, AuditVault 57866 |
| **Vulnerable code** | `DaosVesting.claim` |
| **Harm** | Attacker receives the full 1,000 vested tokens; the contributor receives 0 |
| **Chain** | local synthetic |

## TL;DR

`DaosVesting.claim(dao, user, index)` does not check that `dao` is a real DaosLive. It reads `token()` and `getContributionTokenAmount(user)` from whatever address was passed, then transfers that amount of that token out of the vesting contract. A fake DAO points `token()` at the legitimate DAO token, returns the vesting contract's whole balance as the contribution, and registers a 100% schedule for itself. The attacker is paid 1,000. The contributor's balance stays 0 and the pot is empty.

The control accepts a claim only from a registered DaosLive and pays the stored contribution of that user, 250 of the 1,000, leaving 750 in the contract.

## The vulnerable code

```solidity
function claim(address dao, address user, uint256 index) external {
    IDaosLive daosLive = IDaosLive(dao);
    // @> VULN: dao is not checked. token() and the contribution amount come from that contract.
    address token = daosLive.token();

    uint256 maxPercent = getClaimablePercent(dao, index);
    if (maxPercent > DENOMINATOR) revert InvalidCalculation();

    unchecked {
        uint256 totalAmount = daosLive.getContributionTokenAmount(user);
        uint256 maxAmount = (totalAmount * maxPercent) / DENOMINATOR;
        // ...
        TransferHelper.safeTransfer(token, user, amount);
    }
}
```

The warden's fix is to accept claims only through the real DaosLive and to ignore any amount the caller reports.

## Root cause

`schedules` are keyed by `msg.sender`, so any contract can call `setSchedules` and become a "dao". `claim` then trusts that contract for both the token address and the vested amount. The tokens that move are the ones already held by `DaosVesting` for the real contributors.

## Preconditions

`DaosVesting` holds the legitimate DAO token. The attacker can deploy a contract with `token()` and `getContributionTokenAmount`. No role and no time warp are required: a schedule with `date = 0` and `unlockPercent = 10_000` is already claimable.

## Attack walkthrough

1. The vesting contract holds 1,000 DAO. The contributor's balance is 0.
2. The fake DAO calls `setSchedules` with one row, date 0, unlock 10,000. That is a 100% unlock for the fake address.
3. `getContributionTokenAmount` returns `balanceOf(vesting)`, which is 1,000, for any user.
4. The attacker calls `claim(fake, attacker, 0)`.
5. `claim` reads `fake.token()`, gets a max percent of 10,000, and computes `amount = 1,000`.
6. `safeTransfer` moves 1,000 from the vesting contract to the attacker.
7. The contributor's balance is still 0. The vesting balance is 0.

The control reverts a direct call and a call from an unregistered contract. The registered DaosLive claim pays the contributor 250 and leaves 750 in the vesting contract. The attacker receives 0.

## Diagrams

```mermaid
flowchart TD
    A["Vesting holds 1000 of the real DAO token"] --> B["Fake DAO registers a 100 percent schedule"]
    B --> C["Fake reports the whole pot as the contribution"]
    C --> D["Attacker calls claim with the fake DAO"]
    D --> E["VULN: token and amount are read from the untrusted dao"]
    E --> F["safeTransfer pays 1000 to the attacker"]
    F --> G["Contributor balance stays 0 and the pot is empty"]
```

## Impact

Every token sitting in `DaosVesting` for this DAO can be taken by the first caller who deploys a matching fake. Contributors cannot claim afterwards because the balance is gone. The same vesting contract serves every DAO, so the pot of each token it holds is exposed the same way.

## Fix

**Pay each DAO's claims only out of the tokens that DAO locked in the vesting contract.**
`DaosVesting` gets a `lock(token, amount)` function that pulls a DAO's tokens in and records,
per DAO, the token and the amount (`lockedToken`, `lockedAmounts`, appended after the existing
state). `claim` pays the recorded token instead of `dao.token()`, and reverts with
`ExceedsLocked()` when a payout would exceed what that DAO still has locked. The signature of
`claim`, the schedules, `getClaimablePercent` and the existing storage layout are unchanged. The
stand-in `DaoToken` gets the standard `approve`/`transferFrom` so `lock` can pull tokens.

```diff
     function claim(address dao, address user, uint256 index) external {
         IDaosLive daosLive = IDaosLive(dao);
-        // @> VULN: dao is not checked. token() and the contribution amount come from that contract, and the transfer pays them out of this vesting pot.
-        address token = daosLive.token();
+        // FIX: the token is the one this dao locked here, not whatever dao.token() reports.
+        address token = lockedToken[dao];
 
         uint256 maxPercent = getClaimablePercent(dao, index);
         if (maxPercent > DENOMINATOR) revert InvalidCalculation();
@@
             if (amount > 0) {
+                // FIX: a dao can only be paid out of the tokens it locked itself, whatever amount it reports.
+                if (amount > lockedAmounts[dao] - totalClaimeds[dao]) revert ExceedsLocked();
                 claimedAmounts[dao][user] += amount;
                 totalClaimeds[dao] += amount;
                 TransferHelper.safeTransfer(token, user, amount);
             }
         }
     }
+
+    // FIX: each dao's tokens are held for that dao alone. claim pays from this record.
+    error ExceedsLocked();
+
+    mapping(address => address) public lockedToken;
+    mapping(address => uint256) public lockedAmounts;
+
+    function lock(address token, uint256 amount) external {
+        if (lockedToken[msg.sender] == address(0)) lockedToken[msg.sender] = token;
+        else if (lockedToken[msg.sender] != token) revert InvalidCalculation();
+        lockedAmounts[msg.sender] += amount;
+        DaoToken(token).transferFrom(msg.sender, address(this), amount);
+    }
 }
```

**Why it stops the exploit.** The attack needs `claim` to pay a fake DAO out of tokens that
other DAOs put into the shared vesting contract. With the fix, the fake can still arm a 100%
schedule and report the whole 1,000 DAO as its contribution, so `amount` is still 1,000. But the
fake never locked anything, so `lockedAmounts[fake] - totalClaimeds[fake]` is 0 and `claim`
reverts with `ExceedsLocked()` before any transfer. The vesting contract keeps all 1,000 DAO and
the attacker receives 0. A fake that locks 1 wei of its own can at most get that 1 wei back.

**Provenance.** Shieldify's C-01 recommends letting claims go only through the `DaosLive`
contract and validating that the DAO is legitimate. The team marked the finding Fixed (fix review
commit `f65c39d` in the [report](https://github.com/shieldify-security/audits-portfolio-md/blob/main/DaosLive-Security-Review.md)),
but the `ED3N-Ventures/daoslive-sc` repository now returns 404 and no verified `DaosVesting`
source could be found, so the shipped code could not be checked. The recommendation's
legitimacy check needs a factory registry. In this synthetic model the vesting contract has no
factory and is deployed by the exploit contract, so a registry or owner role would belong to the
attacker. The patch implements the same intent, that only a DAO's own tokens can be paid to its
contributors, with per-DAO custody. This fix is derived, not the protocol's.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57866-c-01-complete-drainage-of-vested-tokens-from-claim-in-daoves.sol](patch/src/test/57866-c-01-complete-drainage-of-vested-tokens-from-claim-in-daoves.sol);
[test/57866-c-01-complete-drainage-of-vested-tokens-from-claim-in-daoves_patch.sol](test/57866-c-01-complete-drainage-of-vested-tokens-from-claim-in-daoves_patch.sol)
runs the PoC's unchanged `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_claim_drains_the_vesting_pot` (control, original code) | PASS: attacker receives 1,000 DAO, contributor 0, vesting balance 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `ExceedsLocked()`; vesting keeps 1,000 DAO, attacker 0 |
| `test_patched_lockedDaoPaysContributors` | PASS: a DAO locks 1,000; contributors vest 125 then 250 (no double claim) and 750; pot fully distributed |
| `test_patched_fakeDaoCannotTakeAnotherDaosPot` | PASS: against a pot a real DAO locked, the fake's claim reverts, also after it locks 1 wei; attacker 0, the real contributor still vests 125 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vesting contract. "Go to the fix" stops on the new `ExceedsLocked`
check in `claim`, which reverts.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/57866-c-01-complete-drainage-of-vested-tokens-from-claim-in-daoves.md
- Report: https://github.com/shieldify-security/audits-portfolio-md/blob/main/DaosLive-Security-Review.md
- Reviewed tree: https://github.com/ED3N-Ventures/daoslive-sc/tree/9a1856db2060b609a17b24aa72ab35f2cdf09031 (`contracts/DaosVesting.sol`, `claim` at the line cited by the review)
