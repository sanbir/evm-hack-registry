# DayContract / Polarx — Spot Manip + Rigid Principal Guarantee

<!-- non-defihacklabs -->

> **Vulnerability classes:** vuln/oracle/price-manipulation · vuln/logic/missing-check

> **Reproduction:** Foundry PoC in [this project folder](.) — ONLINE BSC archive fork.
> Verbose run: [output.txt](output.txt). Sources: [sources/DayContract.sol](sources/DayContract.sol),
> [sources/SettlementVault.sol](sources/SettlementVault.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **~$10.6K** attacker profit; **~$29.7K** protocol insolvency |
| **Vulnerable contract** | DayContract — [`0x587984549f7e61c0ed8131b1f6614f592573a43c`](https://bscscan.com/address/0x587984549f7e61c0ed8131b1f6614f592573a43c#code) |
| **SettlementVault** | [`0x66426a835c71c20ac222c8441117f78aa8f2ff12`](https://bscscan.com/address/0x66426a835c71c20ac222c8441117f78aa8f2ff12#code) |
| **PSTAR token** | [`0xa0d94224e5434471638b82985af61b79109e09f5`](https://bscscan.com/address/0xa0d94224e5434471638b82985af61b79109e09f5) |
| **PSTAR/USDT pair** | [`0x3f7b54e8b46b8a0780628a2361dcd9c3873fa9d9`](https://bscscan.com/address/0x3f7b54e8b46b8a0780628a2361dcd9c3873fa9d9) |
| **Attacker EOA** | [`0xf25d6a026c7853829e7cd5e98cd958a5a41be5e8`](https://bscscan.com/address/0xf25d6a026c7853829e7cd5e98cd958a5a41be5e8) |
| **Attack contract** | [`0x0e59d33cc16b5d660725869c29bc26562c9975f1`](https://bscscan.com/address/0x0e59d33cc16b5d660725869c29bc26562c9975f1) |
| **Attack tx** | [`0xf3b8ceae…91755e7`](https://bscscan.com/tx/0xf3b8ceae88818d7121c84b7f00f7c99d1c6c45409ceb9de2eae10a92391755e7) |
| **Chain / block / date** | BSC / **89,610,264** (fork at 89,610,263) / Mar 30, 2026 |
| **Bug class** | Spot-priced LP mint + unconditional principal settlement on shared vault LP |

---

## TL;DR

`DayContract.deposit` converts USDT → LP via Pancake **spot** reserves (no TWAP).
`withdraw` always calls `vault.settlePrincipal(user, fullPrincipal, 0)`, and the vault’s
`_ensureUSDTBalance` redeems **shared** vault LP until it can pay that principal —
regardless of the order’s own post-manipulation NAV.

Attacker flow (atomic):

1. Flash/deal ~2.04M USDT; deploy **38** registered helpers.
2. Two fair deposits of 1,000 USDT.
3. Buy ~2M USDT of PSTAR → spike spot.
4. 36 more 1,000 USDT deposits at inflated spot (sandwich meat + overvalued LP receipts).
5. Dump PSTAR → ~2.01M USDT back (manip profit from deposit-side buys/liquidity).
6. Withdraw all 38 orders → each gets full 1,000 USDT principal paid by draining shared LP.

PoC profit **~10,655 USDT** (matches ExVul ~$10.6K).

---

## Vulnerable code

### Spot LP mint ([sources/DayContract.sol](sources/DayContract.sol))

```solidity
function deposit(uint256 amount) external nonReentrant {
    // ...
    uint256 lpReceived = _convertToLP(amount); // spot reserves only
    // store order.principal = amount (USDT face value)
    vault.receiveLP(msg.sender, orderId, lpReceived);
    vault.increaseDeposit(msg.sender, amount);
}
```

### Rigid principal ([sources/DayContract.sol](sources/DayContract.sol) + vault)

```solidity
function withdraw(uint256 orderId) external nonReentrant {
    // ...
    vault.redeemLP(msg.sender, orderId); // may yield ≪ principal after dump
    // ...
    vault.settlePrincipal(msg.sender, returnAmount, 0); // returnAmount ≈ full principal
}
```

```solidity
// SettlementVault
function settlePrincipal(...) external onlyAuthorized {
    _ensureUSDTBalance(principal); // redeems SHARED vault LP until balance ≥ principal
    usdt.transfer(user, returnAmount);
}
```

---

## Attack flow

```mermaid
sequenceDiagram
    participant A as Attacker + helpers
    participant D as DayContract
    participant V as SettlementVault
    participant LP as PSTAR/USDT

    A->>D: deposit x2 (fair)
    A->>LP: buy 2M USDT → PSTAR (spike)
    A->>D: deposit x36 (inflated spot)
    A->>LP: sell PSTAR → USDT
    A->>D: withdraw x38
    D->>V: redeemLP (low NAV) + settlePrincipal(1000)
    V->>V: _ensureUSDTBalance drains shared LP
    V-->>A: full principal USDT
```

---

## PoC notes

- ONLINE: `BSC_RPC_URL=... forge test --match-contract DayContract_exp -vv --gas-limit 100000000`
- Capital via `deal` (live: Moolah flash loan).
- Referral sponsor: live depositor `0xB08d…bF58`.
- Offline `anvil_state.json` not shipped (large state; ONLINE only).

---

## Fix

**Cap the principal paid on withdraw at what the order's LP redeems for.** `withdraw()` keeps the
USDT amount that `vault.redeemLP()` returns for the order's own LP and pays out at most that much
principal. When the LP is worth at least the principal (the normal case), the user still gets the
full principal; only the shortfall is no longer taken from other depositors' LP. Two lines of
`DayContract` change; no storage layout, immutable, constructor or interface change, and
`SettlementVault` is untouched.

```diff
         uint256 claimedReward = order.claimedReward;
         order.isActive = false;
 
-        vault.redeemLP(msg.sender, orderId);
+        uint256 redeemed = vault.redeemLP(msg.sender, orderId);
 
         uint256 returnAmount;
         if (orderCapped) {
             returnAmount = principal;
         } else {
             uint256 _cap = vault.TOTAL_PAYOUT_CAP();
             uint256 maxTotalPayout = principal * _cap;
             uint256 maxReturn = maxTotalPayout > claimedReward ? maxTotalPayout - claimedReward : 0;
             returnAmount = principal > maxReturn ? maxReturn : principal;
         }
+        if (returnAmount > redeemed) returnAmount = redeemed;
 
         if (returnAmount > 0) {
             vault.settlePrincipal(msg.sender, returnAmount, 0);
```

**Why it stops the exploit.** The attack mints 36 orders at the inflated PSTAR price, dumps PSTAR,
and withdraws each order's 1,000 USDT face value, which `_ensureUSDTBalance` funds by selling the
vault's shared LP. With the fix, each inflated order is paid only what its own LP redeems for after
the dump, about 173.5-176 USDT instead of 1,000; the two fair orders redeem for ~1,050 USDT and are
still paid their full 1,000. The vault already holds the redeemed USDT, so it sells none of its
own LP. The same attack ends 19,052.6 USDT down instead of 10,655.3 USDT up, and the vault keeps
all 376,824.55 of its LP tokens (the original code liquidates 110,515.6 of them).

**Provenance.** [BlockSec's weekly incident roundup](https://blocksec.com/blog/weekly-web3-security-incident-roundup-mar-30-apr-5-2026)
names the cause: the protocol put user funds into LP positions that move with the market but
still promised to settle a fixed amount, so withdrawals paid historical face value instead of the
LP's redeemable value. No protocol post-mortem, fix commit or patched redeploy was found, and
the roundup gives no remediation, so the code change is ours: it removes that cause where the
payout is decided. Deposit-side spot pricing (no TWAP) is left as is; on its own it only changes
how much LP an order gets, and once the payout follows that LP's value, minting at a manipulated
price no longer draws on other depositors' funds.

**Verified with Foundry.** The patched source ([patch/src/contracts/DayContract.sol](patch/src/contracts/DayContract.sol))
is compiled with the on-chain contract's exact compiler settings, immutables carried over, and
etched over the live `DayContract` at the fork block
([patch/runtime/](patch/runtime/0x587984549f7e61c0ed8131b1f6614f592573a43c.hex)).
[test/DayContract_patch.sol](test/DayContract_patch.sol) runs the PoC's attack against both
versions (inline, as in `DayContract_exp`, because BSC's 55M block gas limit caps a single call):

```bash
_shared/run_poc.sh 2026-03-DayContract_exp --match-path test/DayContract_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsSharedLP` (control, original code) | PASS: attacker +10,655.26 USDT; vault LP 376,824.55 → 266,308.91 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: attacker -19,052.62 USDT; vault LP unchanged at 376,824.55, vault USDT 16.30 → 119.64 |
| `test_patched_honestDepositWithdraw` (no manipulation) | PASS: 1,000 USDT deposited, 997.50 USDT withdrawn (the LP's value after pool fees), shared LP untouched |
| `test_patched_fullPrincipalWhenLPCovers` (price rose after deposit) | PASS: full 1,000 USDT principal paid; the extra 492.04 USDT the LP redeemed for stays in the vault |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `withdraw()`. "Go to the fix" stops at the first inflated-spot order,
where the 1,000 USDT payout is cut to the ~176 USDT its LP redeemed for.

---

## References

- ExVul: https://x.com/exvulsec/status/2038606487581495329
