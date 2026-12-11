# Astrolab — deposit preview fees the caller, execution fees the receiver

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/logic/wrong-condition

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/58103-h-06-fee-target-mismatch-in-deposit-mint-withdraw-redeem-and_exp.sol](test/58103-h-06-fee-target-mismatch-in-deposit-mint-withdraw-redeem-and_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58103-h-06-fee-target-mismatch-in-deposit-mint-withdraw-redeem-and.md -->
<!-- date: 2024-01 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a depositor pays **10,000** assets and receives **9,000** shares, priced as a fee-free deposit of **9,000**. Those shares are worth **9,500**. The fee ledger stays **0** |
| **Protocol** | Astrolab As4626 vault |
| **Vulnerable code** | `previewDeposit` uses `exemptionList[msg.sender]`; `_deposit` uses `exemptionList[_receiver]` |
| **Bug class** | Entry-fee target disagrees between preview and execution |
| **Finding** | Pashov Audit Group — Astrolab security review, 25–31 January 2024 · H-06 · id 58103 |
| **Report** | [Astrolab-security-review.md](https://github.com/pashov/audits/blob/master/team/md/Astrolab-security-review.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/58103-h-06-fee-target-mismatch-in-deposit-mint-withdraw-redeem-and.md) |
| **Status** | Audit finding, commit `afe24b3` of AstrolabDAO/strats. Reproduced as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

The entry fee is 10%. An exempt account has already seeded the vault with 9,000 assets and 9,000 shares.

- The exempt receiver's `previewDeposit(10,000)` returns **10,000** shares.
- A non-exempt caller then `deposit(10,000, exemptReceiver)`.
- `previewDeposit` haircuts `msg.sender`, so execution mints **9,000** shares. That is the share amount a fee-free deposit of **9,000** would mint.
- `_deposit` looks at the exempt receiver and adds nothing to `claimableAssetFees`.
- The vault holds 19,000 assets and 18,000 shares. The 9,000 new shares are worth **9,500**. The depositor paid **10,000** and is short **500**, and the 1,000 share haircut was never booked as a fee.

## The vulnerable code

From `As4626.previewDeposit` and `As4626._deposit` at the audited commit:

```solidity
function previewDeposit(uint256 _amount) public view returns (uint256 shares) {
    uint256 gross = convertToShares(_amount);
    if (exemptionList[msg.sender]) { // @> VULN: entry fee is priced off msg.sender, not the receiver
        return gross;
    }
    shares = subBp(gross, ENTRY);
}

function _deposit(uint256 _amount, uint256 _shares, address _receiver) internal returns (uint256) {
    asset.transferFrom(msg.sender, address(this), _amount);
    if (!exemptionList[_receiver]) {
        claimableAssetFees += revBp(_amount, ENTRY); // execution keys the fee off _receiver
    }
    // ... mint _shares to _receiver
}
```

`subBp(amount, 1000)` is `amount * 9000 / 10000`. `deposit` mints `previewDeposit(_amount)` shares, so the caller's exemption decides the share count and the receiver's exemption decides the ledger.

## Root cause

The preview and the fee ledger do not name the same account. A caller and a receiver on opposite sides of `exemptionList` make the share mint and `claimableAssetFees` disagree. Here the caller is charged and the receiver is not, so the haircut never becomes a collectable fee and the depositor is minted the shares of a smaller deposit.

## Preconditions

- Entry fee is non-zero. This run uses 1,000 bps.
- The caller is not exempt and the receiver is.
- The vault already has shares, so the haircut is not given back by sole ownership of the pool. The seed is 9,000.

## Attack walkthrough

1. Exempt seed: 9,000 assets, 9,000 shares.
2. The exempt receiver calls `previewDeposit(10,000)` and is quoted **10,000** shares.
3. The non-exempt depositor calls `deposit(10,000, receiver)`.
4. `subBp` mints **9,000** shares.
5. `exemptionList[receiver]` is true, so `claimableAssetFees` stays **0**.
6. Vault assets are **19,000**, supply is **18,000**. The new shares claim `9000 * 19000 / 18000 = 9,500`.
7. Paid **10,000**, received shares priced as **9,000**, position worth **9,500**.

Control: `_deposit` uses `exemptionList[msg.sender]`, the same account as `previewDeposit`. The same caller still receives 9,000 shares, and those shares equal `previewDeposit(10,000)`. `claimableAssetFees` is `revBp(10,000, 1000)`, not zero. Preview and the fee ledger describe the same payer.

## Diagrams

```mermaid
flowchart TD
  A["Exempt preview of 10000 assets"] --> B["Quotes 10000 shares"]
  C["Non-exempt deposit of 10000 to that receiver"] --> D["subBp mints 9000 shares"]
  D --> E["Receiver is exempt so the fee ledger stays 0"]
  E --> F["9000 shares are worth 9500"]
  B --> G["Paid 10000, priced as 9000"]
  F --> G
```

## Impact

The depositor pays **10,000** and is treated as if they had paid **9,000**. The position is worth **9,500**, a **500** shortfall against the payment, and the **1,000** share haircut is invisible to fee collection. The symmetric case in the report, an exempt caller and a non-exempt receiver, books a fee that was never taken out of the shares.

## Remediation

Use `msg.sender` for the entry-fee decision in both `previewDeposit` and `_deposit`. Do the same for the exit fee in `previewWithdraw`, `previewRedeem`, and `_withdraw`, which the finding shows making the same `msg.sender` versus `_owner` mistake.

## Fix

**Price the entry fee off the receiver, the account the fee ledger uses.** `previewDeposit` takes
the receiver and checks `exemptionList[_receiver]`, the account `_deposit` already books
`claimableAssetFees` for, and `deposit` previews for its `_receiver`. The one-argument ERC4626
`previewDeposit(uint256)` stays as a wrapper that passes `address(0)`, so no exemption is assumed
when there is no receiver. `_deposit`, the storage layout and the other functions are unchanged.
This is the fix Astrolab shipped
([commit 30fe4db](https://github.com/AstrolabDAO/strats/commit/30fe4db25416db63d87962460fd48c7942a3a02f),
with the ERC4626 wrappers from [commit 04dca56](https://github.com/AstrolabDAO/strats/commit/04dca56e0e14a7832f4ae0d621cdd99eaa5f937c)).

```diff
-    function previewDeposit(uint256 _amount) public view returns (uint256 shares) {
+    function previewDeposit(uint256 _amount, address _receiver) public view returns (uint256 shares) {
         uint256 gross = convertToShares(_amount);
-        if (exemptionList[msg.sender]) {
+        if (exemptionList[_receiver]) { // FIX: the receiver's exemption, the account _deposit books the fee for
             return gross;
         }
-        // FIX: price this fee off the same account _deposit uses.
-        shares = subBp(gross, ENTRY); // @> VULN: entry fee is priced off msg.sender, not the receiver
+        // The same account decides the share haircut and the claimableAssetFees booking.
+        shares = subBp(gross, ENTRY);
     }
 
-    /// @dev Verbatim target from As4626._deposit. FIX: exemptionList[msg.sender].
+    /// @dev ERC4626 preview with no receiver: As4626 passes address(0), so no exemption is assumed.
+    function previewDeposit(uint256 _amount) external view returns (uint256 shares) {
+        return previewDeposit(_amount, address(0)); // FIX: the caller's exemption no longer prices the deposit
+    }
+
+    /// @dev Verbatim target from As4626._deposit. Unchanged: it already keys the fee off _receiver.

     function deposit(uint256 _amount, address _receiver) external returns (uint256 shares) {
-        shares = previewDeposit(_amount);
+        shares = previewDeposit(_amount, _receiver); // FIX: price the deposit for the receiver
         shares = _deposit(_amount, shares, _receiver);
     }
```

**Why it stops the exploit.** The harm needs the share haircut and the fee booking to look at
different accounts: a non-exempt caller is charged 10% in shares while the exempt receiver makes
`_deposit` book nothing. With the fix, both use the receiver. The run first asks for the exempt
account's quote through the one-argument preview. That now ignores the caller and quotes the
non-exempt 9,000 shares, so the run's check that it was quoted 10,000 reverts with
`exempt preview`. Nothing is deposited, no shares are minted and the fee ledger stays 0. Made
directly on the patched vault, the same deposit (non-exempt caller, exempt receiver, 10,000
assets) mints 10,000 shares, exactly `previewDeposit(10,000, receiver)`, with no fee taken and
none booked. Those shares are worth the full 10,000 paid, not 9,500.

**Provenance.** Pashov's recommendation was the opposite direction: key the fee off `msg.sender`
in `_deposit` and `_withdraw`, which the Remediation section above repeats. Astrolab instead keyed
the previews off the receiver (deposit, mint) and the owner (withdraw, redeem), the accounts the
fee booking already used. The PoC's vault only has `deposit`, so the patch applies the deposit
half of that fix.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58103-h-06-fee-target-mismatch-in-deposit-mint-withdraw-redeem-and.sol](patch/src/test/58103-h-06-fee-target-mismatch-in-deposit-mint-withdraw-redeem-and.sol);
[test/58103-h-06-fee-target-mismatch-in-deposit-mint-withdraw-redeem-and_patch.sol](test/58103-h-06-fee-target-mismatch-in-deposit-mint-withdraw-redeem-and_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_pays_10000_receives_shares_priced_as_9000` (control, original code) | PASS: exempt quote 10,000, 9,000 shares minted, fee ledger 0, position worth 9,500 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `exempt preview`; nothing deposited, fee ledger 0. The same deposit made directly mints 10,000 shares = the receiver's preview, worth 10,000 |
| `test_patched_feeChargedAndBookedForReceiver` (functionality) | PASS: non-exempt receiver gets 9,000 shares = preview and 1,111.11 fee is booked; an exempt caller paying a non-exempt receiver is charged and booked too |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed vault. "Go to the fix" stops on the receiver-less preview that now
passes `address(0)`.

## Sources

- [AuditVault finding 58103](https://github.com/Auditware/AuditVault/blob/main/findings/58103-h-06-fee-target-mismatch-in-deposit-mint-withdraw-redeem-and.md)
- [Pashov Astrolab review](https://github.com/pashov/audits/blob/master/team/md/Astrolab-security-review.md)
- Audited tree: [AstrolabDAO/strats@afe24b3](https://github.com/AstrolabDAO/strats/tree/afe24b344f9e25104cbdd240d5d4448f01b06e07)

### Taxonomy

- `severity/high` · `sector/yield`
- `vuln/logic/fee-calculation` · `vuln/logic/wrong-condition`
