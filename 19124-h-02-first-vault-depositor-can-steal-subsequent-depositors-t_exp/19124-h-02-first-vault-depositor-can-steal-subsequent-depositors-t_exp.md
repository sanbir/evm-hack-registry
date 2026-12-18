# Yield Ninja: First-depositor share inflation via unrounded share formula

> **Vulnerability classes:** vuln/theft · vuln/unfair-mint
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/19124-h-02-first-vault-depositor-can-steal-subsequent-depositors-t.md -->

## Root cause

shares = (_amount * totalSupply()) / _pool lets the first depositor donate to _pool so the next real depositor's shares round to 0; the attacker then redeems the victim's deposit — classic first-depositor theft.

```solidity
        if (totalSupply() == 0) {
            shares = _amount;
        } else {
            shares = (_amount * totalSupply()) / _pool; // @> shares = (_amount * totalSupply()) / _pool;
        }
        token.transferFrom(msg.sender, address(this), _amount);
```

## Why it's exploitable here

First depositor mints 1 wei-share, donates underlying to inflate the pool so Alice's 10e18 deposit mints 0 shares, then withdraws his single share to drain the whole pool — Alice loses 100% of her 10e18 to the attacker EOA.

## Attack path

```mermaid
flowchart TD
  S0["Empty vault mints 1:1 shares"]
  S1["Branch for later depositors"]
  S2["Share formula rounds down to zero"]
  S3["Victim's tokens pulled in anyway"]
  S4["Attacker burns his single share"]
  H["shares = (_amount * totalSupply()) / _pool lets the first depositor do"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L99** — Empty vault mints 1:1 shares: When totalSupply is 0, `shares = _amount` mints 1:1 — the attacker deposits 1 wei to own a single share and become the vault's sole owner.
2. **L100** — Branch for later depositors: Every deposit after the first takes this `else` branch, computing shares from the current pool balance the attacker will inflate.
3. **L101** — Share formula rounds down to zero: Root cause: `shares = (_amount * totalSupply()) / _pool` has no rounding guard, so after the attacker inflates `_pool` a victim's deposit mints 0 shares.
4. **L103** — Victim's tokens pulled in anyway: The victim's `_amount` is transferred into the vault even though they got 0 shares — their funds now silently back the attacker's one share.
5. **L111** — Attacker burns his single share: In withdraw the attacker burns his one share; holding 100% of supply, it redeems the entire pool including the victim's deposit.
6. **L112** — Whole pool paid to attacker: `token.transfer` sends the full computed `_amount` — attacker deposit plus the victim's stranded funds — out to the attacker.
7. **L113** — Return the drained amount: The function returns the withdrawn `_amount`, completing the classic first-depositor theft of the victim's funds.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 19124-h-02-first-vault-depositor-can-steal-subsequent-depositors-t_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **First depositor mints 1 wei-share, donates underlying to inflate the pool so Alice's 10e18 deposit mints 0 shares, then withdraws his single share to drain the whole pool — Alice loses 100% of her 10e18 to the attacker EOA.**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Lock the first 1000 vault shares and refuse deposits that mint zero shares.** `Vault.deposit()`
gets both UniswapV2 protections the audit recommends: the first deposit mints `MINIMUM_LIQUIDITY`
(1000) shares to `address(0)` out of the depositor's amount, and every deposit must mint a
non-zero number of shares. The share formula itself, `withdraw()`, the storage layout and the
interface are unchanged; the only addition is the public constant `MINIMUM_LIQUIDITY`.

```diff
         if (totalSupply() == 0) {
-            shares = _amount;
+            require(_amount > MINIMUM_LIQUIDITY, "INSUFFICIENT_FIRST_DEPOSIT"); // FIX: must cover the locked shares
+            shares = _amount - MINIMUM_LIQUIDITY; // FIX: the first depositor pays for the locked shares
+            _mint(address(0), MINIMUM_LIQUIDITY); // FIX: permanently lock the first MINIMUM_LIQUIDITY shares
         } else {
             shares = (_amount * totalSupply()) / _pool; // @> shares = (_amount * totalSupply()) / _pool;
         }
+        require(shares != 0, "INSUFFICIENT_SHARES_MINTED"); // FIX: a deposit must mint shares
         token.transferFrom(msg.sender, address(this), _amount);
         _mint(msg.sender, shares);
         return shares;
@@
         token.transfer(msg.sender, _amount);
         return _amount;
     }
+
+    // FIX: UniswapV2's MINIMUM_LIQUIDITY, minted to address(0) on the first deposit.
+    uint256 public constant MINIMUM_LIQUIDITY = 1000;
 }
```

**Why it stops the exploit.** The attack needs the attacker to own the entire share supply of an
empty vault for 1 wei, so that a donation can push Alice's share count down to 0. With the fix a
first deposit has to exceed 1000 wei, and 1000 of its shares are locked at `address(0)` for good.
The PoC's 1-wei deposit reverts with `INSUFFICIENT_FIRST_DEPOSIT`, the whole run is rolled back,
and Alice keeps her 10e18. The attack also stops paying with a first deposit big enough to pass:
with 1001 wei (1 attacker share, 1000 locked) and the same 10e18 donation, Alice is minted 1000
shares instead of 0. The attacker's single share redeems 0.009995e18 of the ~10e18 he put in.
Alice redeems 9.995e18 of her 10e18, because the locked shares absorb most of the donation. Any
deposit that would still round to 0 shares now reverts with `INSUFFICIENT_SHARES_MINTED` and the
depositor keeps their tokens.

**Provenance.** Pashov's report (H-02) recommends both UniswapV2 protections, the 1000 shares
minted to the zero address on the first mint and the non-zero-shares check. The report has no
fix log, and the audited repository is no longer public. Ninja's later deployed vaults (for example
`NYProfitTakingVaultBaseV3` at Fantom `0x54fd6f493a97b851e91753b6bba8b7b267f17117`) still mint
shares with the same formula and neither check, so there is no shipped code fix to adopt; the patch
implements the recommendation. UniswapV2 lets its SafeMath subtraction underflow when the first
mint is below 1000. The patch states the same condition as an explicit
`require(_amount > MINIMUM_LIQUIDITY)` so the revert has a readable reason.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/19124-h-02-first-vault-depositor-can-steal-subsequent-depositors-t.sol](patch/src/test/19124-h-02-first-vault-depositor-can-steal-subsequent-depositors-t.sol);
[test/19124-h-02-first-vault-depositor-can-steal-subsequent-depositors-t_patch.sol](test/19124-h-02-first-vault-depositor-can-steal-subsequent-depositors-t_patch.sol)
runs the same `Exploit` against it.

```bash
cd 19124-h-02-first-vault-depositor-can-steal-subsequent-depositors-t_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_firstDepositorStealsSubsequentDeposit` (control, original code) | PASS: Alice is minted 0 shares for 10e18; the attacker withdraws 20e18 + 1 wei and nets her 10e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `INSUFFICIENT_FIRST_DEPOSIT`; nothing deployed, deposited or stolen |
| `test_patched_inflationAttackLosesMoney` (1001-wei variant) | PASS: Alice gets 1000 shares; the attacker gets 0.009995e18 back for ~10e18 in, Alice redeems 9.995e18 |
| `test_patched_depositsAndWithdrawalsStillWork` (vault still works) | PASS: first deposit mints amount - 1000, a second deposit mints proportional shares, both withdraw; a zero-share deposit reverts with `INSUFFICIENT_SHARES_MINTED` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `deposit()`. "Go to the fix" stops on the first-deposit check that
refuses the attacker's 1 wei.
