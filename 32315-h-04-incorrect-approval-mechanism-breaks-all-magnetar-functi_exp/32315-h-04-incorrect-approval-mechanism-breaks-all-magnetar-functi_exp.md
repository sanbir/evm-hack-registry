# Tapioca DAO — Magnetar grants YieldBox approval but markets only accept pearlmit

> **Vulnerability classes:** wrong-condition, permanent, access-roles

> **Reproduction:** self-contained Foundry PoC (only `forge-std`) — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC: [test/32315-h-04-incorrect-approval-mechanism-breaks-all-magnetar-functi_exp.sol](test/32315-h-04-incorrect-approval-mechanism-breaks-all-magnetar-functi_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/32315-h-04-incorrect-approval-mechanism-breaks-all-magnetar-functi.md -->
<!-- date: 2024-02 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Magnetar deposit/lend permanently fails — wrong approval mechanism vs pearlmit |
| **Protocol** | Tapioca DAO |
| **Vulnerable code** | `Magnetar` (see `@>` in synthetic) |
| **Finding** | Code4rena · #32315 |
| **Report** | [https://code4rena.com/reports/2024-02-tapioca](https://code4rena.com/reports/2024-02-tapioca) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/32315-h-04-incorrect-approval-mechanism-breaks-all-magnetar-functi.md) |
| **Status** | Audit finding — reproduced as a standalone local PoC |
| **Compiler** | `^0.8.24` |

---

## TL;DR

Magnetar grants YieldBox approval but markets only accept pearlmit. Harm demonstrated: **Magnetar deposit/lend permanently fails — wrong approval mechanism vs pearlmit**.

---

## The vulnerable code

See `test/32315-h-04-incorrect-approval-mechanism-breaks-all-magnetar-functi.sol` — the blamed line is marked `// @> VULN`.

---

## Root cause

See the synthetic header comment and the AuditVault finding for the full root-cause write-up. The Playground preserves the vulnerable line verbatim and asserts the concrete harm in `Exploit.run()`.

## Attack walkthrough

1. Deploy the reduced vulnerable system (CREATE order: MockERC20, MockYieldBox, Pearlmit, Singularity, Magnetar).
2. Seed the preconditions from the finding (approvals, balances, whitelist).
3. Execute the attack path; the `@>` line runs.
4. `require(...)` asserts the harm.

## Diagrams

```mermaid
flowchart TD
    A["Attacker / user drives entrypoint"] --> B["Vulnerable contract path"]
    B --> C["@> VULN line executes"]
    C --> D["Harm: Magnetar deposit/lend permanently fails — wrong approval mec"]
```

## Impact

Magnetar deposit/lend permanently fails — wrong approval mechanism vs pearlmit

## Taxonomy

- wrong-condition, permanent, access-roles

## Fix

**Grant Singularity a pearlmit approval before Magnetar lends into it.** `depositYBLendSGL()` now
grants Singularity a pearlmit (permitC) approval for the lent amount and approves pearlmit on the
asset for the same amount, then revokes both once `addAsset` has returned. The YieldBox approval is
kept. Nothing else changes: same storage layout, same interface. This follows the fix Tapioca
shipped ([tapioca-periph commit 0a03bbbd](https://github.com/tredesboi/tapioca-periph/commit/0a03bbbd04b30bcac183f1bae24d7f9fe9fd4103)).

```diff
     function depositYBLendSGL(Singularity sgl, address user, uint256 amount) external returns (bool ok) {
-        // FIX: pearlmit.approve(asset, singularity, amount) (or equivalent permitC grant)
-        yieldBox.setApprovalForAll(address(sgl), true); // @> VULN: YB approval, but SGL uses pearlmit
-
-        // No pearlmit approval is granted — so the call below reverts.
+        // FIX: also grant the pearlmit (permitC) approvals SGL pulls with, as Tapioca's fix does
+        yieldBox.setApprovalForAll(address(sgl), true); // YB approval, kept (Tapioca's fix keeps it too)
+        pearlmit.approve(address(sgl.asset()), address(sgl), amount); // FIX: permitC grant to SGL for this amount
+        sgl.asset().approve(address(pearlmit), amount); // FIX: pearlmit may move Magnetar's tokens
         try sgl.addAsset(address(this), user, amount) {
             ok = true;
         } catch {
             ok = false;
         }
+        pearlmit.approve(address(sgl.asset()), address(sgl), 0); // FIX: revoke any unused grant after the call
+        sgl.asset().approve(address(pearlmit), 0); // FIX: as Tapioca revokes pearlmit's approval after the call
     }
```

**Why it stops the exploit.** The harm is a bricked lend: Singularity's `addAsset` pulls only through
`pearlmit.transferFrom`, Magnetar granted only a YieldBox approval, so the pull reverted with
`Pearlmit: not approved` and the 100 tokens stayed on Magnetar. With the fix the pearlmit grant and
the pearlmit allowance cover the 100 tokens, `addAsset` succeeds and Singularity credits them. The
run's own check that the lend must fail (`require(!ok, ...)`) then reverts with
`harm: Magnetar deposit must fail without pearlmit approval` and the run is rolled back. Replaying
the same `depositYBLendSGL` call on the same state credits 100e18 in Singularity and leaves 0 on
Magnetar.

**Provenance.** The warden recommended giving approvals via `permitC` throughout Magnetar, and the
sponsor confirmed. Tapioca's fix, linked by the sponsor team on duplicate issue
[#160](https://github.com/code-423n4/2024-02-tapioca-findings/issues/160), adds
`pearlmit.approve(yieldBox, id, market, share, block.timestamp + 1)` and
`_setApprovalForYieldBox(address(pearlmit), yieldBox)` before each market call in the Magnetar asset,
collateral, mint and option modules, keeps the market's YieldBox approval, and calls
`_revertYieldBoxApproval(address(pearlmit), yieldBox)` afterwards. The reduction has no YieldBox share
layer between Magnetar and pearlmit, so the same three steps become a pearlmit grant to Singularity, an
ERC20 approval of pearlmit, and revoking both after the call. The reduction's pearlmit grants do not
expire, so the revoke also runs when the lend fails; without it a failed lend would leave a grant
that lets anyone pull Magnetar's tokens through `addAsset`. The upstream Tapioca-DAO repository is no
longer public; the link above is a fork that holds the same commit. In Tapioca's code the quoted
`_depositYBLendSGL` lends from the user's own YieldBox balance; the reduction lends tokens Magnetar
holds, which is the case the fix commit covers in the other modules.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/32315-h-04-incorrect-approval-mechanism-breaks-all-magnetar-functi.sol](patch/src/test/32315-h-04-incorrect-approval-mechanism-breaks-all-magnetar-functi.sol);
[test/32315-h-04-incorrect-approval-mechanism-breaks-all-magnetar-functi_patch.sol](test/32315-h-04-incorrect-approval-mechanism-breaks-all-magnetar-functi_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_magnetar_yb_approval_insufficient_for_pearlmit_sgl` (control, original code) | PASS: the YieldBox-only lend fails, 0 credited, 100 tokens stuck on Magnetar; the pearlmit control path then credits 100 |
| `test_buggy_path_alone_fails` (control, original code) | PASS: `depositYBLendSGL` returns false, 0 credited |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `harm: Magnetar deposit must fail without pearlmit approval`; the same call then credits 100e18 in Singularity, Magnetar holds 0 |
| `test_patched_lendGrantsOnlyTheLentAmount` (functionality) | PASS: lends of 4 and 6 credit 10; both approvals end at 0; a direct pull through `addAsset` reverts with `Pearlmit: not approved`; a lend larger than Magnetar's balance returns false and leaves no grant open |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed code. "Go to the fix" stops on the new pearlmit grant in
`depositYBLendSGL()`, right before Singularity pulls the tokens.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/32315-h-04-incorrect-approval-mechanism-breaks-all-magnetar-functi.md)
- [Code4rena report](https://code4rena.com/reports/2024-02-tapioca)
- Reduced from: `Tapioca-DAO/tapioca-periph MagnetarAssetCommonModule._depositYBLendSGL`
