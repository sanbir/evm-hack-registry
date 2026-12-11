# Global Interlink — release pays the caller, not the whitelisted user

> **Vulnerability classes:** vuln/logic/missing-check · vuln/access-control/missing-auth

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44578-tx-sender-can-steal-the-released-tokens-of-any-whitelisted-u.md -->
<!-- date: 2023-03 -->

## Key info

| | |
|---|---|
| **Protocol** | Global Interlink |
| **Finding** | Zokyo, March 2023, AuditVault 44578 |
| **Vulnerable code** | `release` transfers to `msg.sender` |
| **Harm** | The caller receives 1000. The whitelisted receiver receives 0. |
| **Chain** | local synthetic (audited vesting rule) |

## TL;DR

`release(receiver)` checks that `receiver` is whitelisted and computes that account's vested amount. The transfer then pays `msg.sender`. Any caller can name a whitelisted user and take the release.

The victim is whitelisted for 1000. The vesting contract holds 1000. `release(victim)` pays the caller 1000. The victim's balance stays 0. The contract is empty.

`releaseToReceiver` on the same allocation pays the victim. The caller of that function receives 0.

## The vulnerable code

```solidity
require(whitelisted[receiver], "whitelist");
amount = allocation[receiver] - released[receiver];
require(amount > 0, "zero");
released[receiver] = allocation[receiver];
// @> VULN: the transfer pays the caller, not the whitelisted receiver.
token.transfer(msg.sender, amount);
```

The audited source is `token_vesting.move`. The transfer at the end of `release` uses the transaction sender. This Solidity reduction keeps that split: the checked address and the paid address are not the same.

## Root cause

The whitelist and the vested math are keyed by the `receiver` argument. The token movement is keyed by `msg.sender`. Nothing requires those two addresses to match, so the function is a pull of anyone's vested balance.

## Preconditions

The victim is whitelisted with allocation 1000, and the contract holds those tokens. The caller is not the victim. One transaction.

## Attack walkthrough

1. Confirm the victim is whitelisted and the allocation is 1000.
2. Call `release(victim)`.
3. The transfer sends 1000 to the caller.
4. The caller holds 1000. The victim holds 0. The vesting contract holds 0.

Control calls `releaseToReceiver(victim)`. The victim holds 1000. The caller holds 0.

## Diagrams

```mermaid
flowchart TD
    A["Victim is whitelisted for 1000"] --> B["Caller invokes release on that victim"]
    B --> C["VULN: transfer pays msg.sender"]
    C --> D["Caller holds 1000"]
    D --> E["Victim holds 0"]
    E --> F["Paying the receiver would have reversed those two balances"]
```

## Impact

The whitelisted user loses 1000 vested tokens. The caller who is not on the whitelist receives them.

## Remediation

Transfer to `receiver`, or require `msg.sender == receiver` and drop the address argument.

## Fix

**Require the caller of release to be the whitelisted receiver.** `release(receiver)` gets one
`require(msg.sender == receiver, "not receiver")` right after the whitelist check, so the account
whose allocation is checked and the account that is paid are always the same. The function
signature, the storage layout and `releaseToReceiver` are unchanged; the old `@> VULN` comment is
dropped, which keeps the transfer on line 44.

```diff
     function release(address receiver) external returns (uint256 amount) {
         require(whitelisted[receiver], "whitelist");
+        require(msg.sender == receiver, "not receiver"); // FIX: only the receiver releases its own vesting
         amount = allocation[receiver] - released[receiver];
         require(amount > 0, "zero");
         released[receiver] = allocation[receiver];
-        // @> VULN: the transfer pays the caller, not the whitelisted receiver.
         token.transfer(msg.sender, amount);
     }
```

**Why it stops the exploit.** The attack is a third party calling `release(victim)` and being
paid as `msg.sender`. With the fix the whitelist check still passes, but the caller is the
exploit contract, not the victim, so `release` reverts with `not receiver` before anything is
written or transferred. The caller gets 0, `released[victim]` stays 0 and the vesting contract
keeps the victim's 1000. The victim can still call `release` and receives the 1000.

**Provenance.** Zokyo's recommendation in the
[Global Interlink report](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2023-03-27-Global%20Interlink.md):
check that the transaction sender equals `receiver`, or drop the `receiver` parameter and use
the caller. The report marks the issue Resolved but links no fix commit, and the
`token_vesting.move` sources are not public, so the patch applies the first option to this
Solidity reduction.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/44578-tx-sender-can-steal-the-released-tokens-of-any-whitelisted-u.sol](patch/src/test/44578-tx-sender-can-steal-the-released-tokens-of-any-whitelisted-u.sol);
[test/44578-tx-sender-can-steal-the-released-tokens-of-any-whitelisted-u_patch.sol](test/44578-tx-sender-can-steal-the-released-tokens-of-any-whitelisted-u_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_sender_takes_the_release` (control, original code) | PASS: caller receives 1000, victim receives 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `not receiver`; caller 0, vesting keeps 1000, nothing marked released |
| `test_patched_receiverReleasesOwnTokens` (functionality) | PASS: the victim releases its own 1000; a second release reverts with `zero`; a non-whitelisted caller still reverts with `whitelist` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vesting contract. "Go to the fix" stops on the new check that
reverts because the caller is not the receiver.

## How to reproduce

```bash
cd 44578-tx-sender-can-steal-the-released-tokens-of-any-whitelisted-u_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/44578-tx-sender-can-steal-the-released-tokens-of-any-whitelisted-u.md
- Zokyo report: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2023-03-27-Global%20Interlink.md
- `token_vesting.move` `release`, as described in that report. The Move sources are not in the finding. The paid-address mismatch is.
