# TraitForge — incorrect percentage calculation in NukeFund and EntityForging

> **Vulnerability classes:** vuln/math/percentage-calculation · vuln/logic/fee-miscalculation · vuln/loss-of-funds/fee-misallocation

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/37917-h-03-incorrect-percentage-calculation-in-nukefund-and-entity_exp.sol](test/37917-h-03-incorrect-percentage-calculation-in-nukefund-and-entity_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/37917-h-03-incorrect-percentage-calculation-in-nukefund-and-entity.md -->
<!-- date: 2024-07 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — the owner-controlled `taxCut` parameter is documented and intended as a percentage, but both `NukeFund` and `EntityForging` compute the dev's cut as `amount / taxCut`. Any value other than the default (10) silently misallocates funds between the dev, the NukeFund pool, and NFT forgers |
| **Protocol** | [TraitForge](https://github.com/code-423n4/2024-07-traitforge) — generative-trait NFT protocol |
| **Vulnerable code** | `NukeFund.receive()` (`devShare = msg.value / taxCut`) and `EntityForging.forgeWithListed` (`devFee = forgingFee / taxCut`) |
| **Bug class** | Percentage math error: a denominator (`amount / taxCut`) used where a percentage (`amount * taxCut / 10_000`) was intended |
| **Finding** | Code4rena — TraitForge, 2024-07 · #37917 · [H-03] · reporter **Fitro** |
| **Report** | [code4rena.com/reports/2024-07-traitforge](https://code4rena.com/reports/2024-07-traitforge) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/37917-h-03-incorrect-percentage-calculation-in-nukefund-and-entity.md) |
| **Status** | Audit finding — caught in review (not exploited on-chain), sponsor-confirmed. Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident. The real
`NukeFund`/`EntityForging` sit inside the broader TraitForge NFT system; the PoC
keeps the two vulnerable one-line fee calculations verbatim and reduces the rest
to the minimal scaffolding needed to measure the misallocated ETH.

---

## TL;DR

1. `taxCut` is meant to be a **percentage** — the code's own comment calls the
   default value of 10 "the developer's share (**10%**)".
2. Both `NukeFund.receive()` and `EntityForging.forgeWithListed` compute the
   dev's cut as `amount / taxCut` — a **denominator**, not a percentage formula.
3. At the untouched default `taxCut = 10`, `1/10 == 10%`, so the bug is
   invisible — the math only *looks* correct by coincidence.
4. The owner calls `setTaxCut(5)` intending "5%" (there is no bound and no
   warning that the parameter is inverted). The actual cut becomes
   `1/5 = 20%` — **4x** the intended amount.
5. **Harm:** the dev silently collects 0.4 ETH across one NukeFund deposit and
   one forge payment (2 ETH total) instead of the intended 0.1 ETH — a 0.3 ETH
   misallocation taken directly out of the NukeFund pool (which pays nukers)
   and the forging lister's share. No attacker action is required; the bug
   fires on ordinary protocol traffic the instant an owner re-tunes the "tax
   percentage" to any value other than 10.

---

## The vulnerable code

`NukeFund.sol` (verbatim):

```solidity
// Fallback function to receive ETH and update fund balance
receive() external payable {
    uint256 devShare = msg.value / taxCut; // Calculate developer's share (10%)
    uint256 remainingFund = msg.value - devShare; // Calculate remaining funds to add to the fund
    ...
}
```

`EntityForging.sol` (verbatim, same bug):

```solidity
uint256 devFee = forgingFee / taxCut;
uint256 forgerShare = forgingFee - devFee;
```

The recommended fix (basis-point system), per the finding:

```diff
+  uint256 private constant BPS = 10_000;
-  uint256 public taxCut = 10;
+  uint256 public taxCut = 10_000;

-    uint256 devShare = msg.value / taxCut;
+    uint256 devShare = (msg.value * taxCut) / BPS;
```

## Location

| Contract | Function | Line (original) | Issue |
|----------|----------|------------------|-------|
| `EntityForging.sol` | `forgeWithListed` | L146 | `devFee = forgingFee / taxCut` |
| `NukeFund.sol` | `receive` | L41 | `devShare = msg.value / taxCut` |

---

## Root cause

`taxCut` is a single integer used directly as a **divisor**, not converted
into a percentage. `1 / taxCut` only equals `taxCut%` at the single point
`taxCut = 10` (since `1/10 = 0.1 = 10%`) — everywhere else the relationship is
inverted (`1/taxCut` shrinks as `taxCut` grows, the opposite of a percentage).
There is no basis-point constant, no bound in `setTaxCut`, and nothing in the
interface to warn that the parameter behaves this way.

## Preconditions

- The (trusted) owner calls `setTaxCut` with any value other than the default
  10, intending it as a percentage (exactly how the code's own comments and
  the finding's docs describe the parameter).
- Ordinary protocol traffic then flows through `NukeFund.receive` or
  `EntityForging.forgeWithListed` — no attacker action is needed.

## Attack walkthrough

From [output.txt](output.txt):

1. **Control** — at the untouched default `taxCut = 10`, a 1 ETH deposit into
   `NukeFund` correctly splits 0.1 ETH to the dev / 0.9 ETH to the fund (the
   coincidental case where `1/10 == 10%`).
2. The owner calls `setTaxCut(5)` on both `NukeFund` and `EntityForging`,
   intending a 5% dev cut.
3. A user's 1 ETH flows into `NukeFund` → the dev collects `1/5 = 0.2 ETH`
   (20%) instead of the intended `0.05 ETH` (5%); the fund pool books only
   0.8 ETH instead of the intended 0.95 ETH.
4. A 1 ETH forge payment flows into `EntityForging` → the identical bug fires:
   the dev collects another 0.2 ETH instead of 0.05 ETH; the forging lister
   receives 0.8 ETH instead of the intended 0.95 ETH.
5. **HARM:** across both contracts the dev collects **0.4 ETH** total instead
   of the intended **0.1 ETH** — a 0.3 ETH misallocation, straight out of the
   NukeFund pool and the forging lister's pocket.

## Diagrams

```mermaid
flowchart TD
    A["Owner calls setTaxCut(5), intending 5% dev cut"] --> B["User sends 1 ETH to NukeFund"]
    B --> C["devShare = 1 ETH / 5 = 0.2 ETH"]
    C --> D{"Intended: 5% = 0.05 ETH#59; Actual: 20% = 0.2 ETH"}
    D --> E["Dev overcharges by 0.15 ETH#59; fund pool short 0.15 ETH"]
    A --> F["User pays 1 ETH forgingFee to EntityForging"]
    F --> G["devFee = 1 ETH / 5 = 0.2 ETH (same bug)"]
    G --> H["Forging lister short 0.15 ETH"]
    E --> I["Combined: dev collects 0.4 ETH instead of intended 0.1 ETH"]
    H --> I
```

```mermaid
sequenceDiagram
    participant Owner
    participant NF as NukeFund
    participant EF as EntityForging
    participant Dev as Dev payee
    Owner->>NF: setTaxCut(5)
    Owner->>EF: setTaxCut(5)
    Note over NF,EF: intended: 5% dev cut on each
    NF->>NF: receive() 1 ETH deposit
    Note over NF: devShare = 1 ETH / 5 = 0.2 ETH (20%, not 5%)
    NF->>Dev: 0.2 ETH
    EF->>EF: forgeWithListed{value: 1 ETH}
    Note over EF: devFee = 1 ETH / 5 = 0.2 ETH (20%, not 5%)
    EF->>Dev: 0.2 ETH
    Note over Dev: dev collects 0.4 ETH total vs intended 0.1 ETH
```

## Impact

- Any owner who changes `taxCut` from its default value — reading it as a
  percentage, exactly as the code's own comments describe it — silently
  misallocates funds. Depending on direction, the dev either **overcharges**
  (small `taxCut` values, e.g. 5 → actual 20%) or **undercharges** (large
  `taxCut` values, e.g. 20 → actual 5%).
- Overcharging directly shorts the NukeFund pool (which pays out to users who
  nuke their NFTs) and NFT forgers/listers of their intended share.
- Undercharging silently starves the protocol's own dev/treasury revenue.
- No attacker action is required — the bug fires on ordinary protocol traffic
  the instant the parameter is touched, undermining the protocol's stated
  economic model and, once noticed, user trust in the fee split.

## Remediation

Implement a basis-point (BPS) system as recommended by the finding: introduce
`uint256 private constant BPS = 10_000;`, change the default `taxCut` to
`10_000` (representing 10%), replace every `amount / taxCut` with
`(amount * taxCut) / BPS`, and bound `setTaxCut` so `_taxCut <= BPS`.

## Fix

**Express taxCut in basis points and take it as a share, not a divisor.** Both contracts get a
`BPS = 10_000` constant, compute the dev's cut as `(amount * taxCut) / BPS`, start at
`taxCut = 1000` (10%, the same split as before) and reject `setTaxCut` values above `BPS`.
`BPS` is a constant, so the storage layout is unchanged; the external interface is unchanged.
This is the fix TraitForge shipped after the audit
([traitforge-contracts `NukeFund.sol`](https://github.com/TraitForge/traitforge-contracts/blob/790fa26669c442b21bc6041aa9eeee8bfd04d4c6/contracts/NukeFund/NukeFund.sol),
[`EntityForging.sol`](https://github.com/TraitForge/traitforge-contracts/blob/790fa26669c442b21bc6041aa9eeee8bfd04d4c6/contracts/EntityForging/EntityForging.sol)).

```diff
 contract NukeFund {
     address public devAddress;
-    uint256 public taxCut = 10; // default: owner intends 10% dev cut
+    uint256 private constant BPS = 10_000; // FIX: denominator of basis points
+    uint256 public taxCut = 1000; // FIX: 10% in basis points (was 10, used as a divisor)
     uint256 private fundBalance;
 
     function setTaxCut(uint256 _taxCut) external {
+        require(_taxCut <= BPS, "Tax cut cannot exceed 100%"); // FIX: a share cannot exceed 100%
         taxCut = _taxCut;
     }
 
     receive() external payable {
-        uint256 devShare = msg.value / taxCut; // @> VULN: intended "taxCut%" but computes 1/taxCut, not taxCut/100
-        // FIX: uint256 devShare = (msg.value * taxCut) / 10_000; // taxCut expressed in basis points
+        uint256 devShare = (msg.value * taxCut) / BPS; // FIX: the dev's share is taxCut basis points of the deposit
         uint256 remainingFund = msg.value - devShare; // Calculate remaining funds to add to the fund
 
 contract EntityForging {
     address public devAddress;
-    uint256 public taxCut = 10; // default: owner intends 10% dev cut
+    uint256 public taxCut = 1000; // FIX: 10% in basis points (was 10, used as a divisor)
+    uint256 private constant BPS = 10_000; // FIX: denominator of basis points
 
     function setTaxCut(uint256 _taxCut) external {
+        require(_taxCut <= BPS, "Tax cut cannot exceed 100%"); // FIX: a share cannot exceed 100%
         taxCut = _taxCut;
     }
 
     function forgeWithListed(address forgerReceiver) external payable {
         uint256 forgingFee = msg.value;
-        uint256 devFee = forgingFee / taxCut; // @> VULN: same bug — 1/taxCut instead of taxCut%
-        // FIX: uint256 devFee = (forgingFee * taxCut) / 10_000;
+        uint256 devFee = (forgingFee * taxCut) / BPS; // FIX: the dev's fee is taxCut basis points of the forging fee
         uint256 forgerShare = forgingFee - devFee;
```

**Why it stops the exploit.** The harm comes from `1 / taxCut` shrinking as `taxCut` grows, so
any value other than 10 gives a different cut than the owner set. With the fix the cut is
proportional to `taxCut`: 500 is 5%, 1000 is 10%, 2000 is 20%. In the same run the owner's
`setTaxCut(5)` now means 5 basis points, so each 1 ETH payment sends 0.0005 ETH to the dev
instead of 0.2 ETH. The run's check that the dev's NukeFund share exceeds the intended 5% fails
with `no harm: nuke dev share not inflated` and the whole run is rolled back: the dev collects
nothing (0 instead of 0.4 ETH), the fund and the lister lose nothing, and the caller keeps its
2 ETH. An owner who wants 5% sets 500 and gets exactly 0.05 ETH per 1 ETH.

**Provenance.** The finding recommends a basis-point system and the sponsor confirmed it.
TraitForge's post-audit contracts (first commit
[790fa26](https://github.com/TraitForge/traitforge-contracts/commit/790fa26669c442b21bc6041aa9eeee8bfd04d4c6)
of `TraitForge/traitforge-contracts`) ship exactly that in both contracts, with the default
`taxCut = 1000` and the same `require` on `setTaxCut`. The patch follows that code. Two details of
the recommendation's sample code are not adopted: it sets the default `taxCut` to `10_000`, which
in basis points is 100% rather than 10% (the Remediation section above repeats this), and its
EntityForging line is written as `devShare = (msg.value * taxCut) / BPS`; the patch keeps the
PoC's `devFee` / `forgingFee` names. The PoC's setters have no `onlyOwner` (the owner is the
Exploit itself), and the patch leaves that as it is.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/37917-h-03-incorrect-percentage-calculation-in-nukefund-and-entity.sol](patch/src/test/37917-h-03-incorrect-percentage-calculation-in-nukefund-and-entity.sol);
[test/37917-h-03-incorrect-percentage-calculation-in-nukefund-and-entity_patch.sol](test/37917-h-03-incorrect-percentage-calculation-in-nukefund-and-entity_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_taxCutChanged_devOverchargesOnBothContracts` (control, original code) | PASS: with `taxCut = 5` the dev collects 0.4 ETH, the fund books 0.8 ETH, the lister gets 0.8 ETH |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `no harm: nuke dev share not inflated`; dev 0, fund 0, lister 0, caller keeps 2 ETH, `taxCut` still 1000 |
| `test_patched_defaultTaxCutTakesTenPercent` (functionality) | PASS: default 1000 bps takes 0.1 ETH per 1 ETH on both contracts; fund 0.9 ETH, lister 0.9 ETH |
| `test_patched_taxCutIsBasisPoints` (functionality) | PASS: 500 bps takes 0.05 ETH per 1 ETH on both contracts (fund 0.95, lister 0.95); 2000 bps takes 0.2 ETH |
| `test_patched_setTaxCutBounded` (functionality) | PASS: `setTaxCut(10_001)` reverts with `Tax cut cannot exceed 100%` on both contracts; 10_000 is accepted |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed contracts. "Go to the fix" stops on NukeFund's `devShare` line, which
now takes 5 basis points (0.0005 ETH) instead of 20%.

## How to reproduce

```bash
cd ~/RustroverProjects/audits/evm-hack-registry/37917-h-03-incorrect-percentage-calculation-in-nukefund-and-entity_exp
forge test -vvv
# Fully local — no fork, no RPC, no anvil_state required.
# Expected: both tests PASS:
#   test_defaultTaxCut_coincidentallyCorrect        (control: default taxCut=10 happens to be correct)
#   test_taxCutChanged_devOverchargesOnBothContracts (harm: taxCut=5 -> dev collects 20% on both contracts)
```

PoC source: [test/37917-h-03-incorrect-percentage-calculation-in-nukefund-and-entity_exp.sol](test/37917-h-03-incorrect-percentage-calculation-in-nukefund-and-entity_exp.sol)
— the verbatim vulnerable one-line fee calculations from both `NukeFund` and
`EntityForging`, plus a control test showing why the bug hides at the default
value.

---

## Sources

- AuditVault finding: [37917-h-03-incorrect-percentage-calculation-in-nukefund-and-entity.md](https://github.com/Auditware/AuditVault/blob/main/findings/37917-h-03-incorrect-percentage-calculation-in-nukefund-and-entity.md)
- Original report: [code4rena.com/reports/2024-07-traitforge](https://code4rena.com/reports/2024-07-traitforge), finding [#221](https://github.com/code-423n4/2024-07-traitforge-findings/issues/221)
- Reduced source: quoted directly from the finding (`NukeFund.sol` L38-43, `EntityForging.sol` L146), repo [code-423n4/2024-07-traitforge@279b288](https://github.com/code-423n4/2024-07-traitforge/blob/279b2887e3d38bc219a05d332cbcb0655b2dc644/contracts/NukeFund/NukeFund.sol#L38-L43)

## Taxonomy (AuditVault)

- `genome:` fee-calculation, fee-theft, timestamp-dependence
- `sector:` nft
- `severity:` high

---

*Reference: finding **#37917** [H-03] by **Fitro** in the [Code4rena TraitForge audit (Jul 2024)](https://code4rena.com/reports/2024-07-traitforge) · curated by [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/37917-h-03-incorrect-percentage-calculation-in-nukefund-and-entity.md)*
