# Tenbin: One delegated redeem order replayed 3x drains 3000e18 collateral to the attacker (order.re

> **Vulnerability classes:** vuln/theft · vuln/locked-funds
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64973-redeem-nonce-mis-tracked-enables-replay-spearbit-none-tenbin.md -->

## Root cause

One delegated redeem order replayed 3x drains 3000e18 collateral to the attacker (order.recipient) and burns the victim/payer's assets 3x, because redeem records the nonce under the signer's slot while validating the payer's, so the payer nonce is never consumed.

```solidity
    // ── verbatim vulnerable redeem (Controller.sol L306-307) ──────────────────
    function redeem(Order calldata order, Signature calldata signature) external onlyRole(MINTER_ROLE) {
        (address signer,) = verifyOrder(order, signature); // checks payer nonce
        nonces[signer][order.nonce] = true; // @> records SIGNER's nonce, not the payer's — the payer nonce checked above is never consumed, so a delegated order replays
        IERC20(order.collateral_token).safeTransferFrom(manager, order.recipient, order.collateral_amount);
        AssetToken(asset).burn(order.payer, order.asset_amount);
```

## Why it's exploitable here

One delegated redeem order replayed 3x drains 3000e18 collateral to the attacker (order.recipient) and burns the victim/payer's assets 3x, because redeem records the nonce under the signer's slot while validating the payer's, so the payer nonce is never consumed.

## Attack path

```mermaid
flowchart TD
  S0["Token decimals constant"]
  S1["Verify an account's nonce"]
  S2["Verify redeem order signature"]
  S3["Public verify visibility"]
  S4["Return recovered signer"]
  H["One delegated redeem order replayed 3x drains 3000e18 collateral to th"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xbd4fd5a3ce…`:

1. **L42** — Token decimals constant: Setup: declares the token's 18 decimals.
2. **L160** — Verify an account's nonce: Setup: checks that `nonce` is unused for a given account — called on the payer, whose slot is what must actually be consumed.
3. **L167** — Verify redeem order signature: Setup: validates the order signature and recovers the delegated `signer` who authorized it.
4. **L168** — Public verify visibility: Setup: `verifyOrder` is publicly callable — this keyword is part of its signature.
5. **L170** — Return recovered signer: Setup: hands back the recovered `signer` address and a validity flag to the caller.
6. **L177** — Redeem entry, minter-gated: Setup: `redeem` burns the payer's assets and pays collateral to `order.recipient`, guarded by `MINTER_ROLE`.
7. **L179** — Nonce marked under wrong account: Records the nonce under the recovered `signer`'s slot, but validation checks the payer's slot, so the payer nonce is never consumed and the order replays.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 64973-redeem-nonce-mis-tracked-enables-replay-spearbit-none-tenbin_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **One delegated redeem order replayed 3x drains 3000e18 collateral to the attacker (order.recipient) and burns the victim/payer's assets 3x, b**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Consume the redeem nonce under the payer, the key verifyOrder checks.** `redeem` now writes
`nonces[order.payer][order.nonce] = true` instead of `nonces[signer][order.nonce] = true`. That
is the only change: the storage layout, the interface and the rest of `redeem` (collateral
transfer, burn) are as before. This is the fix Tenbin shipped (commit `d04a30df`, verified in the
[Spearbit report](https://github.com/spearbit/portfolio/blob/master/pdfs/Tenbin-Spearbit-Security-Review-January-2026.pdf)).

```diff
     function redeem(Order calldata order, Signature calldata signature) external onlyRole(MINTER_ROLE) {
         (address signer,) = verifyOrder(order, signature); // checks payer nonce
-        nonces[signer][order.nonce] = true; // @> records SIGNER's nonce, not the payer's — the payer nonce checked above is never consumed, so a delegated order replays
+        nonces[order.payer][order.nonce] = true; // FIX: consume the PAYER's nonce, the same key verifyOrder checks, so the order cannot be replayed
         IERC20(order.collateral_token).safeTransferFrom(manager, order.recipient, order.collateral_amount);
         AssetToken(asset).burn(order.payer, order.asset_amount);
     }
```

**Why it stops the exploit.** `verifyOrder` checks `nonces[order.payer][nonce]`, but the vulnerable
`redeem` marked `nonces[signer][nonce]`. With a delegated signer the checked slot was never set, so
the same order passed the check on every replay. With the fix, `redeem` marks the slot it checks:
the first redeem pays 1000e18 collateral and burns 500e18 of the payer's assets, and the replay
reverts with `nonce used`. The revert unwinds the whole run, so the attacker gets none of the
3000e18 collateral the vulnerable run drained and the payer keeps all 1500e18 of its assets.

**Provenance.** Spearbit recommended consuming the nonce against the payer, mirroring `mint`.
Tenbin fixed it in commit `d04a30df`; Spearbit's fix review confirms the commit changes `redeem`
to mark `nonces[order.payer][order.nonce] = true`. The commit is not public, so the patch applies
that one-line change to the PoC's verbatim `redeem` body. The `signer` binding on the line above
is now unused (a compiler warning) and is left in place to keep the change to one line.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64973-redeem-nonce-mis-tracked-enables-replay-spearbit-none-tenbin.sol](patch/src/test/64973-redeem-nonce-mis-tracked-enables-replay-spearbit-none-tenbin.sol);
[test/64973-redeem-nonce-mis-tracked-enables-replay-spearbit-none-tenbin_patch.sol](test/64973-redeem-nonce-mis-tracked-enables-replay-spearbit-none-tenbin_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_delegatedOrderReplayedDrainsCollateral` (control, original code) | PASS: one order redeemed 3 times, attacker holds 3000e18 collateral, payer's 1500e18 assets burned, payer nonce never set |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `nonce used`; attacker gets 0 collateral, 0 assets burned |
| `test_patched_delegatedOrderRedeemsOnce` (functionality) | PASS: the delegated order pays 1000e18 and burns 500e18 once, sets the payer's nonce; both replays revert, the manager keeps 2000e18 |
| `test_patched_freshNoncesStillRedeem` (functionality) | PASS: the payer redeems nonces 42, 43 (delegated) and 44 (signed directly); each pays once and the delegate's slot is no longer written |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `redeem`. "Go to the fix" stops on the line that now consumes the
payer's nonce; the walkthrough ends on the replay that reverts with `nonce used`.
