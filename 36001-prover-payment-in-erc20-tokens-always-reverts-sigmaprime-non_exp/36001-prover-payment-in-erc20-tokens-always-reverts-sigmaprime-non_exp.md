# Taiko — ERC20 prover payment always reverts

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/wrong-condition

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/36001-prover-payment-in-erc20-tokens-always-reverts-sigmaprime-non_exp.sol](test/36001-prover-payment-in-erc20-tokens-always-reverts-sigmaprime-non_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/36001-prover-payment-in-erc20-tokens-always-reverts-sigmaprime-non.md -->
<!-- date: 2024-02 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — an ERC20 prover fee of **100 FEE** reverts inside `proposeBlock`. The prover is paid **0**. The **100 FEE** stays with the proposer |
| **Protocol** | Taiko `AssignmentHooks.onProposedBlock` |
| **Vulnerable code** | `transferFrom(msg.sender, blk.assignedProver, proverFee)` |
| **Bug class** | The ERC20 pull uses TaikoL1 as the token sender |
| **Finding** | Sigma Prime — Taiko review, February 2024 · id 36001 |
| **Report** | [Sigma Prime Taiko review](https://github.com/sigp/public-audits/blob/master/reports/taiko/review.pdf) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/36001-prover-payment-in-erc20-tokens-always-reverts-sigmaprime-non.md) |
| **Status** | Fixed by pulling the fee from the proposer (PR 15486). Reproduced here as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`AssignmentHooks.onProposedBlock` pays the assigned prover. For ETH it sends `msg.value`. For an ERC20 it calls `transferFrom` with `msg.sender` as the source.

The hook is invoked by `TaikoL1`, so `msg.sender` is `TaikoL1`. The proposer holds the **100 FEE** and has approved the hook. `TaikoL1` holds **0**. The pull reverts, `proposeBlock` reverts, and the prover receives **0**.

`run()` does not warp. Nothing in the path reads `block.timestamp`.

## The vulnerable code

```solidity
unchecked {
    refund = msg.value - input.tip;
}
// Paying ERC20 tokens
IERC20(assignment.feeToken).transferFrom(msg.sender, blk.assignedProver, proverFee); // @> VULN
```

`msg.sender` is `TaikoL1` because of the `onlyFromNamed("taiko")` caller. The intended source is the proposer, who holds the balance and the approval.

The fixed call passes `proposer` instead of `msg.sender`. The control hook does that and the prover receives **100 FEE**.

## Root cause

The ETH branch can pay out of `msg.value`, which really did come from the transaction sender. The ERC20 branch copied that shape and named `msg.sender` as the token source. The hook's caller is the protocol contract, not the proposer, so the token source and the funded account are different addresses.

## Preconditions

- The assignment's `feeToken` is an ERC20, not `address(0)`.
- `TaikoL1` calls `onProposedBlock`. The proposer is a separate account.
- The proposer holds **100 FEE** and has approved the hook. `TaikoL1` holds none of the token.
- The tip is 0, so the ETH check does not revert before the token pull.
- No timestamp change happens inside `run()`.

## Attack walkthrough

1. Mint **100 FEE** to the proposer and approve the hook for that amount.
2. `TaikoL1.proposeBlock` calls `onProposedBlock`. `msg.sender` inside the hook is `TaikoL1`.
3. The ERC20 branch calls `transferFrom(TaikoL1, prover, 100 FEE)`.
4. The token rejects the pull because `TaikoL1`'s balance is 0. The propose call reverts.
5. The prover's balance is **0**. The proposer still holds **100 FEE**.

Control: the same mint and approval, with `transferFrom(proposer, prover, 100 FEE)`. The prover receives **100 FEE** and the proposer is left at **0**.

## Diagrams

```mermaid
flowchart TD
  A["Proposer holds 100 FEE and approves the hook"] --> B["TaikoL1 calls onProposedBlock"]
  B --> C["Hook calls transferFrom with msg.sender"]
  C --> D["msg.sender is TaikoL1 and holds 0 FEE"]
  D --> E["The token pull reverts"]
  E --> F["Prover is paid 0 and the 100 FEE stays"]
```

## Impact

A proposer who chose an ERC20 prover fee cannot propose. The assigned prover is paid **0** instead of **100 FEE**, and the **100 FEE** remains on the proposer. The parent `proposeBlock` reverts with the hook.

## Remediation

Pass the proposer as the `transferFrom` source. The proposer is the account that holds the fee and the approval.

## Fix

**Pull the ERC20 prover fee from the proposer, not from TaikoL1.** The `transferFrom` in the
ERC20 branch of `onProposedBlock` now names `proposer` as the source instead of `msg.sender`.
That is the only code change: the ETH branch, the tip check, the refund, the storage layout and
the interface are as before. This is the fix Taiko shipped in
[taiko-mono PR 15486](https://github.com/taikoxyz/taiko-mono/pull/15486).

```diff
             // Paying ERC20 tokens
-            // @> VULN: transferFrom sender is msg.sender (TaikoL1), not the proposer
-            IERC20(assignment.feeToken).transferFrom(msg.sender, blk.assignedProver, proverFee);
-            // FIX: IERC20(assignment.feeToken).transferFrom(proposer, blk.assignedProver, proverFee);
+            // FIX: the fee is pulled from the block proposer, who holds it and approved the hook.
+            IERC20(assignment.feeToken).transferFrom(proposer, blk.assignedProver, proverFee);
+            // TaikoL1 (msg.sender) holds no FEE and gave no approval, so it is not the source.
         }
```

**Why it stops the exploit.** The harm is the revert: the pull names `TaikoL1`, which holds
0 FEE and no allowance, so `proposeBlock` fails and the prover is paid 0 while 100 FEE stays on
the proposer. With the fix the pull names the proposer, who holds 100 FEE and approved the hook
for 100, so `proposeBlock` completes and the prover receives 100 FEE. The PoC's `run()` requires
the payment to have reverted; on the patched code it did not, so `run()` reverts with
`payment should revert` and is rolled back. Replaying the same mint, approval and `proposeBlock`
on the same contracts pays the prover 100 FEE and leaves the proposer at 0.

**Provenance.** Sigma Prime recommended replacing `msg.sender` with the proposer. Taiko's
PR 15486 (merge commit `a394abd`) changed the ERC20 branch to
`safeTransferFrom(meta.coinbase, blk.assignedProver, proverFee)`; `LibProposing` sets
`meta.coinbase` to the `msg.sender` of `proposeBlock`, i.e. the proposer. This synthetic hands
the proposer to the hook as the `proposer` argument, so the patch uses that argument. The PR's
other `AssignmentHook` changes (liveness-bond recipient, assignment hash fields, refund
recipient) belong to other findings and are not included.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/36001-prover-payment-in-erc20-tokens-always-reverts-sigmaprime-non.sol](patch/src/test/36001-prover-payment-in-erc20-tokens-always-reverts-sigmaprime-non.sol);
[test/36001-prover-payment-in-erc20-tokens-always-reverts-sigmaprime-non_patch.sol](test/36001-prover-payment-in-erc20-tokens-always-reverts-sigmaprime-non_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_erc20_payment_reverts_and_fee_stays` (control, original code) | PASS: `proposeBlock` reverts; prover paid 0, 100 FEE stays on the proposer |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `payment should revert`; the same steps replayed pay the prover 100 FEE, proposer left at 0, `TaikoL1` charged 0 |
| `test_patched_paymentPathsStillWork` (functionality) | PASS: ETH branch refunds 0.5 ETH and rejects a short payment; ERC20 branch pays 60 FEE with a 0.75 ETH refund; a pull beyond the allowance and a tip above `msg.value` still revert |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed hook. "Go to the fix" stops on the `transferFrom` that now pulls from
the proposer.

## Sources

- [AuditVault finding 36001](https://github.com/Auditware/AuditVault/blob/main/findings/36001-prover-payment-in-erc20-tokens-always-reverts-sigmaprime-non.md)
- [Sigma Prime Taiko review, February 2024](https://github.com/sigp/public-audits/blob/master/reports/taiko/review.pdf)
- Fix described by the finding: taiko-mono PR 15486, which pulls the ERC20 fee from the block proposer

### Taxonomy

- `severity/high`
- `vuln/dos/frozen-funds`
- `vuln/logic/wrong-condition`
