# Rubicon — RubiconMarket checks slippage incorrectly

> **Vulnerability classes:** fee-calculation · fot-slippage · direct-drain

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC:
> [test/48950-h-11-rubiconmarket-checks-slippage-incorrectly-code4rena-rub_exp.sol](test/48950-h-11-rubiconmarket-checks-slippage-incorrectly-code4rena-rub_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/48950-h-11-rubiconmarket-checks-slippage-incorrectly-code4rena-rub.md -->
<!-- date: 2023-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — User receives less than min_fill_amount after fees because slip check is pre-fee |
| **Protocol** | [Rubicon](https://rubicon.finance) |
| **Bug class** | fee-calculation · fot-slippage · direct-drain |
| **Finding** | Code4rena 2023-04-rubicon · #48950 · H-11 · reporter **zhuXKET** |
| **Report** | [code4rena.com/reports/2023-04-rubicon](https://code4rena.com/reports/2023-04-rubicon) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/48950-h-11-rubiconmarket-checks-slippage-incorrectly-code4rena-rub.md) |
| **Status** | Confirmed. Reproduced as a standalone local synthetic. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

sellAllAmount requires fill_amt >= min_fill_amount before calcAmountAfterFee, so a post-fee floor can be violated.

---

## The vulnerable code

See synthetic `test/48950-h-11-rubiconmarket-checks-slippage-incorrectly-code4rena-rub.sol` (`@> VULN` markers).

**Fix:** Apply calcAmountAfterFee before the min_fill_amount require.

---

## Root cause

sellAllAmount requires fill_amt >= min_fill_amount before calcAmountAfterFee, so a post-fee floor can be violated.

---

## Preconditions

Protocol deployed with the vulnerable code paths from the Code4rena contest.

---

## Attack walkthrough

See PoC `run()` and [output.txt](output.txt).

---

## Diagrams

```mermaid
sequenceDiagram
    participant User
    participant Protocol
    User->>Protocol: trigger vulnerable path
    Protocol->>Protocol: hit @> VULN line
    Protocol-->>User: harm realized
```

---

## Impact

User receives less than min_fill_amount after fees because slip check is pre-fee

---

## Taxonomy

- `genome: fee-calculation · fot-slippage · direct-drain`
- `severity/high` · `platform/code4rena`

---

## Fix

**Remove the fee from fill_amt before checking min_fill_amount.** `sellAllAmount` now runs
`fill_amt = calcAmountAfterFee(fill_amt)` first and only then requires
`fill_amt >= min_fill_amount`, so the slippage floor is compared with the amount the user keeps.
The two lines swap places; the storage layout, the interface, the return value (still post-fee)
and the fee skim after the check are unchanged.

```diff
-        // @> VULN: slippage checked on PRE-fee fill_amt; user intends min_fill_amount POST-fee
-        require(fill_amt >= min_fill_amount, "min_fill_amount isn't filled"); // @> VULN
-        // FIX: fill_amt = calcAmountAfterFee(fill_amt); require(fill_amt >= min_fill_amount, ...);
+        // FIX: remove the fee first, then check the user's post-fee floor
         fill_amt = calcAmountAfterFee(fill_amt);
+        require(fill_amt >= min_fill_amount, "min_fill_amount isn't filled"); // FIX: post-fee check
+        // From here on fill_amt is the post-fee amount, as before.
         // Skim fee from tokens already transferred to msg.sender in take()
         uint256 pre = (fill_amt * BPS) / (BPS - FEE_BPS);
         uint256 fee = pre - fill_amt;
```

**Why it stops the exploit.** The taker sells 100e18 PAY with `min_fill_amount = 100e18`, meant
as its post-fee floor. The offer fills for 100e18 BUY before fees; on the original code that
passes the check and the user nets 99e18 after the 1% fee. With the fix the fee comes off first,
`99e18 >= 100e18` fails and the sell reverts with `min_fill_amount isn't filled`: the taker keeps
its 100 PAY, the offer stays on the book and the fee sink gets 0 BUY.

**Provenance.** The Code4rena recommendation for H-11: calculate the amount without fees first,
then check slippage. Rubicon confirmed the finding and said it would instead remove the fee
adjustment from `sellAllAmount` and charge fees only in `buy` and the `*WithFee` views
([issue #666](https://github.com/code-423n4/2023-04-rubicon-findings/issues/666)), but no such
change is public: [RubiconDeFi/rubi-protocol-v2](https://github.com/RubiconDeFi/rubi-protocol-v2)
still holds the contest code. The patch follows the recommendation. The finding also names
`buyAllAmount`; this PoC's market has only `sellAllAmount`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/48950-h-11-rubiconmarket-checks-slippage-incorrectly-code4rena-rub.sol](patch/src/test/48950-h-11-rubiconmarket-checks-slippage-incorrectly-code4rena-rub.sol);
[test/48950-h-11-rubiconmarket-checks-slippage-incorrectly-code4rena-rub_patch.sol](test/48950-h-11-rubiconmarket-checks-slippage-incorrectly-code4rena-rub_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_slippageCheckedBeforeFee` (control, original code) | PASS: floor 100e18 accepted, user receives 99e18, 1e18 fee to the sink |
| `test_patched_exploitBlocked` (same sell, patched code) | PASS: `run()` reverts with `min_fill_amount isn't filled`; taker keeps 100 PAY, 0 BUY delivered, 0 fee, offer still live |
| `test_patched_sellAtPostFeeFloorFills` (functionality) | PASS: floor 99e18 fills, user receives 99e18, sink 1e18, maker paid 100 PAY |
| `test_patched_partialFillChecksPostFee` (functionality) | PASS: 50 PAY sell reverts with floor 50e18, fills 49.5e18 with floor 49.5e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same sell against the fixed market. "Go to the fix" stops on the slippage check that now sees
the post-fee 99e18 and reverts.

---

## Sources

- [AuditVault finding #48950](https://github.com/Auditware/AuditVault/blob/main/findings/48950-h-11-rubiconmarket-checks-slippage-incorrectly-code4rena-rub.md)
- [Code4rena report 2023-04-rubicon](https://code4rena.com/reports/2023-04-rubicon)
- Repo@commit: [code-423n4/2023-04-rubicon](https://github.com/code-423n4/2023-04-rubicon) · contracts/RubiconMarket.sol sellAllAmount ~L1028-L1067
