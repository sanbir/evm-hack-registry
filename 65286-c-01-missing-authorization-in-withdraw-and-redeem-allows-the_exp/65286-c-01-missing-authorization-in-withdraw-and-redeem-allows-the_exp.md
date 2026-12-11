# Pear: Any caller redeems a victim's ERC4626 vault shares to themselves — victim's 1000e18 shares

> **Vulnerability classes:** vuln/theft
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65286-c-01-missing-authorization-in-withdraw-and-redeem-allows-the.md -->

## Root cause

Any caller redeems a victim's ERC4626 vault shares to themselves — victim's 1000e18 shares are burned to 0 and 1000e18 underlying is transferred to the attacker EOA, draining all depositors.

```solidity
    function _withdrawWithFee(uint256 shares, address user, address receiver) internal returns (uint256) {
        // code
        uint256 assetsToTransfer = super.previewRedeem(shares); // fee == 0 -> full asset value
        super._withdraw(
            user, // @> caller (same as owner to avoid allowance check) -> super._withdraw skips _spendAllowance, so ANY attacker may pass a victim as `user`
            receiver, // receiver
```

## Why it's exploitable here

Any caller redeems a victim's ERC4626 vault shares to themselves — victim's 1000e18 shares are burned to 0 and 1000e18 underlying is transferred to the attacker EOA, draining all depositors.

## Attack path

```mermaid
flowchart TD
  S0["Setup: mock token contract"]
  S1["Setup: credit token balance"]
  S2["Preview withdraw shares helper"]
  S3["redeem takes arbitrary owner"]
  S4["Only checks victim's balance"]
  H["Any caller redeems a victim's ERC4626 vault shares to themselves — vic"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L41** — Setup: mock token contract: Setup: `MiniToken` is the underlying ERC20 the vault holds and pays out; test scaffolding.
2. **L121** — Setup: credit token balance: Setup: internal mint credits `_balances[to]`, used to fund the victim's 1000e18 deposit.
3. **L156** — Preview withdraw shares helper: `previewWithdraw` converts an asset amount to shares; a read-only helper on the withdraw path.
4. **L219** — redeem takes arbitrary owner: `redeem` accepts a caller-supplied `user` (share owner) alongside `receiver` — the parameter an attacker sets to the victim.
5. **L226** — Only checks victim's balance: The sole guard verifies `user` holds enough shares — never that `msg.sender` is authorized to spend them.
6. **L256** — Compute assets to transfer: `previewRedeem` yields the underlying owed for the victim's shares that will be handed to the attacker's `receiver`.
7. **L257** — Withdraw without authorization: Root-cause bug: `_withdraw` burns `user`'s shares and sends assets to `receiver` with no allowance or owner check, so anyone drains any holder.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 65286-c-01-missing-authorization-in-withdraw-and-redeem-allows-the_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **Any caller redeems a victim's ERC4626 vault shares to themselves — victim's 1000e18 shares are burned to 0 and 1000e18 underlying is transfe**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Require the share owner or an approved spender in redeem() and withdraw().** Each entry point
gets one line: when `msg.sender` is not the share owner, it spends the owner's share allowance to
the caller (`_spendAllowance`), the standard ERC4626 rule. `_withdrawWithFee`, the storage layout
and the external interface are unchanged.

```diff
         if (balanceOf(user) < shares) revert InsufficientBalance();
-
+        if (msg.sender != user) _spendAllowance(user, msg.sender, shares); // FIX: owner or approved spender only
         uint256 assets = super.previewRedeem(shares);
@@
         uint256 shares = super.previewWithdraw(assets);
         if (balanceOf(owner) < shares) revert InsufficientBalance();
+        if (msg.sender != owner) _spendAllowance(owner, msg.sender, shares); // FIX: owner or approved spender only
         _withdrawWithFee(shares, owner, receiver);
```

**Why it stops the exploit.** The attack is one call, `redeem(1000e18, ATTACKER, VICTIM)`, from a
contract the victim never approved. `_withdrawWithFee` still passes `user` as both caller and owner
to `_withdraw`, but the new check runs first: the caller is not the victim, its allowance is 0, so
`redeem` reverts with `ERC20: insufficient allowance` before any share is burned. The attacker gets
0 and the victim keeps all 1000e18 shares; the owner and approved spenders can still redeem and
withdraw.

**Provenance.** This is the first option of Shieldify's recommendation for C-01 in the
[Pear Vault security review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/PearProtocol-Vault-Security-Review.md).
Pear answered "Fixed" (fixes-review commit `5d154f0`), but the `pear-vault-smartcontracts`
repository is private, so the shipped change could not be read. Shieldify's later V2 review still
shows `_withdrawWithFee` passing `user` as the caller to `super._withdraw`, which fits a check in
the entry points. The review's second option (pass `msg.sender` to `super._withdraw`) was not
used: `_withdrawWithFee` is also the admin's path for settling queued withdrawals, where the
caller is not the share owner.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65286-c-01-missing-authorization-in-withdraw-and-redeem-allows-the.sol](patch/src/test/65286-c-01-missing-authorization-in-withdraw-and-redeem-allows-the.sol);
[test/65286-c-01-missing-authorization-in-withdraw-and-redeem-allows-the_patch.sol](test/65286-c-01-missing-authorization-in-withdraw-and-redeem-allows-the_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_redeem_stealsVictimShares` (control, original code) | PASS: victim's 1000e18 shares burned, 1000e18 underlying sent to the attacker |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `ERC20: insufficient allowance`; attacker gets 0, no shares burned |
| `test_patched_victimSharesSafeOnBothPaths` (direct `redeem` and `withdraw` theft) | PASS: both revert; victim keeps 1000e18 shares, vault keeps 1000e18 underlying |
| `test_patched_ownerCanRedeemAndWithdraw` (functionality) | PASS: owner redeems 400e18 shares and withdraws 600e18 assets without any allowance |
| `test_patched_approvedSpenderUsesAllowance` (functionality) | PASS: spender approved for 500e18 redeems 300 and withdraws 200, allowance drops to 0, one more share reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the new check in `redeem()` that
reverts the theft.
