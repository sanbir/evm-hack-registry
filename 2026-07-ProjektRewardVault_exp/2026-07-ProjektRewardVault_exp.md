# Projekt Reward Vault: fake-purchase allocation from an unverified balance delta

<!-- source-defihacklabs: https://github.com/SunWeb3Sec/DeFiHackLabs/pull/1209 (ProjektRewardVault_exp.sol) -->
<!-- defihacklabs-sol: https://github.com/SunWeb3Sec/DeFiHackLabs/blob/main/src/test/2026-07/ProjektRewardVault_exp.sol -->

> **Vulnerability classes:** vuln/logic · vuln/access-control

> **Reproduction:** a self-contained, faithful reconstruction of the incident's core
> bug — local deploy, **no fork** — both gates green (registry `forge test` PASS +
> browser Playground `VERDICT: PASS`). Basis: [DeFiHackLabs PR #1209](https://github.com/SunWeb3Sec/DeFiHackLabs/pull/1209)
> ([`ProjektRewardVault_exp.sol`](https://github.com/SunWeb3Sec/DeFiHackLabs/blob/main/src/test/2026-07/ProjektRewardVault_exp.sol), the upstream fork replay).

---

## Key info

| | |
|---|---|
| **Loss** | ~301.7 ETH |
| **Chain** | Ethereum |
| **Vulnerable contract** | `0xce01759b…` (Finding #2026: RewardVault) |
| **Bug class** | Finding #2026: RewardVault |

---

## Root cause

The reward vault exposes a permissionless trackPurchase(buyer) that credits an ETH allocation sized from the buyer's memecoin token-balance DELTA, but never checks that any real ETH was spent to acquire those tokens. The attacker manufactures a large balance delta for free (flash-borrow WETH, push it through Uniswap V2 memecoin pairs and skim the tokens back), calls trackPurchase to register the inflated allocation, then massWithdraw() pays it out - draining 301.70468 ETH from the vault's reward pool.

```solidity
    // @> VULN: permissionless. Credits an ETH allocation from the buyer's memecoin
```

## Why it's exploitable here

The reward vault exposes a permissionless trackPurchase(buyer) that credits an ETH allocation sized from the buyer's memecoin token-balance DELTA, but never checks that any real ETH was spent to acquire those tokens. The attacker manufactures a large balance delta for free (flash-borrow WETH, push it through Uniswap V2 memecoin pairs and skim the tokens back), calls trackPurchase to register the inflated allocation, then massWithdraw() pays it out - draining 301.70468 ETH from the vault's reward pool.

## Attack path

```mermaid
flowchart TD
  S0["Allocation from an unverified balance"]
  S1["Exploit driver"]
  S2["Fake-purchase drain"]
  S3["Execution step"]
  S4["Setup: the ETH reward pool"]
  H["The reward vault exposes a permissionless trackPurchase("]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line:

1. **L54** — Allocation from an unverified balance: Root cause: trackPurchase credits an ETH allocation from the buyer's memecoin balance DELTA, with no proof that any ETH was ever paid to acquire the tokens.
2. **L68** — Exploit driver: The reproduction manufactures a free memecoin balance and redeems it as a fake purchase.
3. **L70** — Fake-purchase drain: The attacker registers the inflated allocation, then massWithdraw() pays out the ETH reward pool.
4. **L71** — Execution step: The reward vault exposes a permissionless trackPurchase(buyer) that credits an ETH allocation sized from the buyer's memecoin token-balance DELTA, but never checks that any real ETH was spent to acquire those tokens. The attacker manufactures a large balance delta for free (flash-borrow WETH, push it through Uniswap V2 memecoin pairs and skim the tokens back), calls trackPurchase to register the inflated allocation, then massWithdraw() pays it out - draining 301.70468 ETH from the vault's reward pool.
5. **L73** — Setup: the ETH reward pool: Setup: the vault's ~400 ETH reward pool (modelled as WETH) is the drained asset.
6. **L76** — Setup: WETH is the reward asset: Setup: WETH stands in for the vault's ETH reward pool.
7. **L77** — Setup: the manufactured token: Setup: the memecoin whose balance delta the vault trusts as a 'purchase'.

## PoC

Registry (Foundry, local deploy — faithful reconstruction + harm-asserting test):

```bash
cd 2026-07-ProjektRewardVault_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the
harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc`
**VERDICT: PASS**).

## Fix

**Accept purchase reports only from the memecoin, not from any caller.** `trackPurchase` gets one
new first statement, `require(msg.sender == address(memecoin), "only token")`, so only the
purchase token the vault was built for can report a buy. The balance-delta sizing,
`massWithdraw`, the storage layout and the external interface are unchanged.

```diff
-    // @> VULN: permissionless. Credits an ETH allocation from the buyer's memecoin
-    // balance DELTA with NO proof that any ETH was ever paid to acquire the tokens.
+    // FIX: no longer permissionless. Only the memecoin's own purchase path may report a buy.
     function trackPurchase(address buyer) external {
+        require(msg.sender == address(memecoin), "only token"); // FIX: callers cannot report their own balance as a purchase
         uint256 bal = memecoin.balanceOf(buyer);
         uint256 delta = bal - lastSeen[buyer]; // @> VULN: allocation sized from an unverified balance delta
         allocation[buyer] += delta;            // 1 token delta == 1 wei of ETH reward allocation
```

**Why it stops the exploit.** The attack gives itself 301.70468 memecoin for free (on-chain:
flash-loaned WETH pushed through Uniswap V2 pairs and skimmed back), then calls
`trackPurchase(address(this))` so the vault books that balance as a purchase. With the fix the
caller is the attacker's contract, not the token, so the call reverts with `only token` before any
balance is read. `run()` reverts, no allocation is booked, `massWithdraw` is never reached and the
vault keeps its whole 400.66232 ETH (WETH) reward pool. A direct call from any other address is
refused the same way. The fix assumes the token reports only real buys paid in ETH. In this model
the memecoin has no transfer hook, so only the token itself (in the test, a prank) can report a
purchase. A production fix should also size the allocation from the ETH the vault actually
received rather than from the balance delta, so that a skim out of a pair cannot pass as a buy.

**Provenance.** The vault (`0x574fc478…42cb`) is unverified, and no post-mortem, fix commit or
patched redeploy was found. The upstream PoC
([DeFiHackLabs PR #1194](https://github.com/SunWeb3Sec/DeFiHackLabs/pull/1194), "add Projekt
reward-vault self-dealing PoC (~301.7 ETH, Ethereum)") names the root cause as a permissionless
`trackPurchase` that sizes an ETH allocation from the buyer's balance delta without checking that
any ETH was spent. The code fix is ours: it removes the permissionless part by letting only the
memecoin, fixed at construction, report a buy, so a caller can no longer have a balance it made
itself booked as a purchase. Correction: the upstream PoC is PR #1194, the PR that adds
`src/test/2026-07/ProjektRewardVault_exp.sol`. The PR #1209 cited at the top of this write-up and
under Sources is a different submission (it adds `src/test/2026-08/FoxLpBondsPool_exp.sol`).

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/2026-07-ProjektRewardVault.sol](patch/src/test/2026-07-ProjektRewardVault.sol);
[test/2026-07-ProjektRewardVault_patch.sol](test/2026-07-ProjektRewardVault_patch.sol) runs the
same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_fakePurchaseAllocation_drainsEthPool` (control, original code) | PASS: 301.70468 ETH (WETH) drained from the vault |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `only token`; the vault keeps 400.66232 WETH, the attacker gets 0, no allocation booked; a direct self-report reverts too |
| `test_patched_tokenReportedPurchasePaysOut` (honest flow) | PASS: buys of 5 and then 2 tokens, reported by the token, book a 7-token allocation and `massWithdraw` pays exactly 7 WETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops where the exploit's call enters
`trackPurchase`, whose new first statement reverts.

## Sources

- **Basis / upstream PoC:** [DeFiHackLabs PR #1209 — ProjektRewardVault_exp.sol](https://github.com/SunWeb3Sec/DeFiHackLabs/blob/main/src/test/2026-07/ProjektRewardVault_exp.sol) (fork replay of the on-chain tx).
- DeFiHackLabs incident collection: [SunWeb3Sec/DeFiHackLabs](https://github.com/SunWeb3Sec/DeFiHackLabs).
