# StaticHyVM — delegatecall to an account with no code returns success

> **Vulnerability classes:** vuln/logic/missing-check · vuln/dependency/unsafe-external-call

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/29658-lack-of-contract-existence-check-on-statichyvm-trailofbits-n.md -->
<!-- date: 2023-06 -->

> **Reproduction:** Cheatcode-free. `doDelegateCall` is the audited function. `hyvm` is an address with no code. The delegatecall returns success, the guard payload never runs, and a vault that treats success as permission transfers 1,000 tokens. The same call with a `code.length` check reverts and the control vault keeps its 1,000.

## Key info

| | |
|---|---|
| **Loss** | 1,000 vault tokens released (`output.txt:8`). The control vault still holds 1,000 (`output.txt:9`). |
| **Vulnerable contract** | `StaticHyVM.doDelegateCall` |
| **Attacker** | Any caller of a consumer that treats a successful HyVM call as authorization |
| **Attack contract** | `Exploit.run` |
| **Attack tx** | Local synthetic, one transaction |
| **Chain · date** | Trail of Bits Nested / Tetris HyVM review, June 2023 |
| **Compiler** | solc 0.8.27, cancun, via_ir |
| **Bug class** | Missing contract-existence check on delegatecall |

## TL;DR

`doDelegateCall` delegatecalls `hyvm` and reverts only when the call returns `success == false`. The EVM reports success for an account that has no code and runs nothing. If `hyvm` was destroyed, or was never deployed, every call still "succeeds". A vault that releases funds on that success sends 1,000 tokens. Checking `hyvm.code.length` first reverts, and those tokens stay.

## The vulnerable code

From the review, `StaticHyVM.sol` lines 30–36:

```solidity
function doDelegateCall(bytes calldata payload) public returns (bytes memory) {
    if (msg.sender != address(this)) revert OnlySelf();
    // @> VULN: hyvm has no code; delegatecall still returns success and the guard payload never executes
    // FIX: if (hyvm.code.length == 0) revert EmptyCode();
    (bool success, bytes memory data) = hyvm.delegatecall(payload);
    if (!success) revert DelegateFailed();
    return data;
}
```

`OnlySelf` is unchanged. The call is reached through `run`, which does `this.doDelegateCall(payload)`.

## Root cause

`delegatecall` to an empty account is defined to return success and empty return data. The function checks `success` and does not check that `hyvm` has code. A payload that was supposed to revert, or to set a flag, is skipped, and the caller continues.

## Preconditions

- `hyvm` is `0x000000000000000000000000000000000000bEEF`. It has no runtime code.
- The payload is `0x01`, a guard a real hyvm would have to execute.
- Two vaults each hold 1,000 tokens. Both release their balance only after `run` returns.
- The control runner is the same function plus `if (hyvm.code.length == 0) revert EmptyCode()`.

## Attack walkthrough

1. Mint 1,000 tokens into each vault.
2. The open vault calls `StaticHyVM.run`.
3. `doDelegateCall` delegatecalls the empty address. `success` is true. `DelegateFailed` is not thrown.
4. The vault transfers 1,000 tokens to the caller (`output.txt:8`). Its balance is 0.
5. The control vault calls the checked runner. `code.length == 0` reverts `EmptyCode` before the delegatecall.
6. The control vault still holds 1,000 (`output.txt:9`).

## Diagrams

```mermaid
flowchart TD
    A["Vault holds 1000 tokens"] --> B["withdraw calls StaticHyVM.run"]
    B --> C["doDelegateCall delegatecalls hyvm"]
    C --> D["hyvm has no code so success is true"]
    D --> E["Vault transfers 1000 to the caller"]
    E --> F["Checked runner sees code.length zero and reverts"]
    F --> G["Control vault still holds 1000"]
```

## Impact

The caller receives 1,000 tokens that the missing guard was supposed to keep in the vault. The call did not execute the payload. The codesize check stops the same withdrawal.

## Remediation

Before `delegatecall`, require `hyvm.code.length != 0`. Do not treat a successful low-level call to an empty account as an executed payload.

## Fix

**Check that hyvm has code before delegatecalling it.** `doDelegateCall` now reverts with
`AddressNotContract(hyvm)` when `hyvm.code.length == 0`. This is the fix HyVM shipped after the
review ([commit 7791799, PR #47](https://github.com/oguimbal/HyVM/commit/77917993e4ea40508ee55714d0947f5c3733663e)).
The patch also declares the `AddressNotContract` error, which the real contract already had. The
storage layout, the external interface, `run`, the `OnlySelf` guard and the `DelegateFailed`
path are unchanged.

```diff
     error OnlySelf();
     error DelegateFailed();
-
+    error AddressNotContract(address addr); // FIX: error used by the existence check below
     constructor(address _hyvm) {
         hyvm = _hyvm;
     }
@@
     function doDelegateCall(bytes calldata payload) public returns (bytes memory) {
         if (msg.sender != address(this)) revert OnlySelf();
-        // @> VULN: hyvm has no code; delegatecall still returns success and the guard payload never executes
-        // FIX: if (hyvm.code.length == 0) revert EmptyCode();
+        // FIX (HyVM #47): an account with no code makes delegatecall "succeed" without running anything
+        if (hyvm.code.length == 0) revert AddressNotContract(hyvm);
         (bool success, bytes memory data) = hyvm.delegatecall(payload);
         if (!success) revert DelegateFailed();
         return data;
```

**Why it stops the exploit.** The attack relies on the delegatecall to `0xbeef`, which has no
code, returning success. With the fix, `doDelegateCall` reverts with
`AddressNotContract(0x000000000000000000000000000000000000bEEF)` before the delegatecall. The
revert propagates through `run()` and `Vault.withdraw`, so the open vault never sends its 1,000
tokens. When a vault is funded with 1,000 and the same withdraw is made against the patched
runner, the call reverts and the vault still holds 1,000. A hyvm that has code still runs the
payload and returns its data.

**Provenance.** Trail of Bits recommended a contract existence check before the `delegatecall`.
HyVM added it in `doDelegateCall` in commit 7791799, and the patch copies that line. The real
`StaticHyVM` also checks code size in its constructor, but that check predates the fix commit
and is not added here: it cannot catch a hyvm that is destroyed after deployment, which is the
case the finding describes. The PoC's `StaticHyVMChecked` control runner is left as it is.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/29658-lack-of-contract-existence-check-on-statichyvm-trailofbits-n.sol](patch/src/test/29658-lack-of-contract-existence-check-on-statichyvm-trailofbits-n.sol).
[test/29658-lack-of-contract-existence-check-on-statichyvm-trailofbits-n_patch.sol](test/29658-lack-of-contract-existence-check-on-statichyvm-trailofbits-n_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_empty_hyvm_delegatecall_releases_vault` (control, original code) | PASS: 1,000 vault tokens released to the caller, control vault keeps 1,000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `AddressNotContract(0xbeef)`, nothing stolen. A vault funded with 1,000 keeps all 1,000 when the same withdraw is attempted |
| `test_patched_hyvmWithCodeStillRuns` (functionality) | PASS: with a hyvm that has code, the payload runs and its data comes back, and an honest withdraw releases 1,000 |
| `test_patched_failingPayloadAndOnlySelfUnchanged` (functionality) | PASS: a rejecting payload still reverts with `DelegateFailed` and the vault keeps 1,000. A direct `doDelegateCall` still reverts with `OnlySelf` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed StaticHyVM. "Go to the fix" stops on the code-size check that now
reverts.

## How to reproduce

```bash
cd 29658-lack-of-contract-existence-check-on-statichyvm-trailofbits-n_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/29658-lack-of-contract-existence-check-on-statichyvm-trailofbits-n.md
- Trail of Bits review: https://github.com/trailofbits/publications/blob/master/reviews/2023-06-nestedfinance-tetrishyvm-securityreview.pdf
- Report date: June 2023, from the review filename
