# Nested Finance — tokens sent directly to the FeeSplitter inflate the payout of newly issued shares

> **Vulnerability classes:** vuln/defi/donation-inflated-payout · vuln/logic/balance-based-accounting · vuln/access-control/unprotected-function
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks Polygon at block 99,344,964 and `[PASS] testExploit` plus `[PASS] testControl_NoDonationNoProfit`.

---

## Key info

| | |
|---|---|
| **Loss** | **11,871.449356 USDC.e** drained from the Nested FeeSplitter in this transaction (it held 11,917.264973 USDC.e and was left with 45.815617); the attacker kept **11,291.830236 USDC.e** after repaying the flash loan. The campaign ran 13 txs across Polygon, BSC and Ethereum for ~20K USD in total. The seedless Playground nets the same 11,291.830236 USDC.e. |
| **Vulnerable contract** | Nested FeeSplitter [`0x449D088C9f184AF598fe72d26742A58A11c5200f`](https://polygonscan.com/address/0x449d088c9f184af598fe72d26742a58a11c5200f#code) |
| **Victim** | the FeeSplitter's shareholders — the NFT owners, Nested treasury and buybacker whose fees were sitting unclaimed in the contract |
| **Attack tx** | [`0xd362a3d5fdd4048d2987d947558ded1685d55d3f5b63671cc579485603605735`](https://polygonscan.com/tx/0xd362a3d5fdd4048d2987d947558ded1685d55d3f5b63671cc579485603605735) |
| **Chain / block / date** | Polygon / fork block **99,344,964** (one block before the attack tx) / 2026-12-19 |

## TL;DR

`FeeSplitter` is an OpenZeppelin-style payment splitter: it keeps a share count per token and pays each account `getAmountDue = totalReceived * shares / totalShares - released`. The flaw is that `totalReceived` is computed as `totalReleased + token.balanceOf(this)` — it reads the contract's **raw token balance**. Every legitimate fee that arrives through `sendFees`/`sendFeesWithRoyalties` adds exactly one share per token unit, so shares and balance move together and the ratio stays honest. But tokens transferred **straight to the contract** raise the balance (and therefore `totalReceived`) without minting any shares, so every existing share is suddenly worth more than the unit that bought it.

`sendFeesWithRoyalties(royaltiesTarget, token, amount)` has no access control and accepts **any** `royaltiesTarget`, which is credited `amount * royaltiesWeight / totalWeights` shares. The attacker flash-borrows USDC.e from Aave V3, donates `36 x totalShares(USDC.e)` directly to the FeeSplitter to inflate the pot, then repeats 18 times: deploy a fresh contract, name it the royalties target of a fee of `1.5 x` the original `totalShares`, and have it call `releaseTokensNoETH`. Because the fee is a large slice of the now-inflated balance, the fresh account claims several times what it paid in. 18 rounds pull the donated tokens back out **together with** the 11,871.45 USDC.e that belonged to the real shareholders. The Aave loan is repaid with its 0.05% premium and the attacker keeps 11,291.83 USDC.e.

Reproduction: one flash-loaned transaction drains the FeeSplitter from 11,917.26 USDC.e down to 45.82 USDC.e. A benign participant that pays a fee and claims without the direct donation only ever gets its diluted pro-rata back — strictly less than the fee — so the negative control *loses* 22,984.76 USDC.e, isolating the donation as the entire source of the gain.

## The call

```solidity
function getAmountDue(address _account, IERC20 _token) public view returns (uint256) {
    TokenRecords storage _tokenRecords = tokenRecords[address(_token)];
    uint256 _totalShares = _tokenRecords.totalShares;
    if (_totalShares == 0) return 0;

    uint256 totalReceived = _tokenRecords.totalReleased + _token.balanceOf(address(this)); // @> counts raw balance
    return
        (totalReceived * _tokenRecords.shares[_account]) /
        _totalShares -
        _tokenRecords.released[_account];
}
```

`totalReceived` is derived from `_token.balanceOf(address(this))`, so any USDC.e sent to the contract without going through a fee function is split among whatever shares already exist. Minting a big block of fresh shares right after a large donation lets the new account skim both the donation and everyone else's unclaimed balance.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant V as AaveV3
    participant F as FeeSplitter
    A->>V: flash loan USDC
    A->>F: donate 36x totalShares directly
    loop 18 rounds
        A->>F: sendFeesWithRoyalties fresh target
        F->>A: releaseTokensNoETH inflated payout
    end
    A->>V: repay loan plus premium
```

## Fix

**Account the fees the contract actually receives instead of reading its live balance.** The one point that is wrong is `getAmountDue` deriving `totalReceived` from `token.balanceOf(this)`. Track a `totalReceived` accumulator on each `TokenRecords`, bump it only by the measured `amountReceived` inside `_sendFees` (the single choke point both fee entry points pass through), and read that accumulator in `getAmountDue`. Donated tokens then never enter the share math.

```diff
 struct TokenRecords {
     uint256 totalShares;
     uint256 totalReleased;
+    uint256 totalReceived;
     mapping(address => uint256) shares;
     mapping(address => uint256) released;
 }
@@
 function _sendFees(IERC20 _token, uint256 _amount, uint256 _totalWeights) private {
     Shareholder[] memory shareholdersCache = shareholders;
+    tokenRecords[address(_token)].totalReceived += _amount; // only fees paid through this path count
     for (uint256 i = 0; i < shareholdersCache.length; i++) {
         _addShares(
             shareholdersCache[i].account,
             (_amount * shareholdersCache[i].weight) / _totalWeights,
             address(_token)
         );
     }
     emit PaymentReceived(_msgSender(), address(_token), _amount);
 }
@@
 function getAmountDue(address _account, IERC20 _token) public view returns (uint256) {
     TokenRecords storage _tokenRecords = tokenRecords[address(_token)];
     uint256 _totalShares = _tokenRecords.totalShares;
     if (_totalShares == 0) return 0;

-    uint256 totalReceived = _tokenRecords.totalReleased + _token.balanceOf(address(this));
+    uint256 totalReceived = _tokenRecords.totalReceived; // tracked on fee receipt; ignores donations
     return
         (totalReceived * _tokenRecords.shares[_account]) /
         _totalShares -
         _tokenRecords.released[_account];
 }
```

**Why it stops the exploit.** The drain depends entirely on the direct donation raising `totalReceived` without minting shares. Once `totalReceived` only moves when `_sendFees` records a paid-in fee, a raw `transfer` to the FeeSplitter is invisible to the payout formula — the donated 36×`totalShares` sits in the balance but is never claimable. A fresh royalties target then claims at most its honest pro-rata of real fees, which is less than the fee it paid, so the round-trip nets a loss exactly like the negative-control test. Because `_sendFees` is the only place both `sendFees` and `sendFeesWithRoyalties` mint shares, this is the single accrual point that must be kept in step with the share count.

> **Provenance.** The incident was flagged by [@_sikk718](https://x.com/_sikk718/status/2136151801942712476). The FeeSplitter source is verified on PolygonScan (Solidity 0.8.11); no fixed redeploy was found, so the diff above is the recommended patch, not something the project is known to have shipped.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-NestedFinance_exp -vv
```

`testExploit` reproduces the attack tx: it asserts the FeeSplitter loses exactly 11,871.449356 USDC.e and the attacker nets exactly 11,291.830236 USDC.e. `testControl_NoDonationNoProfit` runs the same fee-and-claim path **without** the direct donation and asserts it loses money, isolating the donation-inflated payout as the sole source of profit.
