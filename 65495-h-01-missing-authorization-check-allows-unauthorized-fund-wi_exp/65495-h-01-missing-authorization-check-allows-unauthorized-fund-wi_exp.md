# SukukFi: withdraw()/redeem() lack a msg.sender==owner / allowance check

> **Vulnerability classes:** vuln/theft · vuln/access-control
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65495-h-01-missing-authorization-check-allows-unauthorized-fund-wi.md -->

## Root cause

_withdraw(assets, shares, receiver, owner) runs with no check that msg.sender is the owner or has the owner's allowance, so any caller burns the owner's shares and redirects the underlying to an arbitrary receiver — draining an approving depositor's entire position.

```solidity
    // ── verbatim withdraw (WERC7575Vault.sol L434-L437) ─────────────────────
    function withdraw(uint256 assets, address receiver, address owner) public nonReentrant whenNotPaused returns (uint256 shares) {
        shares = previewWithdraw(assets);
        _withdraw(assets, shares, receiver, owner); // @> no msg.sender==owner / allowance(owner,msg.sender) check — any caller burns owner's shares and redirects the assets to `receiver`
    }

```

## Why it's exploitable here

Any unauthorized caller invokes WERC7575Vault.withdraw(assets, attacker, victim) — with no msg.sender==owner/allowance check — burning the victim's 1000 shares and redirecting 1000 underlying STOLEN-ASSET to the attacker EOA, so the victim loses their entire deposit.

## Attack path

```mermaid
flowchart TD
  S0["Declare invalid-sender error"]
  S1["Fix share token decimals to 18"]
  S2["Track per-address share balances"]
  S3["Preview shares for an asset amount"]
  S4["Convert shares back to assets"]
  H["_withdraw(assets, shares, receiver, owner) runs with no check that msg"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b82…`:

1. **L50** — Declare invalid-sender error: Setup: declares the `ERC20InvalidSender` custom error used by the underlying token implementation.
2. **L66** — Fix share token decimals to 18: Setup: hardcodes the share token's `decimals` to 18, feeding the later asset-to-share conversion math.
3. **L68** — Track per-address share balances: Setup: `balanceOf` maps each holder to their share balance — the victim's 1000 shares sit here until burned.
4. **L184** — Preview shares for an asset amount: `previewWithdraw` quotes how many shares an `assets` withdrawal would burn — a read-only helper with no authorization.
5. **L199** — Convert shares back to assets: `_convertToAssets` computes the underlying owed for a share count with directional rounding — the pure math behind withdraw.
6. **L228** — Enter withdraw with owner param: `withdraw(assets, receiver, owner)` accepts an arbitrary `owner` to pull from and `receiver` to pay, guarded only by reentrancy/pause.
7. **L230** — Burn owner's shares — no auth check: Root-cause bug: `_withdraw` runs with no `msg.sender==owner` or allowance check, so any caller burns the victim's shares and sends assets to `receiver`.

## Fix

**Require the caller to be the share owner in withdraw and redeem.** `withdraw()` and `redeem()`
now start with `if (msg.sender != owner) revert IERC20Errors.ERC20InvalidSender(msg.sender);`, the
Code4rena report's recommended mitigation. Nothing else changes: same storage layout, same external
interface, same `_withdraw`. The only other diff line drops the `@>` marker comment from the old
`_withdraw` call.

```diff
     function withdraw(uint256 assets, address receiver, address owner) public nonReentrant whenNotPaused returns (uint256 shares) {
+        if (msg.sender != owner) revert IERC20Errors.ERC20InvalidSender(msg.sender); // FIX: only the owner may withdraw its shares
         shares = previewWithdraw(assets);
-        _withdraw(assets, shares, receiver, owner); // @> no msg.sender==owner / allowance(owner,msg.sender) check — any caller burns owner's shares and redirects the assets to `receiver`
+        _withdraw(assets, shares, receiver, owner);
     }
 
     // ── verbatim redeem (WERC7575Vault.sol L464-L467) ───────────────────────
     function redeem(uint256 shares, address receiver, address owner) public nonReentrant whenNotPaused returns (uint256 assets) {
+        if (msg.sender != owner) revert IERC20Errors.ERC20InvalidSender(msg.sender); // FIX: only the owner may redeem its shares
         assets = previewRedeem(shares);
         _withdraw(assets, shares, receiver, owner);
     }
```

**Why it stops the exploit.** The attack is a single call, `withdraw(1000e18, ATTACKER, victim)`,
made by the `Exploit` contract, which is not the owner. `spendSelfAllowance` only consumes the
victim's standing approval to the *vault*, so on the original code nothing tied the caller to
`owner`. Now the first line of `withdraw` compares them and reverts with
`ERC20InvalidSender(<exploit>)` before `_withdraw` runs. No shares are burned, the victim keeps its
1000 shares, the vault keeps its 1000 STOLEN-ASSET and the attacker receives 0. An owner
withdrawing or redeeming its own shares, to itself or to any receiver it picks, works as before.

**Provenance.** This is recommendation 1 ("Immediate Mitigation") of
[Code4rena 2025-11 SukukFi H-01](https://code4rena.com/reports/2025-11-sukukfi), applied to both
functions as the report says. The published report shows no sponsor response, fix PR or
mitigation review for H-01, so no shipped fix was found. Recommendation 2 (a new share-token
`spendAllowance(owner, spender, amount)` so approved third parties can withdraw, as in standard
ERC-4626) would change the share token's interface and is not part of this minimal patch; with
the owner-only check, approved-spender withdrawals are simply not supported.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65495-h-01-missing-authorization-check-allows-unauthorized-fund-wi.sol](patch/src/test/65495-h-01-missing-authorization-check-allows-unauthorized-fund-wi.sol);
[test/65495-h-01-missing-authorization-check-allows-unauthorized-fund-wi_patch.sol](test/65495-h-01-missing-authorization-check-allows-unauthorized-fund-wi_patch.sol)
runs the same `Exploit` against it.

```bash
cd 65495-h-01-missing-authorization-check-allows-unauthorized-fund-wi_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_unauthorizedWithdrawal_stealsVictimDeposit` (control, original code) | PASS: attacker receives 1000 STOLEN-ASSET, victim's 1000 shares burned, vault emptied |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `ERC20InvalidSender(<exploit>)`; a non-owner `withdraw` and `redeem` on the same position also revert; victim keeps 1000 shares, vault keeps 1000 assets, attacker gets 0 |
| `test_patched_ownerWithdrawStillWorks` (functionality) | PASS: the owner withdraws 400 to itself and 100 to another receiver; 500 shares burned 1:1 |
| `test_patched_ownerRedeemStillWorks` (functionality) | PASS: the owner redeems all 1000 shares for 1000 assets |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the new owner check at the top of
`withdraw`, where the run reverts.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 65495-h-01-missing-authorization-check-allows-unauthorized-fund-wi_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **Any unauthorized caller invokes WERC7575Vault.withdraw(assets, attacker, victim) — with no msg.sender==owner/allowance check — burning the victim's 1000 shares and redirecting 1000 underlying STOLEN-ASSET to the attacker EOA, so the victim loses their entire deposit.**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
