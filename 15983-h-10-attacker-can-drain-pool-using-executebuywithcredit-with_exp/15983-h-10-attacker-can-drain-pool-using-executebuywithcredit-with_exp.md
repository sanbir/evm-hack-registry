# ParaSpace — [H-10] Attacker can drain pool using executeBuyWithCredit

> **Vulnerability classes:** wrong-condition · direct-drain · marketplace adapter mismatch

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/15983-h-10-attacker-can-drain-pool-using-executebuywithcredit-with.md -->
<!-- date: 2022-11 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `severity/high` · `sector/lending` · `sector/nft` · `sector/nft-marketplace` · genome: `wrong-condition` · `direct-drain` · `use-reentrancy-guard`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — drain ERC20 inventory from the Pool via maker/taker price mismatch |
| **Protocol** | [ParaSpace](https://code4rena.com/reports/2022-11-paraspace) |
| **Vulnerable code** | `LooksRareAdapter.getAskOrderInfo` — consideration uses `makerAsk.price` only |
| **Bug class** | Accounting vs execution price mismatch |
| **Finding** | Code4rena 2022-11-paraspace · #15983 (H-10) · reporter **Trust** |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Pool charges the user from OrderInfo consideration built with **maker** price.
2. LooksRare exchange transfers **taker** price from the pool to the maker.
3. Attacker is both sides: maker=10, taker=1000 → net drains 990 of pool funds (+ keeps NFT path).

---

## The vulnerable code

```solidity
consideration[0] = ConsiderationItem({
    ...
    startAmount: makerAsk.price, // @> VULN: maker price only - exchange moves takerBid.price
    endAmount: makerAsk.price,
    // FIX: require(makerAsk.price == takerBid.price)
    ...
});
```

---

## Diagrams

```mermaid
sequenceDiagram
    participant A as Attacker maker+taker
    participant P as Pool
    participant L as LooksRareAdapter
    A->>P: buyWithCredit payload maker10 taker1000
    P->>L: getAskOrderInfo
    L-->>P: consideration price 10
    P->>P: pull 10 DAI from attacker
    P->>A: pay taker price 1000 DAI
    Note over P: 990 inventory drained
```

---

## Impact

PoC harm: **990 DAI** drained from pool inventory; attacker ends with profit and NFT.

## Remediation

Require `makerAsk.price == takerBid.price` (or build consideration from the price the exchange actually transfers).

## Fix

**Reject LooksRare orders whose taker price differs from the maker price.** `getAskOrderInfo`
gets one `require` before it builds the consideration: the maker price it charges the buyer must
equal the taker price the exchange pays out. Nothing else changes; the require takes the place of
a blank line, so every other line keeps its number, and the interface is the same.

```diff
         (TakerOrder memory takerBid, MakerOrder memory makerAsk) =
             abi.decode(params, (TakerOrder, MakerOrder));
         orderInfo.maker = makerAsk.signer;
-
+        require(makerAsk.price == takerBid.price, "INVALID_MARKETPLACE_ORDER"); // FIX: charged price == price the exchange moves
         ConsiderationItem[] memory consideration = new ConsiderationItem[](1);
```

**Why it stops the exploit.** The attack only works because two prices are allowed to differ:
the pool charges the consideration amount (the maker price, 10 DAI) and the exchange step pays the
taker price (1000 DAI), so the pool covers the 990 gap from its own inventory. With the fix the
mismatched payload (10 vs 1000) reverts in the adapter with `INVALID_MARKETPLACE_ORDER`, before the
downpayment is pulled or any pool DAI moves. The pool keeps its 990 DAI, the attacker keeps its
10 DAI and the NFT, and the profit is 0. An order with equal prices goes through as before.

**Provenance.** This is the Recommended Mitigation from the finding
([code-423n4/2022-11-paraspace-findings#498](https://github.com/code-423n4/2022-11-paraspace-findings/issues/498));
its sample `require(makerAsk.price, takerBid.price)` does not compile as written, so the patch
writes the intended equality check. ParaSpace's shipped fix
([para-space/paraspace-core PR #284, commit dcbdeec](https://github.com/para-space/paraspace-core/commit/dcbdeecea7f41cfbe0e53903cc0201061bd46b56))
reaches the same equality another way: the adapter now requires `makerAsk.strategy` to be
`STRATEGY_ALLOWED` (LooksRare's `StrategyStandardSaleForFixedPrice`, whose `canExecuteTakerBid`
checks `makerAsk.price == takerBid.price`) and `takerBid.taker` to be the pool. The PoC's reduced
orders have no strategy field and no exchange contract, so the patch checks the price equality
directly instead of modelling the strategy whitelist.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/15983-h-10-attacker-can-drain-pool-using-executebuywithcredit-with.sol](patch/src/test/15983-h-10-attacker-can-drain-pool-using-executebuywithcredit-with.sol);
[test/15983-h-10-attacker-can-drain-pool-using-executebuywithcredit-with_patch.sol](test/15983-h-10-attacker-can-drain-pool-using-executebuywithcredit-with_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: attacker pays 10 DAI, receives 1000; pool drained of 990 DAI, NFT kept |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `INVALID_MARKETPLACE_ORDER`; pool keeps 990 DAI, attacker keeps 10 DAI and the NFT |
| `test_patched_honestBuyWithMatchingPrices` (functionality) | PASS: a 100/100 order charges the buyer 100 DAI, pays the seller 100, delivers the NFT; pool inventory stays 990 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed adapter. "Go to the fix" stops on the price check that now reverts.

## Sources

- [AuditVault #15983](https://github.com/Auditware/AuditVault/blob/main/findings/15983-h-10-attacker-can-drain-pool-using-executebuywithcredit-with.md)
- [Code4rena 2022-11-paraspace](https://code4rena.com/reports/2022-11-paraspace)
- `code-423n4/2022-11-paraspace@c6820a2` `paraspace-core/contracts/misc/marketplaces/LooksRareAdapter.sol`
