# InfinitySix — Stale 1-min TWAP + Instant Referral Bonus Over-Mint

<!-- non-defihacklabs -->

> **Vulnerability classes:** vuln/oracle/price-manipulation · vuln/logic/incorrect-calculation

> **Reproduction:** Foundry PoC in [this project folder](.) — ONLINE archive fork (BSC).
> Verbose run: [output.txt](output.txt). Verified source: [sources/InfinitySix.sol](sources/InfinitySix.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **~$273.8K USDT** attacker profit (PoC net ~$277.2K without flash fees) |
| **Vulnerable contract** | InfinitySix (direct) — [`0x1cb36b0f1efd9b738997da3d5525364c7e82a18a`](https://bscscan.com/address/0x1cb36b0f1efd9b738997da3d5525364c7e82a18a#code) |
| **i6 token** | [`0xd7684971afe4c231fa9af6b53e18eaf86438a0e6`](https://bscscan.com/address/0xd7684971afe4c231fa9af6b53e18eaf86438a0e6) |
| **USDT** | [`0x55d398326f99059ff775485246999027b3197955`](https://bscscan.com/address/0x55d398326f99059ff775485246999027b3197955) |
| **i6/USDT pair** | [`0xdc769f4d941408ab5c12db981e50ed3e69357e36`](https://bscscan.com/address/0xdc769f4d941408ab5c12db981e50ed3e69357e36) |
| **Attacker EOA** | [`0x6d1cafc890cc7dd6bf3718453367f8e0fd9851e4`](https://bscscan.com/address/0x6d1cafc890cc7dd6bf3718453367f8e0fd9851e4) |
| **Attack contract** | [`0xb38cba2562b70309fc19d06b6b0468c8fd89b025`](https://bscscan.com/address/0xb38cba2562b70309fc19d06b6b0468c8fd89b025) |
| **Attack tx** | [`0xc1b9a237…ab2f16`](https://bscscan.com/tx/0xc1b9a237a00b53a595e1e2d0d93841154ddcdf9aa217be8f395449b8e4ab2f16) |
| **Chain / block / date** | BSC / **89,703,286** (fork at 89,703,285) / Mar 31, 2026 |
| **Bug class** | Instant `directBonus` + same-tx stale TWAP settlement |

---

## TL;DR

`invest()` immediately credits the sponsor with `directBonus += 5%` of the invest amount.
`withdraw()` pays that USDT-denominated bonus in **i6 tokens priced by `twapPrice`**, but
`updateTwap()` **refuses to update more than once per minute**. Inside one transaction the
attacker:

1. Does a small self-invest under `GENESIS_USER` (locks TWAP ≈ **1.05 USDT/i6**).
2. Routes ~**$124M USDT** through a helper that invests with the attacker as referrer →
   **~$6.2M directBonus** + floods the LP (spot ≈ **15,528**).
3. Calls `withdraw()` — TWAP still ~1.05 → mints **~5.6M i6** from the project reserve
   (fair amount at spot would be ~399 i6).
4. Dumps i6 into the USDT-heavy LP for **~$125.2M**, repays capital, keeps **~$274K**.

---

## Vulnerable code

### Instant referral bonus ([sources/InfinitySix.sol](sources/InfinitySix.sol))

```solidity
if (user.referrer != address(0)) {
    User storage refUser = users[user.referrer];
    if (!refUser.isCapped) {
        refUser.directBonus += (usdtAmount * DIRECT_BONUS_RATE) / 1000; // 5%, immediate
    }
}
```

### Stale TWAP floor

```solidity
uint32 public constant TWAP_UPDATE_INTERVAL = 1 minutes;

function updateTwap() public {
    // ...
    if (timeSinceLastUpdate < TWAP_UPDATE_INTERVAL) return; // same-tx: always early-return
    // ...
}

function withdraw() external nonReentrant {
    if (uniswapPair != address(0)) { updateTwap(); }
    // ...
    uint256 effectivePrice = twapPrice > minTwapPrice ? twapPrice : minTwapPrice;
    uint256 tokensToTransfer = (totalUsdtToWithdraw * WAD) / effectivePrice;
    // transfer i6 to msg.sender (minus 5% burn)
}
```

The sponsor’s 7× payout cap is sized so `sponsorInvest * 7 ≈ referralInvest * 5%`
(885,815.60 × 7 = 6,200,709.20 = 5% of 124,014,184.40).

---

## Attack flow

```mermaid
sequenceDiagram
    participant A as Attacker
    participant H as Referral helper
    participant I as InfinitySix
    participant LP as Pancake i6/USDT

    A->>I: invest(885.8k USDT, GENESIS)
    Note over I: TWAP observation ~1.05
    A->>H: fund 124M USDT
    H->>I: invest(124M, sponsor=A)
    Note over I: directBonus[A]+=6.2M#59; LP spot→15k
    A->>I: withdraw()
    Note over I: updateTwap early-return#59; pay ~5.6M i6 @ 1.05
    A->>LP: dump i6 → ~125.2M USDT
    Note over A: net ~$274K after capital return
```

---

## PoC notes

- ONLINE fork via `BSC_RPC_URL` (default `https://bsc-mainnet.public.blastapi.io`).
- Capital is `deal`’d USDT (live attack used Moolah WBNB flash → Venus → PancakeV3 flash).
- Run: `BSC_RPC_URL=... forge test --match-contract InfinitySix_exp -vv`
- Expected: `[PASS]`, net profit **> 100k USDT** (observed ~277k).

Offline `anvil_state.json` not shipped (large multi-protocol state; ONLINE only).

---

## Fix

**Price withdrawals at the higher of the TWAP and the live pool price.** One line of
`withdraw()` now takes its i6 price from a new internal view, `_settlementPrice()`, added at the
end of the contract. It keeps the TWAP (and `minTwapPrice`) as the floor and uses the pool's spot
price when that is higher. Nothing else changes: no storage layout change, no constructor or
interface change, and `invest()` and `updateTwap()` are untouched.

```diff
-        uint256 effectivePrice = twapPrice > minTwapPrice ? twapPrice : minTwapPrice;
+        uint256 effectivePrice = _settlementPrice(); // FIX: never below the live pool price
 
         uint256 tokensToTransfer = (totalUsdtToWithdraw * WAD) / effectivePrice;
         require(projectToken.balanceOf(address(this)) >= tokensToTransfer, "Not enough tokens in contract");
     ...
         IERC20(tokenAddress).safeTransfer(DEVELOPER, amount);
+    }
+
+    // FIX: withdraw() pays USDT-denominated rewards in i6. Price them at the higher of the
+    // TWAP and the pool's current spot price, so a payout never buys more i6 than the pool
+    // would sell for that USDT right now (a same-transaction pump cannot outrun the TWAP).
+    function _settlementPrice() internal view returns (uint256 price) {
+        price = twapPrice > minTwapPrice ? twapPrice : minTwapPrice;
+        if (uniswapPair == address(0)) return price;
+        IUniswapV2Pair pair = IUniswapV2Pair(uniswapPair);
+        (uint112 reserve0, uint112 reserve1, ) = pair.getReserves();
+        if (reserve0 == 0 || reserve1 == 0) return price;
+        (uint256 reserveToken, uint256 reserveUsdt) = pair.token0() == address(projectToken)
+            ? (uint256(reserve0), uint256(reserve1))
+            : (uint256(reserve1), uint256(reserve0));
+        uint256 spotPrice = (reserveUsdt * WAD) / reserveToken;
+        if (spotPrice > price) price = spotPrice;
     }
```

**Why it stops the exploit.** The attack needs `withdraw()` to convert the ~6.2M USDT bonus
at the pre-attack TWAP (~1.0516 USDT/i6) right after the 124M USDT referral invest has pushed the
pool to ~15,528 USDT/i6. The bonus is still credited and `updateTwap()` still returns early, but
the payout is now priced at the spot: 6,200,709.20 USDT (the 7x cap) buys ~399.3 i6, of which the
attacker gets ~379.35 after the 5% burn, instead of ~5.6M i6. The PoC's own check
(`i6Got > 1,000,000`) then reverts the whole transaction. Run without that check, the dump of
~379 i6 returns ~5.56M USDT against ~124.9M USDT put in, and the i6 reserve grows instead of
being emptied. A spot crash cannot be used the other way, because the TWAP stays the floor.

**Provenance.** No fix commit, patched redeploy or official post-mortem from InfinitySix was
found, and the DarkNavy and ExVul analyses give no remediation. BlockSec's
[analysis](https://blocksec.com/blog/weekly-web3-security-incident-roundup-mar-30-apr-5-2026)
names the cause (`invest()` moves the pool's spot price while `withdraw()` settles USDT balances
at a TWAP that refreshes at most once a minute, and both can run in one transaction) and
recommends anchoring payouts to the pool's live realizable value. This patch is our code form of
that recommendation. It leaves the instant referral bonus in place: once the payout cannot be
priced below the pool, the bonus pays its USDT value in i6 at the price anyone could buy at.

**Verified with Foundry.** The patched source
([patch/src/blackpanthercontract.sol](patch/src/blackpanthercontract.sol)) is compiled with the
on-chain contract's exact compiler settings (solc 0.8.31, via-IR, 200 runs; the original source
reproduces the deployed bytecode) and etched over the live `InfinitySix` at the fork block
([patch/runtime/](patch/runtime/0x1cb36b0f1efd9b738997da3d5525364c7e82a18a.hex)).
[test/InfinitySix_patch.sol](test/InfinitySix_patch.sol) runs the same exploit contract against
both versions:

```bash
_shared/run_poc.sh 2026-03-InfinitySix_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitProfits` (control, original code) | PASS: net profit 277,224.44 USDT; the i6 reserve falls from 5,504,107.29 to 31,068.91 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `expected multi-million i6 over-mint`; i6 reserve, pool USDT and the attacker's 124.9M USDT unchanged |
| `test_patched_attackWithoutGuardLoses` (same steps, no PoC check) | PASS: spot 15,528.20 vs TWAP 1.0516; `withdraw()` pays 379.35 i6; the attacker ends with 5,559,219.22 USDT (loss ~119.3M) |
| `test_patched_honestWithdrawStillPays` (functionality) | PASS: a 1,000 USDT investor withdraws after two days: 10.025 USDT owed, paid as 9.0329 i6 at max(TWAP 1.0516, spot 1.0543) minus the 5% burn |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `withdraw()`. "Go to the fix" jumps to the line where the payout
price is raised from the stale TWAP to the ~15,528 spot.

---

## References

- ExVul: https://x.com/exvulsec/status/2038823338034987369
- DarkNavy write-up: https://www.darknavy.org/web3/exploits/infinitysix-twap-stale-price/
