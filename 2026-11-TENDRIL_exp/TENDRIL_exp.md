# TENDRIL — the 30% sell tax calls `sellToken`, which burns the pair before the seller's input arrives

> **Vulnerability classes:** vuln/defi/fee-manipulation · vuln/oracle/spot-price · vuln/logic/missing-check
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this project folder](.). Full verbose trace: [output.txt](output.txt). The trace forks BNB Chain at block 131,653,426 and `[PASS] testExploit`.

---

## Key info

| | |
|---|---|
| **Profit** | **308,959.367543173232679069 USDT** left on the exploit after repaying a 30,641,402 USDT flash take. The pair's USDT reserve ends under 1 USDT. Headline figures were about **$555K** drained from the pair |
| **TENDRIL** | [`0xb1afdfd850da168f2cc9f742e11cdda5273973d2`](https://bscscan.com/address/0xb1afdfd850da168f2cc9f742e11cdda5273973d2), verified |
| **TENDRIL/USDT pair** | [`0x5de082471f2a9f01a61e467a32837dee830d99e0`](https://bscscan.com/address/0x5de082471f2a9f01a61e467a32837dee830d99e0) |
| **Pool controller** | [`0xd00be871eb7a5cb8a69aea41e4c95affc92e54fe`](https://bscscan.com/address/0xd00be871eb7a5cb8a69aea41e4c95affc92e54fe), unverified |
| **Attacker EOA** | [`0xb81e4aafa347b27112b7f6f5de6cf7cd516021ff`](https://bscscan.com/address/0xb81e4aafa347b27112b7f6f5de6cf7cd516021ff) |
| **Attacker contract** | [`0xc8cb6a2aa825a576e1470479046056fe414ee0f8`](https://bscscan.com/address/0xc8cb6a2aa825a576e1470479046056fe414ee0f8), held the pre-bought TENDRIL |
| **Exploit tx** | [`0xfdff4fba4327821c204af07944076ecaaee163a994398fdf4063d08712e40059`](https://bscscan.com/tx/0xfdff4fba4327821c204af07944076ecaaee163a994398fdf4063d08712e40059) |
| **Flash source** | PancakeSwap Infinity Vault [`0x238a358808379702088667322f80ac48bad5e6c4`](https://bscscan.com/address/0x238a358808379702088667322f80ac48bad5e6c4) |
| **Chain / block** | BNB Chain / fork block **131,653,426** / 2026-11-04 |
| **Bug class** | A taxed transfer into the pair calls `_poolControl.sellToken(amount)`, which dumps and `controlburn`s the pair at the live spot with no reserve floor |

## TL;DR

TENDRIL taxes a non-privileged sell into its pair 30%. The tax is not only a fee. On every such transfer the token calls the pool controller's `sellToken`, and `sellToken` sells the controller's own TENDRIL into the pair and then burns about twice that amount out of the pair's TENDRIL reserve. There is no price guard. It trusts the spot reserves.

The attacker flash-takes 30.64M USDT, buys TENDRIL through the unrestricted USDT-FLAP-TENDRIL route (the main pair blocks a direct buy), and skews the main pair with a 4.10M USDT buy that the token routes to the controller. The following taxed sell makes `sellToken` burn the pair down. The untaxed 70% of that same sell swaps against the burned reserve and takes the USDT.

The pre-held TENDRIL (about 3.306e28 wei) is a real balance on the attacker's contract at the fork block, moved with `transfer`. It is not minted. The secondary pool that produced it is already empty at this block, so the test cannot re-buy it atomically.

## The hook

From the verified token, as recovered in the PoC header:

```solidity
} else if (to == _uniswapV2Pair) {
    if (from != _poolControl && from != _markControl) { tax = 30; }
}
if (tax > 0) {
    uint256 taxAmount = (amount * tax) / 100;
    _basicTransfer(from, _poolControl, taxAmount);
    IPancakeFactory(_poolControl).sellToken(amount); // auto-liquidation, no price guard
    amount -= taxAmount;
}
```

The playground marks the sell that triggers this hook:

```solidity
// @> VULN: the taxed sell calls sellToken, which dumps and burns the pair before this input arrives
ROUTER.swapExactTokensForTokensSupportingFeeOnTransferTokens(
    TENDRIL.balanceOf(address(this)), 0, p3, address(this), block.timestamp
);
```

## Diagrams

```mermaid
sequenceDiagram
    participant A as Exploit
    participant V as Infinity Vault
    participant R as Pancake router
    participant C as Pool controller
    participant P as TENDRIL-USDT pair

    A->>V: lock and take 30.64M USDT
    A->>R: buy TENDRIL via FLAP
    A->>R: skew buy, output routed to controller
    R->>P: USDT in, TENDRIL to controller
    A->>R: sell all TENDRIL into the pair
    Note over P: 30 percent tax calls sellToken
    C->>P: dump controller TENDRIL and controlburn
    P->>A: USDT out against the burned reserve
    A->>V: repay 30.64M USDT and settle
    Note over A: about 308,959 USDT left
```

## Remediation

1. Remove the external `sellToken` call from the transfer hook, or limit it to a keeper with a deadline and a minimum output.
2. If an auto-sell stays, quote it against a reserve floor or a TWAP, and do not burn the pair below the reserves the in-flight swap still needs.
3. Do not run the hook before the pair has accounted the seller's input.

## Fix

**Stop calling the pool controller's sellToken from inside a taxed transfer.** `_transfer` still
charges the 30% sell tax and still sends it to `_poolControl`. It only drops the
`sellToken(amount)` call that ran in the middle of the seller's transfer (remediation item 1
above). Storage layout, the external interface and the `controlburn` permission are unchanged.

```diff
         if (tax > 0) {
             uint256 taxAmount = (amount * tax) / 100;
             _basicTransfer(from, _poolControl, taxAmount);
-            IPancakeFactory(_poolControl).sellToken(amount);
             amount -= taxAmount;
         }
```

**Why it stops the exploit.** The drain needs the controller to dump, `controlburn` the pair's
TENDRIL (2x the sell, 78.1B) and `sync` while the seller's transfer is still in progress, so the
untaxed 70% lands on a pair holding 6,678 wei of TENDRIL. With the call gone nothing is burned or
synced mid-transfer. The same 39.05B sell is priced against the skewed but real reserves: the 70%
(27.34B TENDRIL) returns 1,354,775 USDT instead of 4,421,023. The exploit then holds 27,884,113
USDT, 2,757,289 short of the 30,641,402 USDT flash take, and the repayment reverts with
`BEP20: transfer amount exceeds balance`. The whole lock unwinds and the pair keeps its
555,670.54 USDT.

**Provenance.** No official post-mortem, fix commit or patched redeploy of TENDRIL was found.
Public analyses ([Cryptonomist](https://en.cryptonomist.ch/2026/11/06/sell-triggered-token-burn-tendril/);
CertiK Alert as summarised by [Phemex](https://phemex.com/fr/news/article/tendril-sell-mechanism-flaw-leads-to-555k-in-losses-102479))
name the cause: the sell hook calls `sellToken` with the full sell amount, and that burns the
pair's TENDRIL and syncs the reserves before the rest of the sell arrives. The pool controller is
unverified, so the patch goes in the verified token. The code change is ours. Moving the call
after the seller's transfer is not an alternative: `sellToken` ends with the pair's `sync` (see the
trace), which would then count the seller's input as reserve and leave the router's swap with no
input. Capping `controlburn` would need a limit that nothing in the protocol defines.

**Verified with Foundry.** The patched source ([patch/src/TENDRIL.sol](patch/src/TENDRIL.sol)) is
compiled with the on-chain contract's exact compiler settings and etched over the live token at
the fork block ([patch/runtime/](patch/runtime/0xb1afdfd850da168f2cc9f742e11cdda5273973d2.hex)).
[test/TENDRIL_patch.sol](test/TENDRIL_patch.sol) runs the PoC's own `TENDRILExploit` against both
versions:

```bash
_shared/run_poc.sh 2026-11-TENDRIL_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_pairDrained` (control, original code) | PASS: pair USDT 555,670.54 → 0.000000000000000002, exploit profit 308,959.37 USDT |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `BEP20: transfer amount exceeds balance`; pair keeps 555,670.54 USDT and its TENDRIL, exploit gets 0 |
| `test_patched_honestSellStillWorks` (functionality) | PASS: a wallet transfer works; a 1B TENDRIL sell sends the 300M tax to the controller, the pair gets exactly 700M, nothing is burned, and the seller receives the constant-product price (698.55 USDT) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed token. "Go to the fix" jumps to the taxed sell inside `_transfer`,
which now goes straight from the tax to `amount -= taxAmount` with no `sellToken` call.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-11-TENDRIL_exp -vv
```

`testExploit` asserts the pair's USDT reserve is under 1 USDT and the exploit's profit is within 0.1% of 308,959.367 USDT.
