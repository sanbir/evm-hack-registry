# Notional V1 escrow — unbacked fCash mint overflows uint128 ladders and settles as cash

> **Vulnerability classes:** vuln/arithmetic/overflow · vuln/logic/missing-validation · vuln/input-validation/missing

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Source test: [test/NotionalFinance_exp.sol](test/NotionalFinance_exp.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **$1.727M** — **69,257.372677950923155658 DAI** + **1,658,524.864122 USDC** (exact) [output.txt](output.txt) |
| **Vulnerable contracts** | ERC-1155 trade proxy [`0xBbA89957…f08`](https://etherscan.io/address/0xBbA899578bd3fA3DAa863A340f5600797993eF08) · Portfolios [`0x0A472111…920`](https://etherscan.io/address/0x0A4721117040ABF319b954aBF13F654505C34920) · Escrow [`0x9abd0b88…683`](https://etherscan.io/address/0x9abd0b8868546105F6F48298eaDC1D9c82f7f683) |
| **Attacker EOA** | [`0xDaCC235a494750193695A111D715c2ca12b5Ce38`](https://etherscan.io/address/0xDaCC235a494750193695A111D715c2ca12b5Ce38) |
| **Attack txs** | TX1 [`0xe1589a19…d60a`](https://etherscan.io/tx/0xe1589a19fe742f0d553889214abade69551fe944acffac014c28cc07b325d60a) (block **25,900,220**) mints overflowed fCash. TX2 [`0xc3f3e318…4efa`](https://etherscan.io/tx/0xc3f3e318f7ab2d0daaba59e6ec901d25d1fe8a89aafe2b2b62e3b9aee1a24efa) (block **25,900,234**) settles + withdraws |
| **Chain / block / date** | Ethereum / fork **25,900,219** / 2026-09-03 |
| **Bug class** | `safeTransferFrom` of fCash from an account that does not hold it still **mints a payer/receiver pair**. A ~2^128 short overflows the escrow's **uint128** cash ladder so the unbacked long settles at maturity as a real, withdrawable claim sized to the escrow's entire live balance |

---

## TL;DR

Notional V1 books an ERC-1155 fCash transfer as a **minted pair**: a CASH_PAYER (debt / short, assetType 2) on `from` and a CASH_RECEIVER (claim / long, assetType 3) on `to` — **even when `from` never held the token**. Escrow nets each account's fCash in **uint128** cash ladders.

Minting a short of value **~2^128** overflows that ladder. The offsetting long on a helper account is then a real cash claim. After the near-market maturity (`ts 1788480000`, ~73s after TX1), `Portfolios.settleMaturedAssets` + `Escrow.withdraw` pull the escrow's **entire** DAI and USDC balances.

Two permissionless txs from the attacker EOA. Four helper contracts (A1 seed counterparty, B_HUB mule, C_DAI / D_USDC claim holders) keep per-account ladders separate. Overflow-triggering sizes are the escrow's own live balances.

---

## Background

Notional V1 (this is the legacy ERC-1155 / Portfolios / Escrow stack; CertiK labeled the mint path `mintfCashPair`). fCash is a dated cashflow token. Transfers that the protocol treats as **pair mints** (not moving an existing position) must be collateralized. Here they are not: `safeTransferFrom` from an empty account still creates both legs.

Cash ladders are `uint128`. A short of `type(uint128).max` wraps the net to a **non-negative** free-collateral reading — the mule looks over-collateralized instead of deep in debt, so protocol checks pass.

---

## The vulnerable code

Public surface the PoC calls (verified Notional V1):

```solidity
// IERC1155Trade
function safeTransferFrom(address from, address to, uint256 id, uint256 value, bytes calldata data) external;
function encodeAssetId(uint8 assetType, uint16 instrumentGroupId, uint32 maturity, bytes1 tradeType) external view returns (uint256);

// IPortfolios
function settleMaturedAssets(address account) external;
function freeCollateralViewAggregateOnly(address account) external view returns (int256);

// IEscrow
function withdraw(address token, uint128 amount) external;
```

The mint-from-empty-`from` path is the bug: Notional creates CASH_PAYER on `from` and CASH_RECEIVER on `to` regardless of prior holdings. Netting `value ≈ 2^128 - 1` through a uint128 ladder wraps.

CertiK's public note matches: `mintfCashPair(1)` rounds a −1 liability to 0 in DAI→ETH free collateral; `mintfCashPair(2^256-1)` truncates −2^128 via `uint128(abs())`.

---

## Root cause

1. **Unbacked pair mint** via ERC-1155 transfer from an account that does not hold the id.
2. **uint128 cash ladder** cannot represent a 2^128-scale short; wrap makes free-collateral non-negative.
3. **Maturity settlement treats the wrapped long as cash**, withdrawable up to the escrow's real ERC-20 balance.
4. **No identity / occupancy check** tying a receiver claim to a solvent payer.

---

## Preconditions

- Escrow still holds DAI + USDC (69,257 DAI and 1,658,524 USDC at the fork).
- An active cash-market maturity that falls inside a short window (near market matures at 1788480000; TX1 at 1788479927, TX2 at 1788480095).
- Ability to deploy four helper accounts so ladders stay separate.

---

## Attack walkthrough

TX1 (`setup`, warp 1_788_479_927):

1. Deploy helpers A1, B_HUB, C_DAI, D_USDC; wire `setApprovalForAll`.
2. Read active maturities; size drains to `DAI.balanceOf(escrow)` / `USDC.balanceOf(escrow)`.
3. Seed: 1-unit payer near (this → A1); `OVERFLOW_SEED = 2^128-1` payer far (this → B_HUB). Orchestrator still free-collateral 0.
4. B_HUB `pushFCash` of escrow-sized **payer near** to C_DAI and **receiver near** to D_USDC. B_HUB holds no near fCash — pair is minted anyway; uint128 wraps. B_HUB free-collateral ≥ 0.

TX2 (`drain`, warp 1_788_480_095):

5. C_DAI / D_USDC `settleMaturedAssets` then `escrow.withdraw` the full remaining DAI / USDC to the attacker EOA.

```
attacker DAI gain:  69257.372677950923155658
attacker USDC gain: 1658524.864122
[PASS] testExploit()
```

Wei-exact vs the incident.

---

## Diagrams

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker EOA
    participant X as Exploit orchestrator
    participant H as B_HUB mule
    participant C as C_DAI / D_USDC
    participant N as Notional ERC1155
    participant E as Escrow

    A->>X: setup at ts TX1
    X->>N: seed 1-unit pair and 2^128 far pair
    X->>H: pushFCash near legs sized to escrow balances
    Note over N: mint pair even though H holds none<br/>uint128 ladder wraps
    Note over H: freeCollateral reads non-negative
    A->>X: drain after maturity
    X->>C: settleMaturedAssets
    C->>E: withdraw DAI and USDC
    E-->>A: 69257 DAI + 1.658M USDC
```

```mermaid
flowchart TD
    M["safeTransferFrom from empty account mints payer plus receiver"]
    O["value ~ 2^128 overflows uint128 cash ladder"]
    F["freeCollateral wraps to >= 0"]
    S["After maturity, fake long settles as cash"]
    W["withdraw escrow's entire DAI/USDC"]
    M --> O --> F --> S --> W
    style M fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style W fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Do not mint a payer/receiver pair unless `from` already holds the id** (or post explicit collateral that covers the short).
2. **Use int256 (or checked uint256) for cash ladders**; revert on overflow instead of wrapping.
3. **`uint128(abs())` / rounding in free-collateral must not map a huge short to 0.**
4. Cap a single mint against escrow inventory and against a max notional.

---

## Fix

**Check the uint128 cast of a balance's absolute value in the ETH conversion.** In
`ExchangeRate._convertToETH` and `_convertETHTo` (a library inlined into the Escrow
implementation `0x8a134e65…0633`), the raw `uint128(balance.abs())` becomes
`SafeCast.toUint128(uint256(balance.abs()))`, the checked cast the same function already uses for
its result. Nothing else changes: no storage, no interface, no change to the pair-mint logic.

```diff
     ) internal view returns (int256) {
         // Fetches the latest answer from the chainlink oracle and buffer it by the apporpriate amount.
         uint256 rate = _fetchExchangeRate(er, false);
-        uint128 absBalance = uint128(balance.abs());
+        uint128 absBalance = SafeCast.toUint128(uint256(balance.abs()));
```

```diff
         int256 balance
     ) internal view returns (int256) {
         uint256 rate = _fetchExchangeRate(er, true);
-        uint128 absBalance = uint128(balance.abs());
+        uint128 absBalance = SafeCast.toUint128(uint256(balance.abs()));
```

**Why it stops the exploit.** Every pair mint checks only the payer's free collateral, and that
check prices each currency balance in ETH through `_convertToETH`. The exploit contract is payer
twice on the DAI cash group: 1 unit, then `2^128 - 1`, so its net DAI balance is exactly `-2^128`.
The raw cast kept only the low 128 bits of `abs(-2^128) = 2^128`, which are all zero, so the debt
was valued at 0 ETH, free collateral read 0 and the mint passed. That unbacked `2^128 - 1` claim on
B_HUB is what backed the escrow-sized legs that C_DAI and D_USDC later settled and withdrew. With
the checked cast the second seed reverts with `SafeCast: value doesn't fit in 128 bits`, unwinding
all of TX1; TX2 finds no helpers and reverts too. The escrow keeps its 69,257.372677950923155658
DAI and 1,658,524.864122 USDC. The 1-unit seed still rounds to 0 ETH, but a 1-wei debt cannot back
anything on its own.

**Provenance.** QuillAudits' analysis
([link](https://www.quillaudits.com/blog/hack-analysis/notional-finance-integer-overflow-exploit))
names this raw cast as the root cause and recommends `SafeCast.toUint128()` or an explicit bounds
check. Notional did not ship a code fix: the V1 Escrow proxy now points to a wind-down
implementation, `EscrowTrade`
([`0xbd0cecf8…efd3`](https://etherscan.io/address/0xbd0cecf8a7b08987dfb14f70894c796b6a60efd3#code)),
that only swaps the remaining WETH, WBTC and DAI to USDC. The code fix here is ours. It applies the
recommendation to both raw casts in `ExchangeRate.sol`, since `_convertETHTo` has the same
truncation; only the `_convertToETH` one runs in this attack. Remediation items 1 and 4 above
(refusing pair mints from accounts that do not hold the id, capping a single mint) would change
how Notional V1 is meant to work and are not needed to remove the truncation.

**Verified with Foundry.** The patched source
([patch/src/cache/solpp-generated-contracts/utils/ExchangeRate.sol](patch/src/cache/solpp-generated-contracts/utils/ExchangeRate.sol))
is compiled with the on-chain Escrow implementation's exact compiler settings (solc 0.6.4) and
etched over `0x8a134e651432a902041643668940c9a9cd270633` at the fork block
([patch/runtime/](patch/runtime/0x8a134e651432a902041643668940c9a9cd270633.hex)).
[test/NotionalFinance_patch.sol](test/NotionalFinance_patch.sol) runs the PoC's own
`NotionalExploit` against both versions:

```bash
_shared/run_poc.sh 2026-09-NotionalFinance_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_escrowDrained` (control, original code) | PASS: attacker gains 69,257.372677950923155658 DAI and 1,658,524.864122 USDC; the escrow loses the same |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `setup()` reverts with `SafeCast: value doesn't fit in 128 bits`, `drain()` reverts, the escrow still holds 69,257.37 DAI and 1,658,524.86 USDC, the attacker gains nothing |
| `test_patched_collateralisedTransferSettlesAndWithdraws` (functionality) | PASS: a payer with 10,000 DAI deposited mints a 1,000 DAI fCash pair (free collateral 3.5985 ETH, receiver 0.3798 ETH); an uncollateralised payer is refused with `5`; after maturity the receiver withdraws 1,000 DAI and the payer 9,000 DAI |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Escrow. "Go to the fix" jumps to the cast in `_convertToETH` that
now reverts on the exploit's `-2^128` DAI balance.

---

## How to reproduce

```bash
_shared/run_poc.sh 2026-09-NotionalFinance_exp --mt testExploit -vvvvv
```

Expected: `[PASS] testExploit()` with DAI/USDC gains matching the stolen constants to the wei.

---

*Reference: https://x.com/CertiKAlert/status/2095797115788443893*


## References

- https://x.com/PeckShieldAlert/status/2095678080241303915 (@PeckShieldAlert secondary analysis)

- https://x.com/CertiKAlert/status/2095797981241094651 (@CertiKAlert secondary analysis)

- https://x.com/GoPlusSecurity/status/2095805166754972012 (@GoPlusSecurity secondary analysis)
