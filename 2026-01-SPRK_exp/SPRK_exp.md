# 2026-01 Sparkle! (SPRK) Tobin-tax self-transfer inflation

<!-- non-defihacklabs -->

## Summary

| Field | Value |
|-------|--------|
| **Date** | 2025-12-27 (TenArmor linked as “~13 days before” 2026-01-09 alert) |
| **Chain** | Ethereum |
| **Loss** | ~$14.6K (alerter); PoC ~4.5 ETH net at attack-block reserve |
| **Root cause** | Reflection / Tobin-tax accounting double-counts unclaimed redistribution on self-transfer |
| **Tags** | `vuln/logic/incorrect-calculation` · `vuln/defi/fee-manipulation` · `vuln/logic/incorrect-state-transition` |

## Addresses

| Role | Address |
|------|---------|
| Vulnerable token (SPRK / Sparkle!) | `0x286ae10228C274a9396a05A56B9E3B8f42D1cE14` |
| Attacker EOA (Truebit Exploiter 1 label) | `0x6C8EC8f14bE7C01672d31CFa5f2CEfeAB2562b50` |
| MEV / attack runner | `0xf0c8d5c861161BdffB5E83e14Ff573bdC9275960` |
| Attack tx | `0xa3d09b92d29c60dcd2056077d5e8995334ec278fec93fc30bc60eddd5e002f53` |
| Fork block | `24101438` (attack − 1) |

## Root cause

Sparkle! (2019 activist experiment) maintains:

- Fixed mint/sell price: `COST_PER_TOKEN = 1e14` (10,000 SPRK ↔ 1 ETH gross).
- 2% Tobin tax on transfers, tracked as `_tobinsCollected` and paid out virtually via `balanceOf`:

```solidity
function balanceOf(address owner) public view returns (uint256) {
    uint256 unclaimed = _tobinsCollected.sub(_tobinsClaimed[owner]);
    uint256 floatingSupply = _totalSupply.sub(_tobinsCollected);
    uint256 redistribution = _balances[owner].mul(unclaimed).div(floatingSupply);
    return _balances[owner].add(redistribution);
}
```

`transfer` realizes `balanceOf` into hard `_balances` **before** updating `_tobinsClaimed`, then does the same for the recipient:

```solidity
_balances[msg.sender] = balanceOf(msg.sender).sub(value).sub(taxAmount);
_balances[to]         = balanceOf(to).add(value);          // unclaimed still old
_tobinsClaimed[msg.sender] = _tobinsCollected;
_tobinsClaimed[to]         = _tobinsCollected;
_tobinsCollected = _tobinsCollected.add(taxAmount);        // tax AFTER claim write
```

On **self-transfer** (`to == msg.sender`):

1. First write stores realized balance minus value/tax, but leaves `_tobinsClaimed` stale.
2. Second `balanceOf(self)` **re-applies the same unclaimed factor** on the already-realized residual.
3. Tax is only then appended to `_tobinsCollected`, so a residual unclaimed share remains for the next hop.

Repeating self-transfer (optionally interleaved with zero-value transfers, matching the live attack logs) compounds the balance far above the economically minted amount. `sellSparkle` then pays ETH from the contract reserve at the fixed rate.

```mermaid
sequenceDiagram
    participant A as Attacker
    participant S as Sparkle SPRK
    A->>S: mintSparkle{value: ETH}
    Note over S: balance ≈ 97% of ETH/price#59; claim synced#59; tax to tobins
    loop Self-transfer inflation
        A->>S: transfer(self, ~balance*100/102)
        Note over S: balanceOf applied twice before claim update
        A->>S: transfer(self, 0)
    end
    A->>S: sellSparkle(inflated)
    S-->>A: ETH from reserve (fixed COST_PER_TOKEN)
```

## Attack flow (live)

1. Flashloan WETH → ETH into MEV bot.
2. Fund mint into SPRK.
3. ~100+ self-`Transfer` events on the MEV address with steadily **increasing** amounts, alternating with zero-value transfers.
4. `sellSparkle` drains reserve (~5→~10 ETH gross path in the cited tx).
5. Repay flashloan; profit to attacker EOA (~5 ETH / ~$14.6K class).

## Fix class

- Update `_tobinsClaimed` **before** any second `balanceOf` read, or never feed `balanceOf` (soft balance) back into `_balances` without zeroing unclaimed first.
- Prefer explicit “claim rewards” then hard-balance transfer.
- Cap sellable amount by proportional share of ETH reserve / invariant, not unbounded fixed price × synthetic supply.

## Fix

**Mark the payer's Tobin share as claimed before reading the recipient's balance.** In
`transfer()`, `transferFrom()` and `mintSparkle()`, the existing `_tobinsClaimed` write for the
first account moves up one step, to right after that account's balance is realized and before
`balanceOf` is read for the second account. Nothing else changes: same storage layout, same
interface, same number of lines. For two distinct accounts the result is identical (the second
account's balance does not depend on the first account's claim); only the `from == to` case
behaves differently.

```diff
         _balances[msg.sender] = balanceOf(msg.sender).sub(value).sub(taxAmount);
+        _tobinsClaimed[msg.sender] = _tobinsCollected;
         _balances[to] = balanceOf(to).add(value);
 
-        _tobinsClaimed[msg.sender] = _tobinsCollected;
         _tobinsClaimed[to] = _tobinsCollected;
         _tobinsCollected = _tobinsCollected.add(taxAmount);
```

`transferFrom()` gets the same move for `from`, and `mintSparkle()` for `msg.sender` (the same
double read happens when the hardcoded `creator` mints):

```diff
         _balances[from] = balanceOf(from).sub(value).sub(taxAmount);
+        _tobinsClaimed[from] = _tobinsCollected;
         _balances[to] = balanceOf(to).add(value);
 
-        _tobinsClaimed[from] = _tobinsCollected;
         _tobinsClaimed[to] = _tobinsCollected;
```

```diff
         _balances[msg.sender] = balanceOf(msg.sender).add(buyerAmount);
+        _tobinsClaimed[msg.sender] = _tobinsCollected;
         _balances[creator]= balanceOf(creator).add(creatorAmount);
 
         _totalSupply = _totalSupply.add(amount);
 
-        _tobinsClaimed[msg.sender] = _tobinsCollected;
         _tobinsClaimed[creator] = _tobinsCollected;
```

**Why it stops the exploit.** The attack relies on the recipient-side `balanceOf(to)` adding the
unclaimed Tobin share a second time to a balance that already includes it. With the fix the
sender's claim is up to date when that read happens, so with `to == msg.sender` it returns the
hard balance as it is, and a self-transfer leaves the account at its old balance minus the 2%
tax (plus its pro-rata share of that tax). The same 55-round loop now shrinks the position from
about 48,993 SPRK to about 28,151 SPRK instead of growing it to about 182,564. Selling that
returns less than the 5 ETH minted: the attacker loses about 2.27 ETH and the reserve grows
from 5.298 to 7.483 ETH instead of falling to 0.515 ETH.

**Provenance.** Sparkle! (2019) has no owner, upgrade path or pause, and no post-mortem or fixed
redeploy was found; TenArmor's alert is the only public report. The patch is our own: it is the
first item of the fix class above (update `_tobinsClaimed` before any second `balanceOf` read),
done by moving one existing line in each function that realizes two balances.

**Verified with Foundry.** The patched source ([patch/src/Sparkle.sol](patch/src/Sparkle.sol))
recompiles with the on-chain contract's exact compiler settings (solc 0.5.11) and is etched over
the live token at the fork block ([patch/runtime/](patch/runtime/0x286ae10228c274a9396a05a56b9e3b8f42d1ce14.hex)).
[test/SPRK_patch.sol](test/SPRK_patch.sol) runs the Playground's exploit contract against both
versions:

```bash
_shared/run_poc.sh 2026-01-SPRK_exp --match-path test/SPRK_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_selfTransferDrainsReserve` (control, original code) | PASS: attacker +4.4897 ETH, reserve 5.298 → 0.515 ETH |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: attacker −2.2694 ETH (no profit), reserve 5.298 → 7.483 ETH |
| `test_patched_selfTransferCannotInflate` (self `transfer`, zero transfer and self `transferFrom`) | PASS: the balance never goes up |
| `test_patched_transfersBetweenAccountsUnchanged` (mint, transfer, transferFrom, sell between distinct accounts) | PASS: every balance and `tobinsCollected` equal the original code's |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed token. "Go to the fix" stops on the moved `_tobinsClaimed` write in
the first self-transfer.

## PoC

```bash
cd 2026-01-SPRK_exp
ETH_RPC_URL=<archive> forge test --match-contract SPRK_exp -vv
```

Expect multi-ETH profit (`require(profit > 1 ether)`).

## Sources

- TenArmor: https://x.com/TenArmorAlert/status/2009479460853305659
- Verified source: `sources/Sparkle.sol` (Etherscan)
