# ZeroLend — the reward controller pays 0 while 1,000 ZERO sits in it

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/40817-zlrewardscontroller-contract-is-incompatible-with-zerolend-s.md -->
<!-- date: 2024-01 -->

## Key info

| | |
|---|---|
| **Protocol** | ZeroLend |
| **Finding** | Cantina competition Jan 2024, AuditVault 40817 |
| **Vulnerable code** | `ZeroLendAToken._transfer` calls `handleAction`; `ZLRewardsController` only has `handleActionAfter` |
| **Harm** | Claim pays 0; 1,000 ZERO stays in the controller |
| **Chain** | local synthetic |

## TL;DR

ZeroLend aTokens are an Aave fork. After a balance change they call `handleAction`. `ZLRewardsController` was taken from Radiant and only implements `handleActionAfter`. The hook reverts, the holder's accrued rewards stay 0, and `claim` pays 0 while 1,000 ZERO sits in the controller.

## The vulnerable code

The controller's hook, which the aToken never calls:

```solidity
function handleActionAfter(address _user, uint256 _balance, uint256 _totalSupply) external {
    if (!validRTokens[msg.sender] && msg.sender != address(streamedVesting)) revert NotRTokenOrMfd();

    if (_user == address(streamedVesting)) return;

    _handleActionAfterForToken(msg.sender, _user, _balance, _totalSupply);
}
```

The aToken calls a different function:

```solidity
IAaveIncentivesController incentivesControllerLocal = IAaveIncentivesController(controller);
if (address(incentivesControllerLocal) != address(0)) {
    uint256 currentTotalSupply = _totalSupply;
    // @> VULN: ZeroLend calls handleAction; ZLRewardsController only implements handleActionAfter
    incentivesControllerLocal.handleAction(sender, currentTotalSupply, oldSenderBalance);
}
```

There is no `handleAction` on the controller, so the external call reverts. `accrued` is only written inside `_handleActionAfterForToken`. `claim` therefore reads 0 and transfers nothing.

The control adds `handleAction` with the Aave argument order and the same accrual. The same transfer then succeeds, and `claim` pays the holder 1,000 ZERO.

## Root cause

Radiant's reward-bearing tokens call `handleActionAfter` after the balances have changed. ZeroLend's tokens still call Aave's `handleAction(user, totalSupply, userBalance)`. The controller was copied from Radiant without that function, so every hooked balance change reverts and no user is ever accrued.

## Preconditions

The controller holds reward tokens. The user holds the reward-bearing aToken. The aToken's incentives controller is the `ZLRewardsController`. A transfer, mint, or burn is the action that should update the user's reward index.

## Attack walkthrough

1. The holder approves the controller and deposits 1,000 ZERO. The controller's balance becomes 1,000. Accrued rewards for the holder are still 0.
2. The holder transfers 1 aToken. `_transfer` updates balances, then calls `handleAction`.
3. The controller has no `handleAction`. The call reverts and the transfer rolls back. The holder still has the full aToken balance. Accrued rewards stay 0.
4. The holder calls `claim`. `paid` is read from `accrued` and is 0. The transfer branch is skipped.
5. The holder' ZERO balance is 0. The controller still holds 1,000 ZERO.

The control wires the same aToken to a controller that implements `handleAction`. The transfer accrues the holder's share of the 1,000 ZERO, and `claim` pays all 1,000 to the holder. The controller's balance ends at 0.

## Diagrams

```mermaid
flowchart TD
    A["Controller is funded with 1000 ZERO"] --> B["Holder transfers 1 aToken"]
    B --> C["VULN: aToken calls handleAction"]
    C --> D["Controller only has handleActionAfter so the call reverts"]
    D --> E["Accrued rewards stay 0"]
    E --> F["claim reads a payout of 0"]
    F --> G["No ZERO is transferred"]
    G --> H["1000 ZERO remains in the controller"]
```

## Impact

The holder is owed the reward that was deposited for the aToken supply and receives 0. The 1,000 ZERO stays in `ZLRewardsController`. Every later balance change hits the same missing function, so the index is never updated and later claims stay at 0 as well.

## Remediation

Implement `handleAction(address user, uint256 totalSupply, uint256 userBalance)` on `ZLRewardsController`, and accrue inside it the way `handleActionAfter` already does. The aToken's existing call then updates the user, and `claim` can pay.

## Fix

**Add the handleAction hook that ZeroLend's aTokens call to ZLRewardsController.** The controller
gains `handleAction(address user, uint256 totalSupply, uint256 userBalance)`, the Aave hook the
aToken already calls. It runs the same `validRTokens` / `streamedVesting` checks as
`handleActionAfter` and accrues through the same `_handleActionAfterForToken`, with the arguments
reordered into the accrual's order. Nothing else changes: the aToken, `handleActionAfter`, `claim`,
the storage layout and the existing interface are as before.

```diff
         _handleActionAfterForToken(msg.sender, _user, _balance, _totalSupply);
     }
 
+    // FIX: implement the hook ZeroLend's aTokens call (Aave's argument order) and accrue as handleActionAfter does
+    function handleAction(address _user, uint256 _totalSupply, uint256 _userBalance) external {
+        if (!validRTokens[msg.sender] && msg.sender != address(streamedVesting)) revert NotRTokenOrMfd();
+
+        if (_user == address(streamedVesting)) return;
+
+        _handleActionAfterForToken(msg.sender, _user, _userBalance, _totalSupply);
+    }
+
     function _handleActionAfterForToken(address, address user, uint256 balance, uint256 totalSupply_) internal {
```

**Why it stops the exploit.** The harm comes from the aToken's `handleAction(holder, 100e18, 100e18)`
call hitting a function the controller does not have: the transfer reverts, nothing is accrued, and
`claim` pays 0 while 1,000 ZERO sits in the controller. With the fix the call succeeds and
`accrued[holder]` becomes 1,000 ZERO. The PoC's check that the hook reverted
(`require(hookReverted)`) then fails with `handleAction did not revert`, and the whole run is rolled
back: the holder keeps its 1,000 ZERO and the controller holds none. Run by an honest holder on the
patched code, the same deposit, transfer and claim pay out all 1,000 ZERO and leave the controller
at 0.

**Provenance.** Cantina finding 3.1.2 recommends updating the hook in `ZLRewardsController`. The
report records no fix commit for this finding, and the scoped `zerolend/incentive-contracts`
repository is no longer public. ZeroLend took the same approach for its aToken incentive gauge in
[zerolend/governance commit 10d68b6](https://github.com/zerolend/governance/commit/10d68b66928b1b925176fa3114f11cc4eb0749a3)
("Made the incentive gauge compatible with the aTOkens"): `Gauge.handleAction(user, totalSupply,
userBalance)`, callable only by the aToken. The patch adds that hook to the controller and reuses its
existing guard and accrual. One caveat beyond this reduction: Aave's aToken passes the balance
*before* the change, while the full Radiant-derived controller stores the balance it is given as the
user's new amount, so a production port should read the post-action (scaled) balance from the token.
In this PoC the accrual is a snapshot of the holder's share, and the pre-transfer balance is the
share the 1,000 ZERO was deposited against.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/40817-zlrewardscontroller-contract-is-incompatible-with-zerolend-s.sol](patch/src/test/40817-zlrewardscontroller-contract-is-incompatible-with-zerolend-s.sol);
[test/40817-zlrewardscontroller-contract-is-incompatible-with-zerolend-s_patch.sol](test/40817-zlrewardscontroller-contract-is-incompatible-with-zerolend-s_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_claim_pays_0_while_1000_sits_in_the_controller` (control, original code) | PASS: the hook reverts, claim pays 0, 1,000 ZERO stays in the controller |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `handleAction did not revert`; the controller holds 0 ZERO, the holder keeps 1,000 ZERO and its 100e18 aTokens |
| `test_patched_holderClaimsFullReward` (functionality) | PASS: the transfer of 1 aToken succeeds, `accrued` is 1,000 ZERO and `claim` pays 1,000 ZERO; the controller ends at 0 |
| `test_patched_twoHoldersAccrueProRata` (functionality) | PASS: 60/40 holders accrue and claim 600 and 400 ZERO, the whole pot |
| `test_patched_handleActionStillGuarded` (functionality) | PASS: an unregistered caller reverts with `NotRTokenOrMfd`; `handleActionAfter` still accrues |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed controller. "Go to the fix" stops on the new `handleAction` that the
aToken's call now reaches.

## How to reproduce

```bash
cd 40817-zlrewardscontroller-contract-is-incompatible-with-zerolend-s_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/40817-zlrewardscontroller-contract-is-incompatible-with-zerolend-s.md
- Cantina report: https://cdn.cantina.xyz/reports/cantina_competition_zerolend_jan2024.pdf
- Competition: https://cantina.xyz/competitions/a83eaf73-9cbc-495f-8607-e55d4fdaf407
- Scope commit: https://github.com/zerolend/incentive-contracts/tree/3fbcd817c310d1682d2301d23233f0fc7e7d1f00
