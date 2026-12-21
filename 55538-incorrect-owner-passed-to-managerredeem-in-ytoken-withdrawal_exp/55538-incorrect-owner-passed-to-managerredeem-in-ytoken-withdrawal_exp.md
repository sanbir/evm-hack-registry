# YieldFi YToken: wrong `owner` (`msg.sender`) passed to `Manager.redeem` in delegated withdrawals

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55538-incorrect-owner-passed-to-managerredeem-in-ytoken-withdrawal.md -->
<!-- date: 2025-04 -->

**Protocol:** YieldFi (v2.0) · **Auditor:** Cyfrin (Immeas) · **Severity:** High
**AuditVault:** [#55538](https://github.com/Auditware/AuditVault/blob/main/findings/55538-incorrect-owner-passed-to-managerredeem-in-ytoken-withdrawal.md) · **Report:** [Cyfrin YieldFi v2.0](https://github.com/Cyfrin/cyfrin-audit-reports/blob/main/reports_md/2025-04-24-cyfrin-yieldfi-v2.0.md)
**Vulnerable source:** `contracts/core/tokens/YToken.sol` — `_withdraw` (L161-L172) (same in `YTokenL2.sol`)
**Fix commit:** `adbb6fb` (`owner` now passed to `manager.redeem`)

## Provenance

The audited repo `YieldFiLabs/contracts@40caad6c` was **deleted** (no fork, no
mirror, Wayback 404). The exploit path uses real source where recoverable:

- `src/yieldfi/YToken.sol` — the `_withdraw` body is **verbatim from the Cyfrin
  report**; the base is the **real** OpenZeppelin `ERC4626` (v4.9.6) whose
  `_withdraw` is the exact allowance-spend point the audited override matches,
  plus YieldFi's real `Access` base (adapted to non-upgradeable `ReentrancyGuard`).
- `Administrator` (roles/blacklist/pause registry) and `Manager` are minimal,
  faithful stand-ins for the deleted YieldFi contracts — they implement exactly
  the `IRole`/`IBlackList`/`IPausable` surface `Access` queries and the
  `redeem(...)` entry point `_withdraw` calls. Neither is the finding's subject.

## Root cause

`YToken` defers withdrawals to a central `Manager`. Third parties may withdraw on
a user's behalf with an allowance. But `_withdraw` spends the **owner's**
allowance yet tells the Manager the redeemer is **`msg.sender`**:

```solidity
function _withdraw(address caller, address receiver, address owner, uint256 assets, uint256 shares)
    internal override nonReentrant notPaused {
    require(receiver != address(0) && owner != address(0) && assets > 0 && shares > 0, "!valid");
    require(!IBlackList(administrator).isBlackListed(caller) && !IBlackList(administrator).isBlackListed(receiver), "blacklisted");
    if (caller != owner) { _spendAllowance(owner, caller, shares); }
    // @audit msg.sender passed as owner (should be `owner`)
    IManager(manager).redeem(msg.sender, address(this), asset(), shares, receiver, address(0), "");
}
```

When the Manager executes the order it burns **`msg.sender`'s** shares, not the
owner's. So a delegated redemption either **reverts** (caller holds no shares) or
**burns the wrong account's tokens** (caller happens to hold shares), while the
owner's allowance is consumed for nothing.

```mermaid
flowchart TD
    A["victim approves u1 for 50 shares"] --> B["u1 calls ytoken.redeem(50, receiver, owner=victim)"]
    B --> C["_withdraw: _spendAllowance(victim, u1, 50)  (correct)"]
    C --> D["manager.redeem(owner = msg.sender = u1)  (BUG)"]
    D --> E{"does u1 hold shares?"}
    E -- "no" --> F["managerBurn(u1,50) reverts '!balance' -> victim withdrawal DoS"]
    E -- "yes" --> G["u1's OWN 50 shares burned; victim's 100 untouched -> wrong account debited"]
```

## Reproduction

`test/…_exp.sol` (registry, `[PASS]`):

- **`test_wrongUsersTokensBurned`** — victim holds 100 shares, u1 holds 50 and is
  approved for 50. u1 redeems on victim's behalf → **u1's own 50 shares are
  burned** (50 → 0), victim's 100 are untouched, and victim's allowance is spent.
- **`test_thirdPartyWithdrawalReverts`** — u1 holds 0 shares; the delegated
  redeem **reverts `"!balance"`** — the exact failure the report's PoC observes.
- **`test_control_fixedBurnsCorrectOwner`** — passing `owner` (the fix) burns
  victim's 50 shares and leaves u1's intact.

```bash
_shared/run-poc/run_poc.sh 55538-incorrect-owner-passed-to-managerredeem-in-ytoken-withdrawal_exp -vvvvv
```

## Fix

**Pass `owner`, not `msg.sender`, to `Manager.redeem`.** `_withdraw` already spends the
ERC-4626 `owner`'s allowance when `caller != owner`; the Manager call now names that same
`owner`. Storage layout and the external interface are unchanged. This is the change YieldFi
shipped after the Cyfrin review (finding records commit `adbb6fb`; the live YToken
implementation `0x5bf44d32260aee6b807c490e92ef0481d15ab493` calls
`manager.redeem(owner, …)`).

```diff
         // Instead of burning shares here, just redirect to Manager
         // @audit-issue `msg.sender` passed as owner (should be `owner`)
-        IManager(manager).redeem(msg.sender, address(this), asset(), shares, receiver, address(0), "");
+        IManager(manager).redeem(owner, address(this), asset(), shares, receiver, address(0), "");
```

**Why it stops the exploit.** u1 redeems 50 shares on victim's behalf. The vulnerable call
told the Manager the redeemer was u1, so u1's own 50 shares were burned and victim's 100
stayed. With `owner` passed through, the Manager burns victim's 50 shares and u1 still holds
50. The Playground run then hits `require(u1SharesAfter == U1_SHARES - REDEEM)` and reverts
with `expected u1 shares wrongly burned to 0`; the whole `run()` is rolled back, so victim
still holds 100 and u1 still holds 50. A caller with no shares can also complete a delegated
redeem instead of reverting `!balance`.

**Provenance.** Cyfrin's recommended mitigation is to pass `owner` to `manager.redeem` in
`YToken._withdraw` and `YTokenL2._withdraw`. The AuditVault finding records YieldFi's fix as
commit `adbb6fb` and Cyfrin's verification that `owner` is now passed; the audited
`YieldFiLabs/contracts` repository and that commit URL are gone. The live Ethereum YToken
implementation
[0x5bf44d32260aee6b807c490e92ef0481d15ab493](https://sourcify.dev/#/lookup/1/0x5bf44d32260aee6b807c490e92ef0481d15ab493)
uses `IManager(manager).redeem(owner, address(this), asset(), shares, receiver, address(0), "")`.
The patch applies that one-argument change to this PoC's synthetic `YToken._withdraw`.
`YTokenL2` is not part of this PoC.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/55538-incorrect-owner-passed-to-managerredeem-in-ytoken-withdrawal.sol](patch/src/test/55538-incorrect-owner-passed-to-managerredeem-in-ytoken-withdrawal.sol);
[test/55538-incorrect-owner-passed-to-managerredeem-in-ytoken-withdrawal_patch.sol](test/55538-incorrect-owner-passed-to-managerredeem-in-ytoken-withdrawal_patch.sol)
runs the same `Exploit` against it. The original PoC
[test/55538-incorrect-owner-passed-to-managerredeem-in-ytoken-withdrawal_exp.sol](test/55538-incorrect-owner-passed-to-managerredeem-in-ytoken-withdrawal_exp.sol)
is the control on the unpatched `src/yieldfi/YToken.sol`.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_wrongUsersTokensBurned` (control, original code) | PASS: u1's 50 shares burned to 0, victim still holds 100, victim's allowance spent |
| `test_thirdPartyWithdrawalReverts` (control, original code) | PASS: caller with 0 shares, delegated redeem reverts `!balance` |
| `test_control_fixedBurnsCorrectOwner` (control, `YTokenFixed`) | PASS: victim 100 → 50, u1 still holds 50 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `expected u1 shares wrongly burned to 0`; victim 100 and u1 50 unchanged |
| `test_patched_delegatedRedeemBurnsOwnerShares` (functionality) | PASS: delegated redeem burns victim 100 → 50 and leaves u1 at 50; a 0-share caller can redeem; owner self-redeem burns the rest |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed YToken. "Go to the fix" stops on the `manager.redeem` call that
now passes `owner`.
