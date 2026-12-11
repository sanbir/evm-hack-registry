# Syntetika: realizeLosses reverts, so a redeemer is paid 200 of a 270 custody

> **Vulnerability classes:** vuln/logic/missing-allowance · vuln/logic/price-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66047-minterrealizelosses-is-dead-by-default-reverts-on-missing-va.md -->
<!-- date: 2026-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Redeemer with 200 of 300 shares is paid 200 base. Fair share of the 270 custody is 180. The other depositor is left with 70 instead of 90 |
| **Vulnerable contract** | `Minter.realizeLosses` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2026-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `burnFrom(vault)` spends an allowance the vault never granted |

## TL;DR

`realizeLosses` calls `hil.burnFrom(vault, losses)`. `burnFrom` skips allowance only when the spender is the holder or the token owner. The spender is the Minter, the holder is the vault, and the owner is the admin, so the allowance check runs against 0 and reverts. The vault keeps 300 hil against 270 base. A 200-share redeem prices off the unburned hil balance and pays 200. The other depositor's 100 shares are left with 70 base. When the vault burns its own tokens, the same redeem pays 180 and leaves 90.

## Background

Cyfrin's May 2026 Syntetika CCIP CCT review, reported by Immeas. This is not the acknowledged front-run of `realizeLosses`. No deploy script and no `StakingVault.initialize` approves the Minter. Syntetika fixed it in commit `9cdb8d7` by skipping allowance when the spender is the minter.

## The vulnerable code

```solidity
function realizeLosses(uint256 lossesAmount) external {
    require(msg.sender == admin, "admin");
    // @> VULN: burnFrom(vault) spends a vault-to-minter allowance the vault never granted
    hil.burnFrom(address(vault), lossesAmount);
}
```

`Hil.burnFrom` then executes `require(allowance[from][msg.sender] >= amount, "ERC20InsufficientAllowance")`.

## Root cause

The loss path assumes the Minter can burn the vault's hil balance. The token only grants that privilege to the holder and to `owner()`. Those are the vault and the admin. The allowance stays at the default of 0, so the share price cannot fall when custody falls.

## Preconditions

- The vault holds 300 hil and 270 base. The 30 base gap is the loss `realizeLosses` should burn.
- The redeemer has 200 shares and another depositor has 100. Total shares are 300.
- `hil.allowance(vault, minter)` is 0.

## Attack walkthrough

1. The admin calls `realizeLosses(30)`. The admin check passes.
2. `burnFrom` reverts `ERC20InsufficientAllowance`. The hil balance stays 300.
3. The redeemer burns 200 shares. Price is `300 / 300`, so the payout is 200 base.
4. Fair value of those shares against the 270 custody is 180. The excess is 20.
5. The vault has 70 base left for the other depositor's 100 shares. Their fair remainder was 90.
6. The control makes the vault the `burnFrom` caller, so `spender == from` and the allowance check is skipped. 30 hil is burned. The same redeem pays 180 and leaves 90.

## Diagrams

```mermaid
flowchart TD
    A["Vault holds 300 hil and 270 base"] --> B["Admin calls realizeLosses for 30"]
    B --> C["VULN burnFrom reverts on a zero vault-to-minter allowance"]
    C --> D["Redeem prices 200 shares off 300 hil and pays 200"]
    D --> E["Other depositor is left with 70 instead of 90"]
    B --> F["Control vault burns its own 30 hil"]
    F --> G["Control redeem pays 180 and leaves 90"]
```

## Impact

The first redeemer receives 20 base that belongs to the other depositor. The other depositor's 100 shares can only be paid from the remaining 70. The loss-realization function itself cannot succeed until something grants the missing allowance. The control pays the fair 180.

## Remediation

Skip the allowance check when `spender` is the minter, or have the vault burn its own balance through an `onlyMinter` function. Both are in the report. The shipped fix skips allowance for the minter.

## Fix

**Let hil's registered minter burn without an allowance.** `Hil.burnFrom` now skips the
allowance check when the caller is the registered `minter`, as it already did for the holder
and the owner. This is the fix Syntetika shipped
([commit 9cdb8d7](https://github.com/SyntetikaLabs/monorepo/commit/9cdb8d745a8b3279a188639a0ee7958b63b68f44)).
The model's `Hil` had no minter role, so the patch appends a `minter` variable after the
existing state and an owner-only `setMinter`, and the Exploit's deployment registers its
Minter. `Minter`, `Vault` and `Exploit.run()` are unchanged apart from a comment.

```diff
     mapping(address => mapping(address => uint256)) public allowance;
+    address public minter; // FIX: the minter role, appended after the existing state
 
     constructor(address _owner) {
         owner = _owner;
     }
 
+    function setMinter(address _minter) external {
+        require(msg.sender == owner, "owner"); // FIX: only the token owner (admin) registers the minter
+        minter = _minter;
+    }
+
     function burnFrom(address from, uint256 amount) external {
-        if (msg.sender != from && msg.sender != owner) {
+        if (msg.sender != from && msg.sender != owner && msg.sender != minter) { // FIX: the minter burns without allowance
             require(allowance[from][msg.sender] >= amount, "ERC20InsufficientAllowance");
             allowance[from][msg.sender] -= amount;
         }
@@ Exploit constructor (deployment)
         minter = new Minter(hil, vault, address(this));
+        hil.setMinter(address(minter)); // FIX (deployment): register the Minter on hil, as the real deploy does
```

**Why it stops the exploit.** The overpayment needs `realizeLosses(30)` to fail, so the vault
still holds 300 hil against 270 base when the 200-share redeem is priced. With the fix the
Minter's `burnFrom(vault, 30)` skips the allowance check and burns 30 hil, so the vault holds
270 hil. `run()` asserts the loss path is dead (`require(lossesReverted, "realized")`), so the
patched run reverts with `realized` before any redeem: the vault keeps its 270 base. Redeeming
after the burn pays the fair 180 and leaves 90 for the other depositor.

**Provenance.** Cyfrin's report offers three mitigations: the vault approves the Minter at
initialization, the vault burns its own balance through an `onlyMinter` function, or
`burnFrom` skips the allowance when the spender is the minter. Syntetika shipped the third,
and Cyfrin verified it as "Allowance skipped when spender is minter". The monorepo is private
(the commit link returns 404), so the patch implements that verified description rather than
copying the diff. The real `HilToken` registers its minter through an admin two-step
(`requestMinterChange` then `setMinter`); the model uses a single owner-only `setMinter`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66047-minterrealizelosses-is-dead-by-default-reverts-on-missing-va.sol](patch/src/test/66047-minterrealizelosses-is-dead-by-default-reverts-on-missing-va.sol);
[test/66047-minterrealizelosses-is-dead-by-default-reverts-on-missing-va_patch.sol](test/66047-minterrealizelosses-is-dead-by-default-reverts-on-missing-va_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_missing_allowance_overpays_the_redeemer_by_20` (control, original code) | PASS: `realizeLosses` reverts, redeemer paid 200, vault left with 70 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `realized`; vault keeps 270 base, redeemer gets 0, shares not burned |
| `test_patched_realizeLossesBurnsWithoutAllowanceAndRedeemIsFair` (functionality) | PASS: with a zero allowance `realizeLosses(30)` burns 300 to 270 hil; the redeem pays 180 and leaves 90 |
| `test_patched_privilegeStaysWithMinterAndOwner` (functionality) | PASS: a stranger cannot call `realizeLosses` or `setMinter`, and still needs an allowance for `burnFrom` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the `burnFrom` check that now lets
the Minter burn the vault's 30 hil loss.

## How to reproduce

```bash
cd 66047-minterrealizelosses-is-dead-by-default-reverts-on-missing-va_exp
forge test -vv
```

`test_exploit_missing_allowance_overpays_the_redeemer_by_20` asserts the revert, a 200 payout, and 70 left. `test_control_vault_burns_its_own_balance_and_redeem_pays_180` asserts a 180 payout and 90 left. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66047-minterrealizelosses-is-dead-by-default-reverts-on-missing-va.md
- Cyfrin report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-05-02-cyfrin-syntetika-ccip-cct-v2.0.md
- Fix: https://github.com/SyntetikaLabs/monorepo/commit/9cdb8d745a8b3279a188639a0ee7958b63b68f44
