# Phi — Forced endTime extension in updateArtSettings allows attacker to mint

> **Vulnerability classes:** vuln/timing/forced-window-reopen · vuln/nft/unauthorized-mint

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/41090-h-04-forced-endtime-extension-in-updateartsettings-allows-at_exp.sol](test/41090-h-04-forced-endtime-extension-in-updateartsettings-allows-at_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41090-h-04-forced-endtime-extension-in-updateartsettings-allows-at.md -->
<!-- date: 2024-08 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/nft` · `platform/code4rena` · `severity/high` · genome: `timestamp-dependence` · `backrun` · `missing-owner-check`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — After a mint event ends, updateArtSettings forces endTime_ >= now, reopening minting so an attacker can snipe residual maxSupply and dilute holders |
| **Protocol** | Phi |
| **Finding** | Code4rena — Phi, 2024-08 · #41090 |
| **Report** | [2024-08-phi](https://code4rena.com/reports/2024-08-phi) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/41090-h-04-forced-endtime-extension-in-updateartsettings-allows-at.md) |
| **Status** | Audit finding — reproduced as a standalone local synthetic PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

After a mint event ends, updateArtSettings forces endTime_ >= now, reopening minting so an attacker can snipe residual maxSupply and dilute holders

See the vulnerable line marked `// @> VULN` in `test/41090-h-04-forced-endtime-extension-in-updateartsettings-allows-at.sol` and the
end-to-end `Exploit.run()` that asserts the harm.

---

## Diagrams

```mermaid
flowchart TD
    A[Setup vulnerable state] --> B[Attacker triggers vulnerable path]
    B --> C["Vulnerable line executes @> VULN"]
    C --> D[Harm asserted in run]
```

---

## Impact

After a mint event ends, updateArtSettings forces endTime_ >= now, reopening minting so an attacker can snipe residual maxSupply and dilute holders

---

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/41090-h-04-forced-endtime-extension-in-updateartsettings-allows-at.md)
- [Code4rena report](https://code4rena.com/reports/2024-08-phi)
- Reduced source: synthetic reconstruction of the blamed functions from the contest repo (see finding for verbatim snippets).

## Fix

**Close minting when the timestamp reaches endTime.** `_validateAndUpdateClaimState` reverts `ArtEnded` when `block.timestamp >= art.endTime`. The storage layout and the external interface stay the same. `EndTimeInPast` still rejects an `endTime` before `block.timestamp`.

```diff
         if (block.timestamp < art.startTime) revert ArtNotStarted();
-        // strict `>`: when endTime was just forced to block.timestamp, minting still passes
-        if (block.timestamp > art.endTime) revert ArtEnded();
+        // Closed at endTime, so endTime == block.timestamp does not mint.
+        if (block.timestamp >= art.endTime) revert ArtEnded();
         if (quantity_ == 0) revert InvalidQuantity();
```

**Why it stops the exploit.** The artist passes `endTime = block.timestamp` (1000 max, 500 already minted). That value is stored. The backrun then `claim`s the remaining 500. `block.timestamp >= art.endTime` is true, so the claim reverts `ArtEnded` and `run()` reverts with it. After the revert the attacker balance is 0, `numberMinted` is 500, and `endTime` is still 0. A strictly future `endTime` still mints: one second before that timestamp a claim of 10 succeeds (`numberMinted` 510). The timestamp equal to `endTime` does not.

**Provenance.** This is the safety check in the Code4rena H-04 recommendation ([2024-08-phi](https://code4rena.com/reports/2024-08-phi)): use `>=` instead of `>` in `_validateAndUpdateClaimState` (contest `PhiFactory.sol` line 711, commit `8c0985f`). The warden also suggested a separate setter for `uri`, `soulBounded`, and royalties. This PoC never calls such a setter; it calls `updateArtSettings` with `endTime = block.timestamp` and then `claim`, and the comparison is what makes that sequence fail. Phi's sponsor said they would delete `uri` and soulbound updates and that an intentional future `endTime` should reopen minting ([issue 54](https://github.com/code-423n4/2024-08-phi-findings/issues/54)). No fix commit is in `code-423n4/2024-08-phi`; the contest `main` still uses `>`. `EndTimeInPast` is left as it was.

**Verified with Foundry.** The patched copy is [patch/src/test/41090-h-04-forced-endtime-extension-in-updateartsettings-allows-at.sol](patch/src/test/41090-h-04-forced-endtime-extension-in-updateartsettings-allows-at.sol). [test/41090-h-04-forced-endtime-extension-in-updateartsettings-allows-at_patch.sol](test/41090-h-04-forced-endtime-extension-in-updateartsettings-allows-at_patch.sol) runs the same `Exploit` against it. The original [test/41090-h-04-forced-endtime-extension-in-updateartsettings-allows-at_exp.sol](test/41090-h-04-forced-endtime-extension-in-updateartsettings-allows-at_exp.sol) is the control.

```bash
cd 41090-h-04-forced-endtime-extension-in-updateartsettings-allows-at_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: attacker balance 500, `numberMinted` 1000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts `ArtEnded`; attacker balance 0; `numberMinted` 500; `endTime` stays 0 |
| `test_patched_refreshAtNowStaysClosedAndFutureWindowMints` (functionality) | PASS: `uri` and `soulBounded` update at `endTime == now` and the 500 claim reverts; 10 tokens mint one second before a future `endTime` (`numberMinted` 510); that end timestamp reverts; a past `endTime` still reverts `EndTimeInPast` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed claim check. "Go to the fix" stops on the `ArtEnded` comparison that reverts the residual claim.
