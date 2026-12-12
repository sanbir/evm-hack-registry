# Remora Pledge: `pledge` spends a victim's stablecoin because it never checks `msg.sender == data.signer`

> **Vulnerability classes:** access-control/missing-auth, loss-of-funds/indirect-loss, frontrun-exposure
>
> **Reproduction:** A faithful minimal reproduction of the finding — the vulnerable `PledgeManager.pledge` non-permit path is reproduced VERBATIM (marked `@>`), deployed locally, no fork. An attacker calls `pledge` with `data.signer = victim` and drains $1,000 of the victim's stablecoin through the victim's standing ERC20 approval, without the victim's consent.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61175-attacker-can-make-pledge-on-behalf-of-users-if-those-users-h.md -->
<!-- date: 2025-07 -->

## Root cause

`PledgeManager.pledge` pulls tokens from a caller-supplied `data.signer` via `transferFrom(signer, ...)`. Users approve the manager up front (often a max approval), so the pull succeeds against that standing allowance. In the non-permit path the function never checks that the caller is the account being spent — `msg.sender == data.signer` is missing — so anyone can pledge on anyone's behalf.

```solidity
function pledge(PledgeData calldata data) external {
    address signer = data.signer;
    uint256 finalStablecoinAmount = data.stablecoinAmount;

    if (data.usePermit) {
        // permit path binds the signature to `signer` (nonce/deadline/domain)
        // (omitted in this synthetic double; the bug is in the else path)
    }
    // @> MISSING: else if (msg.sender != signer) revert MsgSenderNotSigner();

    // Pull the signer's stablecoin using their standing approval. Because
    // the caller is never checked, an attacker triggers this spend.
    MiniToken(stablecoin).transferFrom(signer, address(this), finalStablecoinAmount); // @>

    pledgedOf[signer] += finalStablecoinAmount;
}
```

The permit path is safe: `IERC20Permit::permit` binds the signature to `signer` via nonce, deadline and domain separator. The manual-approval path has no equivalent binding, so the standing `approve` is the only gate — and it is not one, because `transferFrom` runs with `msg.sender = PledgeManager` regardless of who called `pledge`.

## Why it's exploitable here

- **Attacker-controlled input:** `data.signer` and `data.stablecoinAmount` come straight from calldata — the attacker names the victim and picks how much to spend.
- **No guard on the spend path:** the non-permit branch has zero authorization; nothing requires the caller to be `data.signer`.
- **The victim funds the loss:** the pull runs against the victim's own open approval, so the victim's stablecoin is spent without their knowledge or consent.
- **Systemic reach:** any account that ever left a non-zero (commonly max) approval to `PledgeManager` is exploitable by any external caller, at any time.

## Attack path

```mermaid
flowchart TD
    A["Victim approves PledgeManager to spend stablecoin"] --> B["Open allowance sits idle on-chain"]
    B --> C["Attacker crafts PledgeData with signer = victim"]
    C --> D["Attacker calls pledge(data) - not the victim"]
    D --> E["pledge skips missing msg.sender == signer check"]
    E --> F["transferFrom(victim, manager, amount) drains victim via open approval"]
    F --> G["Manager sweeps pulled stablecoin to attacker"]
```

## Marked-line walkthrough (Playground)

1. **Line 100** — `finalStablecoinAmount = data.stablecoinAmount` reads the amount from caller-supplied `data` (with `data.signer` = the victim); the attacker chooses how much of the victim to spend.
2. **Line 110 (VULN)** — `transferFrom(signer, address(this), finalStablecoinAmount)` spends the victim's stablecoin through their standing approval, with no `msg.sender == signer` check gating it.
3. **Line 118** — `sweep` forwards the pulled stablecoin out to the attacker EOA, realizing the victim's loss as the attacker's profit.

## PoC

```bash
cd 61175-attacker-can-make-pledge-on-behalf-of-users-if-those-users_exp
forge test -vv
```

The exploit test asserts the attacker ends with 1,000e6 (`$1,000`) USDX pulled from the victim — victim balance goes 1,000e6 → 0 and attacker profit == 1,000e6 — while the fixed-variant control (`PledgeManagerFixed`, which enforces `msg.sender == data.signer` in the non-permit path) reverts with `MsgSenderNotSigner()` so no tokens move. Served at `/hacks/61175-attacker-can-make-pledge-on-behalf-of-users-if-those-users/`.

## Remediation

In the non-permit path, enforce that the caller is the account being spent (or, like `refundTokens`, always operate on `msg.sender`):

```diff
        if (data.usePermit) {
            IERC20Permit(stablecoin).permit(
                signer,
                address(this),
                finalStablecoinAmount,
                block.timestamp + 300,
                data.permitV,
                data.permitR,
                data.permitS
            );
        }
+       else if (msg.sender != signer) revert MsgSenderNotSigner();
```

Remora fixed this in commit [`e3bda7c`](https://github.com/remora-projects/remora-smart-contracts/commit/e3bda7c78321febb0e2f37b29912ba24c9e04343) by always using `msg.sender` and removing the permit method entirely.

## Fix

**Always pledge from msg.sender instead of the caller-supplied signer.** `pledge()` sets
`signer = msg.sender` and no longer reads `data.signer`; the token pull and the `pledgedOf`
credit both use that value. Everything else is unchanged: the `PledgeData` struct, the external
interface, the storage layout and the rest of the file. This is the approach Remora shipped
(commit [`e3bda7c`](https://github.com/remora-projects/remora-smart-contracts/commit/e3bda7c78321febb0e2f37b29912ba24c9e04343), verified by Cyfrin).

```diff
-    // VULNERABLE: never enforces msg.sender == data.signer in the non-permit
-    // path, so anyone can pledge on behalf of any account with an open approval.
+    // FIXED: the pledger is always msg.sender (Remora's fix), so a caller can
+    // only spend an approval it gave itself; data.signer is no longer read.
     function pledge(PledgeData calldata data) external {
-        address signer = data.signer;
+        address signer = msg.sender; // FIX: always pledge from the caller, never from data.signer
         uint256 finalStablecoinAmount = data.stablecoinAmount;
 
         if (data.usePermit) {
             // permit path binds the signature to `signer` (nonce/deadline/domain)
             // (omitted in this synthetic double; the bug is in the else path)
         }
-        // @> MISSING: else if (msg.sender != signer) revert MsgSenderNotSigner();
+        // FIX: signer == msg.sender on every path, so no separate caller check is needed
 
-        // Pull the signer's stablecoin using their standing approval. Because
-        // the caller is never checked, an attacker triggers this spend.
-        MiniToken(stablecoin).transferFrom(signer, address(this), finalStablecoinAmount); // @>
+        // Pull the caller's own stablecoin using the caller's own approval.
+        // Another account's open approval can no longer be spent from here.
+        MiniToken(stablecoin).transferFrom(signer, address(this), finalStablecoinAmount);
 
         pledgedOf[signer] += finalStablecoinAmount;
     }
```

**Why it stops the exploit.** The attack names the victim in `data.signer` so that
`transferFrom(signer, ...)` spends the victim's open approval. With the fix the field is ignored:
`signer` is the `Exploit` contract that called `pledge()`, which holds no USDX and never approved
the manager, so `MiniToken.transferFrom` reverts with `ERC20: insufficient allowance`. The whole
`run()` is rolled back: the victim keeps its 1,000 USDX and its approval, nothing is pledged in its
name, and the attacker gets 0 instead of 1,000 USDX.

**Provenance.** Cyfrin's recommended mitigation was `else if (msg.sender != signer) revert
MsgSenderNotSigner();` in the non-permit path, with "always use `msg.sender`" as the alternative.
Remora took the alternative and also removed the permit method (AuditVault finding 61175 and the
Cyfrin report). The Remora repository is not public, so the commit itself could not be read; the
patch applies the described change to this PoC's `pledge()`. The synthetic's permit branch is an
empty stub with no effect, so it is left in place rather than deleted, which keeps `PledgeData`,
the exploit's call and all line numbers unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/61175-attacker-can-make-pledge-on-behalf-of-users-if-those-users.sol](patch/src/test/61175-attacker-can-make-pledge-on-behalf-of-users-if-those-users.sol);
[test/61175-attacker-can-make-pledge-on-behalf-of-users-if-those-users_patch.sol](test/61175-attacker-can-make-pledge-on-behalf-of-users-if-those-users_patch.sol)
runs the same `Exploit` against it.

```bash
cd 61175-attacker-can-make-pledge-on-behalf-of-users-if-those-users_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_attacker_pledges_on_behalf_of_victim` (control, original code) | PASS: victim 1,000e6 → 0 USDX, attacker ends with 1,000e6 USDX |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `ERC20: insufficient allowance`; by hand, the victim keeps 1,000e6 USDX and its max approval, `pledgedOf(victim)` = 0, attacker 0 |
| `test_patched_honestPledgeStillWorks` (functionality) | PASS: a user pledges 500e6 of its own USDX; `pledgedOf(user)` = 500e6, manager holds 500e6 |
| `test_patched_signerFieldIgnored` (functionality) | PASS: a user naming the victim pledges 200e6 from its own balance; the credit goes to the caller, the victim's 1,000e6 stay put |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `PledgeManager`. "Go to the fix" stops on the line that takes the
pledger from `msg.sender`; the walkthrough ends on the token pull that now reverts.

## References

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/61175-attacker-can-make-pledge-on-behalf-of-users-if-those-users-h.md
- Cyfrin report (Remora Pledge, 2025-07-04, Dacian): https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-07-04-cyfrin-remora-pledge-v2.0.md
- Fix commit: https://github.com/remora-projects/remora-smart-contracts/commit/e3bda7c78321febb0e2f37b29912ba24c9e04343
