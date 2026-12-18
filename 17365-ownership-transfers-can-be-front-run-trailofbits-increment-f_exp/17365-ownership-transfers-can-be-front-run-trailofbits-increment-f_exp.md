# transferPerpOwner can be front-run, then the new perp pulls the reserves

> **Vulnerability classes:** vuln/access-control/missing-auth

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/17365-ownership-transfers-can-be-front-run-trailofbits-increment-f.md -->
<!-- date: 2022-09 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1,000 UA pulled by the front-runner |
| **Vulnerable contract** | `PerpOwnable.transferPerpOwner` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2022-09 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | First caller of an unauthenticated transfer becomes the privileged owner |

## TL;DR

`transferPerpOwner` sets `perp` on the first call. Anyone can be that caller. Eve calls it with her own address. The admin's call then reverts `OwnershipAlreadyClaimed`. Eve is the only address allowed to pull the virtual-token reserves, and she pulls 1,000 UA to the attacker. A two-step transfer ignores Eve: she cannot nominate and she cannot accept. The admin nominates the market, the market accepts, and the market pulls the same 1,000 UA to the treasury.

## The vulnerable code

```solidity
function transferPerpOwner(address recipient) external virtual {
    if (recipient == address(0)) revert PerpOwnable_TransferZeroAddress();
    // @> VULN: the first caller sets perp. No role and no accept step.
    if (perp != address(0)) revert PerpOwnable_OwnershipAlreadyClaimed();
    perp = recipient;
    emit PerpOwnerTransferred(msg.sender, recipient);
}
```

`pull` then pays the reserves, and it requires `msg.sender == perp`.

## Root cause

The function is external and the only state check is that `perp` is still unset. The caller is not required to be the admin, the market, or a pre-committed nominee. The first transaction in the mempool wins the role, and every later claim reverts.

## Preconditions

- `perp` is unset. That is the deployment state the review describes, before the admin points the virtual token at the perpetual market.
- The contract holds 1,000 UA. `pull` sends that balance and is gated by `perp`.

## Attack walkthrough

1. 1,000 UA is minted into `PerpOwnable` ([output.txt](output.txt)). `perp` is address zero.
2. Eve calls `transferPerpOwner(eve)`. The unset check does not revert. `perp` becomes Eve. The transfer event records her.
3. The admin calls `transferPerpOwner(treasury)`. It reverts `OwnershipAlreadyClaimed`.
4. Eve calls `pull(attacker, 1000 ether)`. The `msg.sender == perp` check passes. The attacker balance is 1,000 UA and the contract balance is 0.
5. Control: Eve's `transferPerpOwner` reverts because she is not the admin, and her `acceptPerpOwner` reverts because she was not nominated. Her `pull` reverts. The admin nominates the market. The market accepts and pulls the 1,000 UA to the treasury. The attacker's balance stays 0.

## Diagrams

```mermaid
flowchart TD
    Fund[PerpOwnable holds 1000 UA and perp is unset] --> Front[Eve calls transferPerpOwner with her own address]
    Front --> Set[The unset check lets her become perp]
    Set --> Admin[The admin claim reverts as already claimed]
    Admin --> Pull[Eve pulls the 1000 UA to the attacker]
    Pull --> Two[A two-step accept blocks Eve and the nominee pulls instead]
```

## Impact

The attacker receives 1,000 UA (`1000000000000000000000` base units). The admin never becomes `perp`. On the two-step contract Eve cannot complete the transfer, and the 1,000 UA is pulled by the nominated market to the treasury instead.

## Remediation

Replace the one-shot assignment with a two-step transfer. Only the admin may nominate. Only the nominee may accept, and only that acceptance writes `perp`.

## Fix

**Make the deployer perp at construction and restrict transferPerpOwner to the current perp.**
The constructor sets `perp` to the deployer, and `transferPerpOwner` reverts unless the caller is
the current `perp`. This is the fix Increment shipped in the released
[`PerpOwnable.sol`](https://github.com/Increment-Finance/increment-protocol/blob/e7e9938288e4c07df741f09b62e027188c0e92a6/contracts/utils/PerpOwnable.sol).
Storage layout and the external interface are unchanged. No state variable or error is added.

```diff
     constructor(Token ua_) {
         ua = ua_;
+        perp = msg.sender; // FIX: the deployer holds perp from construction
+        emit PerpOwnerTransferred(address(0), msg.sender);
     }
 
     function transferPerpOwner(address recipient) external virtual {
         if (recipient == address(0)) revert PerpOwnable_TransferZeroAddress();
-        // @> VULN: the first caller sets perp. No role and no accept step.
-        if (perp != address(0)) revert PerpOwnable_OwnershipAlreadyClaimed();
+        // FIX: onlyPerp. Only the current perp (the deployer) can hand perp on.
+        if (msg.sender != perp) revert PerpOwnable_NotPerp();
         perp = recipient;
         emit PerpOwnerTransferred(msg.sender, recipient);
     }
```

**Why it stops the exploit.** The attack needs `perp` to be unset when Eve calls
`transferPerpOwner`. After the fix there is never an unset window: the deployer (the PoC's
`Exploit`, acting as the admin) is `perp` from the constructor on. Eve's call reverts
`PerpOwnable_NotPerp`. The revert unwinds `run()`, so Eve never becomes `perp`, `pull` is never
reached and the attacker receives 0 UA instead of 1,000. The deployer can still hand `perp` to the
market once, and after that only the market holds the role.

**Provenance.** Trail of Bits (TOB-INC-5) recommended moving the logic into `Perpetual` and gating
`transferPerpOwner` with `hasRole` for the manager or governance role. The published report has no
fix log. Increment's public repository has the audited `PerpOwnable` at commit `9e63bd0`
("trail-of-bits-final-report") and the fixed one at `e7e9938` ("initial release"). The release
makes the deployer `perp` in the constructor, puts `onlyPerp` on `transferPerpOwner` and drops the
`OwnershipAlreadyClaimed` check. The patch applies that change. For the `onlyPerp` check it reuses
the PoC's existing `PerpOwnable_NotPerp` error (the same one `pull` uses) instead of adding
Increment's `PerpOwnable_NotOwner`. `PerpOwnableTwoStep`, the write-up's control model, is left
unchanged in the patched copy.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/17365-ownership-transfers-can-be-front-run-trailofbits-increment-f.sol](patch/src/test/17365-ownership-transfers-can-be-front-run-trailofbits-increment-f.sol);
[test/17365-ownership-transfers-can-be-front-run-trailofbits-increment-f_patch.sol](test/17365-ownership-transfers-can-be-front-run-trailofbits-increment-f_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_eve_claims_perp_and_pulls_1000` (control, original code) | PASS: Eve is `perp`, the attacker pulls 1,000 UA |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts `PerpOwnable_NotPerp`; `perp` stays the deployer, the attacker holds 0 UA |
| `test_patched_fundedBookStaysWithDeployer` | PASS: with 1,000 UA in the book, Eve's `take` and `grab` both revert and the reserves stay |
| `test_patched_deployerHandsPerpToMarket` (functionality) | PASS: the deployer transfers `perp` to the market, the market pulls 1,000 UA, and neither the old deployer nor Eve can move `perp` again |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the `onlyPerp` check that rejects
Eve.

## How to reproduce

```bash
cd evm-hack-registry/17365-ownership-transfers-can-be-front-run-trailofbits-increment-f_exp
forge test -vv
```

## Sources

- [AuditVault finding 17365](https://github.com/Auditware/AuditVault/blob/main/findings/17365-ownership-transfers-can-be-front-run-trailofbits-increment-f.md)
- [Trail of Bits, Increment Protocol review, September 2022](https://github.com/trailofbits/publications/blob/master/reviews/2022-09-incrementprotocol-securityreview.pdf) (`contracts/utils/PerpOwnable.sol`)
- [Synthetic](test/17365-ownership-transfers-can-be-front-run-trailofbits-increment-f.sol)
