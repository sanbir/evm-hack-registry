# Barter DAO: A one-time signed order authorizing a single 100-makerToken fill is replayed after the mak

> **Vulnerability classes:** vuln/theft · vuln/access-control
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63501-replay-attack-via-balance-based-nonce-mixbytes-none-barter-d.md -->

## Root cause

A one-time signed order authorizing a single 100-makerToken fill is replayed after the maker's balance recovers, filling it twice and draining 200 STOLEN-MAKER to the attacker EOA from one signature.

```solidity
        signed[orderHash] = true;
    }

    function approveToken(MiniToken token, address spender, uint256 amount) external {
        require(msg.sender == owner, "not owner");
        token.approve(spender, amount);
```

## Why it's exploitable here

A one-time signed order authorizing a single 100-makerToken fill is replayed after the maker's balance recovers, filling it twice and draining 200 STOLEN-MAKER to the attacker EOA from one signature.

## Attack path

```mermaid
flowchart TD
  S0["EIP-1271 magic value"]
  S1["Signed-order registry mapping"]
  S2["Signer contract constructor"]
  S3["Mark order as signed"]
  S4["Re-approve enables replay"]
  H["A one-time signed order authorizing a single 100-makerToken fill is re"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xbd4fd5a3ce…`:

1. **L105** — EIP-1271 magic value: Setup: the EIP-1271 `isValidSignature` magic return value used to validate the maker's signed order.
2. **L107** — Signed-order registry mapping: Setup: maps an order hash to whether the maker signed it — tracking validity, but not one-time consumption.
3. **L109** — Signer contract constructor: Setup: initializes the maker/signer contract.
4. **L115** — Mark order as signed: Records an order hash as authorized; this flag stays true, so the same signature keeps validating on repeat fills.
5. **L118** — Re-approve enables replay: Root cause: fill eligibility is gated by maker balance/allowance as an implicit nonce, so re-approving here lets one signed order fill twice.
6. **L166** — Consumed-order guard mapping: Declares a per-order `consumed` replay guard, but the fill path leans on maker balance instead, leaving the order replayable.
7. **L171** — Hash the order: Computes the order's hash used to look up its signed/consumed status when filling.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 63501-replay-attack-via-balance-based-nonce-mixbytes-none-barter-d_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A one-time signed order authorizing a single 100-makerToken fill is replayed after the maker's balance recovers, filling it twice and draini**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Consume each signed order once instead of using the maker's balance as the nonce.**
`SuperpositionVault.swap()` now checks a new `usedOrders` mapping right after the signature
check, reverts with `OrderAlreadyUsed(orderHash)` if the order was already filled, and marks it
used before any token moves. The balance check stays where it was but is no longer the replay
guard. The `Order` struct, its hash (what the maker signs) and the external interface are
unchanged; the new error and mapping are declared after `swap()` so the vault's other lines keep
their numbers.

```diff
-        // ── Balance-based nonce replay guard (verbatim, SuperpositionVault.sol L115-L118).
-        //    A recovered maker balance re-enables the SAME signed order → replay. ──
+        if (usedOrders[orderHash]) revert OrderAlreadyUsed(orderHash); // FIX: a signed order fills at most once
+        usedOrders[orderHash] = true; // FIX: consumed now, so a recovered balance cannot re-enable it
         uint256 currentMakerBalance = order.makerToken.balanceOf(order.maker);
-        if (currentMakerBalance < order.nonceBalance) { // @> balance used as a nonce: recovers -> order replayable
+        if (currentMakerBalance < order.nonceBalance) { // balance check kept; it is no longer the replay guard
             revert ReplayAttackDetected(currentMakerBalance, order.nonceBalance);
         }
 
         order.makerToken.transferFrom(order.maker, msg.sender, order.makerAmount);
         order.takerToken.transferFrom(msg.sender, order.maker, order.takerAmount);
     }
+
+    // FIX: single-use order nonces (the intent of OpenZeppelin `Nonces`), declared after swap() so its lines stay put.
+    error OrderAlreadyUsed(bytes32 orderHash);
+    mapping(bytes32 => bool) public usedOrders;
 }
```

**Why it stops the exploit.** The attack fills the signed order once (the maker goes from 100 to
0 STOLEN-MAKER), mints 100 back to the maker from an unrelated source so the balance again meets
`nonceBalance`, and submits the identical order and signature a second time. On the original
code the recovered balance is all the guard looks at, so the replay settles another 100. With
the fix the first fill already set `usedOrders[orderHash]`, so the replay reverts with
`OrderAlreadyUsed`; the revert rolls back the whole `run()`, and the attacker EOA ends with 0
STOLEN-MAKER instead of 200. A new order from the same maker has a different hash and still fills.

**Provenance.** MixBytes recommends descending from OpenZeppelin's `Nonces`, so that a signed
order carries a nonce that is used up when it is filled
([report](https://github.com/mixbytes/audits_public/blob/master/Barter%20DAO/Superposition/README.md#1-replay-attack-via-balance-based-nonce)).
The report marks the finding fixed in BarterLab/superposition-contract commit `c3611a7`, but
that repository is not public, so the shipped code could not be read. A per-maker sequential
nonce would have to be added to `Order` and its hash, which changes what the maker signs; the
patch implements the same single-use rule keyed by the order hash (as the PoC's own
`SuperpositionVaultFixed` control does) and leaves the signed order unchanged. Note that the
"Root cause" snippet above shows `MakerWallet` code; the vulnerable check is the balance
comparison in `SuperpositionVault.swap()` (lines 146-149 of the PoC file).

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63501-replay-attack-via-balance-based-nonce-mixbytes-none-barter-d.sol](patch/src/test/63501-replay-attack-via-balance-based-nonce-mixbytes-none-barter-d.sol);
[test/63501-replay-attack-via-balance-based-nonce-mixbytes-none-barter-d_patch.sol](test/63501-replay-attack-via-balance-based-nonce-mixbytes-none-barter-d_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_balanceNonceReplay_drainsMakerTwice` (control, original code) | PASS: one signature authorizing a 100 fill is filled twice; the attacker EOA holds 200 STOLEN-MAKER |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `OrderAlreadyUsed`; the attacker EOA holds 0 STOLEN-MAKER |
| `test_patched_replayAfterBalanceRecoveryRejected` (attack steps one by one) | PASS: the authorized fill gives the taker 100; after the maker's balance recovers the replay reverts, the maker keeps the recovered 100 and was paid once |
| `test_patched_honestFillsStillWork` (functionality) | PASS: two separately signed orders from the same maker both fill (taker 200, maker paid 200); an unsigned order still reverts with `InvalidSignature` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the `usedOrders` check in `swap()`
the second time it runs, where the replay reverts.
