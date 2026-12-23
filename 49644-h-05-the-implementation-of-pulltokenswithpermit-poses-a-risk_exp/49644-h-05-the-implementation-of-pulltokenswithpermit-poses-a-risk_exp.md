# pullTokensWithPermit lets any caller spend a user's permit

> **Vulnerability classes:** vuln/access-control/permit-frontrun

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/49644-h-05-the-implementation-of-pulltokenswithpermit-poses-a-risk.md -->
<!-- date: 2024-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 BAKER taken from the victim. The attacker EOA ends holding all of it |
| **Vulnerable contract** | `VaultRouter.pullTokensWithPermit` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452EC016c4dc8c549E7fe6Ff4b26324Ea8b7A4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-12 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Permit signature is not bound to the caller |

## TL;DR

`pullTokensWithPermit` calls `permit` and then `transferFrom` and never checks that `msg.sender` is the token owner. A victim signs a permit that lets the router pull 1000 BAKER. An attacker submits that signature first, the tokens land on the router, and `sweepTokens` sends them to the attacker. The victim's own transaction then sees a used nonce. If the victim pulls and deposits instead, the router credits the victim and the attacker balance stays 0.

## The vulnerable code

```solidity
function pullTokensWithPermit(address owner, uint256 amount, uint256 deadline, uint8 v, bytes32 r, bytes32 s)
    external
{
    pulls = amount;
    token.permit(owner, address(this), amount, deadline, v, r, s);
    bool ok = token.transferFrom(owner, address(this), amount); // @> VULN: any caller spends the owner's permit and pulls the tokens
    require(ok, "pull");
}
```

## Root cause

The permit names the owner, the router, and the amount. It does not name the caller or the action that follows. The router applies the signature for whoever submitted it, then holds a bare token balance that `sweepTokens` pays to `msg.sender`.

## Preconditions

- The victim holds 1000 BAKER and has signed a permit for the router, value 1000, nonce 0.
- `pullTokensWithPermit` and `sweepTokens` are permissionless.
- The attacker sees the signature before the victim's transaction is mined.

## Attack walkthrough

1. The victim is minted 1000 BAKER.
2. The attacker calls `pullTokensWithPermit` with the victim's `v`, `r`, and `s`.
3. `permit` sets the router allowance and burns the nonce.
4. `transferFrom` moves 1000 from the victim to the router.
5. `sweepTokens` sends that balance to the exploit, which forwards it to the attacker EOA.
6. The control uses the same signature from the victim, then `deposit`. The victim's share balance is 1000 and the attacker still has 0.

## Diagrams

```mermaid
flowchart TD
    A["Victim signs a permit for 1000 BAKER"] --> B["Attacker calls pullTokensWithPermit"]
    B --> C["permit sets the router allowance"]
    C --> D["VULN: transferFrom pulls 1000 into the router"]
    D --> E["sweepTokens forwards 1000 to the attacker"]
    A --> F["Control: victim pulls and deposits"]
    F --> G["Victim is credited 1000 and the attacker has 0"]
```

## Impact

The victim loses 1000 BAKER. The attacker EOA receives the full amount. The victim cannot replay the same permit, because the nonce has already been consumed.

## Remediation

Do not expose a free-standing pull. Bind the permit to the caller's action, or require `msg.sender == owner`, and move the tokens straight into the user's deposit in the same call so they are never a bare router balance.

## Fix

**Remove the permit-based pull from the router.** `VaultRouter.pullTokensWithPermit` is deleted.
This is the fix BakerFi shipped ([PR-23](https://github.com/baker-fi/bakerfi-contracts/pull/23)):
the router's `PULL_TOKEN_WITH_PERMIT` command, its handler and the `UsePermitTransfers` mixin were
removed. Nothing else in the router changes: `sweepTokens`, `deposit` and the storage layout (the
now unused `pulls` slot stays) are as before.

```diff
-    function pullTokensWithPermit(address owner, uint256 amount, uint256 deadline, uint8 v, bytes32 r, bytes32 s)
-        external
-    {
-        pulls = amount;
-        token.permit(owner, address(this), amount, deadline, v, r, s);
-        bool ok = token.transferFrom(owner, address(this), amount); // @> VULN: any caller spends the owner's permit and pulls the tokens
-        require(ok, "pull");
-    }
+    // FIX: pullTokensWithPermit is removed. A permit signature does not name the caller,
+    // so the router no longer spends one on anybody's behalf.
```

The patched copy of the PoC's `Exploit` still sends the same `pullTokensWithPermit` calldata. It
goes through a one-function interface, because the patched router no longer declares that function:

```diff
-        router.pullTokensWithPermit(VICTIM, AMOUNT, DEADLINE, V, R, S);
+        IVaultRouterV1(address(router)).pullTokensWithPermit(VICTIM, AMOUNT, DEADLINE, V, R, S);
```

**Why it stops the exploit.** The attack needs the router to apply the victim's permit and pull the
1000 BAKER for whoever submits the signature, so that `sweepTokens` can hand them to the attacker.
With the fix, the router has no function for that selector and no fallback. The pull reverts with
empty data and `run()` reverts with it: the permit is never applied (the victim's nonce stays 0),
the victim keeps 1000 BAKER, the router holds 0 and the attacker ends with 0. A signature submitted
straight to the token's `permit` only sets an allowance that no router function spends.

**Provenance.** The Code4rena finding gave no code change, only that the router is not suitable
for permit-based token input. BakerFi removed the permit command (merge commit
[67f943e](https://github.com/baker-fi/bakerfi-contracts/commit/67f943e05baf38da14a9def43348ea768cf89dc4)),
and the mitigation review confirmed it. In this PoC the router's external `pullTokensWithPermit`
stands in for that command, so the patch deletes it. The Remediation above also suggests
requiring `msg.sender == owner`; that would stop the theft but not the griefing, because anyone can
still front-run the signature on the token itself and burn the victim's nonce.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/49644-h-05-the-implementation-of-pulltokenswithpermit-poses-a-risk.sol](patch/src/test/49644-h-05-the-implementation-of-pulltokenswithpermit-poses-a-risk.sol);
[test/49644-h-05-the-implementation-of-pulltokenswithpermit-poses-a-risk_patch.sol](test/49644-h-05-the-implementation-of-pulltokenswithpermit-poses-a-risk_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_frontrun_permit_steals_1000` (control, original code) | PASS: attacker EOA ends with 1000 BAKER, victim with 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with empty data; victim keeps 1000 BAKER, router and attacker hold 0, victim nonce 0 |
| `test_patched_leakedPermitCannotMoveFunds` | PASS: the attacker applies the signature on the token directly, the old pull call fails, `sweepTokens` finds 0; victim keeps 1000 |
| `test_patched_depositAndSweepStillWork` | PASS: tokens sent to the router are credited as 1000 shares by `deposit()`; `sweepTokens` returns a stray 1000 to its sender |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed router. "Go to the fix" opens the patched `VaultRouter` at
`contract VaultRouter {`: the removed function has no line left to run, so the red frame is the
router's dispatcher, which finds no `pullTokensWithPermit` and reverts; the `// FIX` comment
below marks where the function was.

## How to reproduce

```bash
cd 49644-h-05-the-implementation-of-pulltokenswithpermit-poses-a-risk_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/49644-h-05-the-implementation-of-pulltokenswithpermit-poses-a-risk.md
- Code4rena: https://code4rena.com/reports/2024-12-bakerfi-invitational
- Quoted function: https://github.com/code-423n4/2024-12-bakerfi/blob/3873b82ae8b321473f3afaf08727e97be0635be9/contracts/core/hooks/UsePermitTransfers.sol
