# Superform: A depositor who sets receiver != controller can never redeem: shares mint to the receiver 

> **Vulnerability classes:** vuln/locked-funds · vuln/unfair-mint
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63077-controller-and-receiver-cannot-redeem-shares-after-depositin.md -->

## Root cause

A depositor who sets receiver != controller can never redeem: shares mint to the receiver while the redeem cost-basis state is recorded under the controller, so receiver-redeem reverts INSUFFICIENT_SHARES (empty state) and controller-redeem reverts (no shares) — 100 USDC is permanently locked in the vault.

```solidity

        // ── VERBATIM audited call-site: cost-basis state credited to the
        //    controller (msg.sender), shares minted to `receiver`. ──────────────
        strategy.handleOperation(msg.sender, receiver, assets, shares, ISuperVaultStrategy.Operation.Deposit); // @> state keyed to controller(msg.sender), not the share receiver
        _mint(receiver, shares);
    }
```

## Why it's exploitable here

A depositor who sets receiver != controller can never redeem: shares mint to the receiver while the redeem cost-basis state is recorded under the controller, so receiver-redeem reverts INSUFFICIENT_SHARES (empty state) and controller-redeem reverts (no shares) — 100 USDC is permanently locked in the vault.

## Attack path

```mermaid
flowchart TD
  S0["Deposit state keyed to controller"]
  S1["Redeem takes controller and owner"]
  S2["Require owner to hold shares"]
  S3["Would pay assets one-for-one"]
  S4["Share token name constant"]
  H["A depositor who sets receiver != controller can never redeem: shares m"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b82…`:

1. **L225** — Deposit state keyed to controller: Root cause: deposit records redeem state under `msg.sender` (controller) while shares mint to a different `receiver`, splitting the two.
2. **L231** — Redeem takes controller and owner: `redeem` accepts `controller` and `owner` separately, but the deposit recorded state under only one of them.
3. **L232** — Require owner to hold shares: Reverts `NoSharesToRedeem` unless `owner` holds the shares — the controller-redeem path dies here.
4. **L238** — Would pay assets one-for-one: Sets `assets = shares` for a 1:1 payout — but execution never reaches it once redeem reverts.
5. **L249** — Share token name constant: Setup: the vault share token's constant `name`.
6. **L253** — Share balance ledger: Setup: per-holder share `balanceOf` — empty for the controller, so its redeem reverts.
7. **L256** — Immutable strategy pointer: Setup: immutable `strategy` holding the deposit/redeem state that was keyed to the wrong address.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 63077-controller-and-receiver-cannot-redeem-shares-after-depositin_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A depositor who sets receiver != controller can never redeem: shares mint to the receiver while the redeem cost-basis state is recorded unde**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Credit the deposit's cost-basis state to the share receiver.** `deposit` passes `receiver`
instead of `msg.sender` as the controller to `strategy.handleOperation`, so the account that is
minted the shares is also the one whose `accumulatorShares` / `accumulatorCostBasis` record the
deposit. The caller only pays. Nothing else changes: the strategy, the storage layout and the
interface are the same. This is the fix Superform shipped in v2-periphery commit
[fadd7ac](https://github.com/superform-xyz/v2-periphery/commit/fadd7ac7fda1f2ffe92bde1e95f41b029cec6891).

```diff
         asset.transferFrom(msg.sender, address(this), assets);
         shares = assets; // 1:1 price-per-share
 
-        // ── VERBATIM audited call-site: cost-basis state credited to the
-        //    controller (msg.sender), shares minted to `receiver`. ──────────────
-        strategy.handleOperation(msg.sender, receiver, assets, shares, ISuperVaultStrategy.Operation.Deposit); // @> state keyed to controller(msg.sender), not the share receiver
+        // ── FIX (Superform fadd7ac): cost-basis state credited to the
+        //    `receiver`, the same account the shares are minted to. ───────────
+        strategy.handleOperation(receiver, receiver, assets, shares, ISuperVaultStrategy.Operation.Deposit); // FIX: state keyed to the share receiver
         _mint(receiver, shares);
     }
```

**Why it stops the exploit.** The lock comes from splitting one deposit across two accounts: the
receiver gets the 100e6 shares but an empty strategy state (its redeem reverts
`INSUFFICIENT_SHARES`), and the depositor gets the state but no shares (its redeem reverts
`NoSharesToRedeem`). With the fix the 100e6 `accumulatorShares` and 100 USDC cost basis are
recorded under the receiver, which holds the shares, so its redeem burns them and pays the
100 USDC back; the vault is left holding 0. The depositor still cannot redeem, which is correct:
it gave the shares away. In the PoC, `run()` requires the receiver's redeem to fail, so it now
reverts with `receiver redeem unexpectedly succeeded` and no LOCKED-USDC is marked to the sink.

**Provenance.** Spearbit's recommendation (MiloTruck): the controller only pays, and both the
shares and the cost-basis state go to the receiver (`_handleDeposit(receiver, assets, shares)`).
Superform implemented exactly that in commit fadd7ac, "fix(#10): attribute deposit accumulators
to the minted receiver", changing `handleOperation(msg.sender, receiver, ...)` to
`handleOperation(receiver, receiver, ...)` in both `deposit()` and `mint()`. This PoC's vault has
no `mint()`, so the patch is that one-argument change in `deposit()`. It is the same change as the
PoC's own `SuperVaultFixed` control contract, which is left unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63077-controller-and-receiver-cannot-redeem-shares-after-depositin.sol](patch/src/test/63077-controller-and-receiver-cannot-redeem-shares-after-depositin.sol);
[test/63077-controller-and-receiver-cannot-redeem-shares-after-depositin_patch.sol](test/63077-controller-and-receiver-cannot-redeem-shares-after-depositin_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_receiverDiffersFromController_lockedForever` (control, original code) | PASS: receiver holds 100e6 shares with empty state, controller holds the state; both redeems revert; 100 USDC locked, 100e6 LOCKED-USDC marked |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `receiver redeem unexpectedly succeeded`, nothing marked; replaying the same calls, the receiver holds shares and state, redeems 100 USDC and the vault holds 0 |
| `test_patched_depositAndRedeemStillWork` (functionality) | PASS: own deposits and deposits for another account accumulate on the receiver; a half redeem leaves half the cost basis; all 180 USDC redeemed, vault empty |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed vault. "Go to the fix" stops on the `handleOperation(receiver, receiver, ...)`
call in `deposit`.
