# Frankencoin — CHALLENGER_REWARD can be used to drain reserves and free-mint ZCHF

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/access-control/unbounded-parameter · vuln/loss-of-funds/direct-drain

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/20021-h-06-challenger-reward-can-be-used-to-drain-reserves-and-fre.sol](test/20021-h-06-challenger-reward-can-be-used-to-drain-reserves-and-fre.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/20021-h-06-challenger-reward-can-be-used-to-drain-reserves-and-fre.md -->
<!-- date: 2023-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — an attacker opens a 1-unit position with an absurdly high self-reported liquidation price, self-challenges it, and collects a 2%-of-volume "challenger reward" that drains the entire reserve and free-mints the remaining shortfall as ZCHF |
| **Protocol** | [Frankencoin](https://frankencoin.com) — a collateralized, decentralized stablecoin (ZCHF) with an auction-based liquidation mechanism |
| **Vulnerable code** | `MintingHub.end` — `reward = (volume * CHALLENGER_REWARD) / 1000_000`, fed by `Position.notifyChallengeSucceeded`'s `volumeZCHF = _mulD18(price, _size)` with an owner-controlled, **unbounded** `price` |
| **Bug class** | Reward computed from an unbounded, attacker-controlled parameter; loss covered by minting |
| **Finding** | Code4rena — Frankencoin, 2023-04 · #20021 · reporter **Emmanuel** |
| **Report** | [code4rena.com/reports/2023-04-frankencoin](https://code4rena.com/reports/2023-04-frankencoin) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/20021-h-06-challenger-reward-can-be-used-to-drain-reserves-and-fre.md) |
| **Status** | Audit finding — caught in review (not exploited on-chain). Confirmed by the Frankencoin team as *"probably the most important issue revealed during the audit."* Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident. The PoC keeps
the two blamed lines (`reward = (volume * CHALLENGER_REWARD) / 1000_000` and
`volumeZCHF = _mulD18(price, _size)`) verbatim, plus a faithful reduction of
`Frankencoin.notifyLoss`, so the drain-and-free-mint becomes a measurable ZCHF
loss.

---

## TL;DR

1. `Position` records a liquidation `price` that the owner sets — at open time via
   `_liqPrice`, or later via `adjustPrice`. **There is no upper bound.**
2. When a challenge ends, `MintingHub.end` pays the challenger
   `reward = (volume * CHALLENGER_REWARD) / 1000_000`, where
   `volume = _mulD18(price, size)`. The reward therefore scales linearly with the
   attacker-controlled `price`.
3. The attacker opens a 1-unit position with an astronomical price, launches a
   challenge on it **with itself as challenger**, and ends it in the same block
   (challenge period 0).
4. The reward dwarfs any real collateral. Because neither the position nor a bid
   covers it, `Frankencoin.notifyLoss` transfers out the **entire reserve** and
   then **mints the shortfall from nothing**.
5. The attacker walks away with 20,000 ZCHF for a 1-unit position; the reserve is
   empty and ZCHF total supply is inflated by the minted shortfall.

---

## The vulnerable code

The challenger reward, sized by the position's self-reported volume (verbatim,
`MintingHub.end`):

```solidity
uint256 reward = (volume * CHALLENGER_REWARD) / 1000_000; // @> attacker-controlled `volume`
uint256 fundsNeeded = reward + repayment;
if (effectiveBid > fundsNeeded){
    zchf.transfer(owner, effectiveBid - fundsNeeded);
} else if (effectiveBid < fundsNeeded){
    zchf.notifyLoss(fundsNeeded - effectiveBid); // ensure we have enough to pay everything
}
zchf.transfer(challenge.challenger, reward); // pay out the challenger reward
```

`volume` comes straight from the unbounded price (verbatim,
`Position.notifyChallengeSucceeded`):

```solidity
uint256 volumeZCHF = _mulD18(price, _size); // @> price is owner-set with no upper cap
```

And `price` is set with no bound (verbatim, `Position.adjustPrice`):

```solidity
function adjustPrice(uint256 newPrice) public onlyOwner noChallenge {
    ...
    price = newPrice; // @> no maximum
    emitUpdate();
}
```

The loss is covered by minting (verbatim, `Frankencoin.notifyLoss`):

```solidity
function notifyLoss(uint256 _amount) override external minterOnly {
    uint256 reserveLeft = balanceOf(address(reserve));
    if (reserveLeft >= _amount){
        _transfer(address(reserve), msg.sender, _amount);
    } else {
        _transfer(address(reserve), msg.sender, reserveLeft);
        _mint(msg.sender, _amount - reserveLeft); // @> free-mint the shortfall
    }
}
```

---

## Root cause

The challenger reward is a fixed percentage of a *volume* that the position owner
alone determines and can inflate without limit. Because the protocol's design
guarantees the reward will be paid (falling back to `notifyLoss` → reserve drain →
mint), an attacker who is both the position owner and the challenger can convert an
arbitrarily large self-reported price directly into ZCHF at the system's expense.

## Preconditions

- Anyone can open a position and set an arbitrary `_liqPrice` (or raise it later
  with `adjustPrice`) — permissionless.
- `_challengeSeconds` can be 0, so the position can be challenged and ended in one
  block (the finding also notes the position can be challenged before its start
  time).
- A non-empty reserve / working `notifyLoss` mint path (the value at risk).

## Attack walkthrough

From [output.txt](output.txt), with a reserve pre-seeded to 5,000 ZCHF:

1. Attacker owns a position and calls `adjustPrice(1e24)` — an astronomical
   liquidation price with no cap enforced.
2. Attacker launches a challenge on its own position with a 1-unit challenge size
   (challenger == attacker).
3. Attacker calls `end`. `notifyChallengeSucceeded` returns
   `volume = _mulD18(1e24, 1e18) = 1e24`.
4. `reward = 1e24 * 20000 / 1_000_000 = 2e22 = 20,000 ZCHF`. Funds needed (20,000)
   exceed the reserve (5,000), so `notifyLoss` empties the reserve and **mints the
   15,000 shortfall from nothing**.
5. **HARM:** the attacker/challenger receives the full 20,000 ZCHF for a 1-unit
   position; the reserve is drained to zero and ZCHF total supply is inflated by
   the minted shortfall. A control assertion confirms that at a *sane* price the
   reward is a negligible fraction of the reserve.

## Diagrams

```mermaid
flowchart TD
    A[Attacker opens 1-unit position] --> B[adjustPrice = 1e24 - no upper bound]
    B --> C[launchChallenge on own position, size 1e18]
    C --> D[end: notifyChallengeSucceeded]
    D --> E["volume = _mulD18(price, size) = 1e24"]
    E --> F["reward = volume * 2% = 20,000 ZCHF"]
    F --> G{reward > available funds?}
    G -- yes --> H[notifyLoss: drain reserve 5,000 ...]
    H --> I[... then mint 15,000 shortfall from nothing]
    I --> J[transfer 20,000 ZCHF reward to attacker/challenger]
    J --> K[Reserve empty; ZCHF supply inflated; attacker +20,000]
```

```mermaid
sequenceDiagram
    participant A as Attacker (owner + challenger)
    participant P as Position
    participant H as MintingHub
    participant Z as Frankencoin (ZCHF)
    A->>P: adjustPrice(1e24)
    A->>H: launchChallenge(pos, 1e18)
    A->>H: end(id)
    H->>P: notifyChallengeSucceeded(...)
    P-->>H: volume = 1e24
    Note over H: reward = 1e24 * 2% = 20,000 ZCHF
    H->>Z: notifyLoss(20,000 - 0)
    Note over Z: transfer 5,000 reserve + mint 15,000 from nothing
    H->>Z: transfer(attacker, 20,000)
    Note over A,Z: attacker +20,000 ZCHF#59; reserve = 0#59; supply inflated
```

## Remediation

Restrict when challenges can be started so a position can only be challenged when
it was once validly priced, and bound how much the liquidation price can change per
adjustment (e.g., a maximum percentage step). This prevents a freshly-created or
just-repriced position from being self-challenged at an arbitrary price.

## Fix

**Pay the challenger 2% of the bid instead of the self-reported price.** `MintingHub.end` sets `reward` to `(effectiveBid * CHALLENGER_REWARD) / 1000_000`. Storage layout and the external signatures are unchanged. `notifyChallengeSucceeded` still computes `volumeZCHF` as the repayment ceiling and still returns it; `end` does not read that return. This is the change Frankencoin shipped ([commit 37bc6656c4](https://github.com/Frankencoin-ZCHF/Frankencoin/commit/37bc6656c4386b7256e071456f1f968a8404a90c)).

```diff
-    /// @notice Verbatim reduction of Position.notifyChallengeSucceeded. `volumeZCHF`
-    ///         scales linearly with the unbounded `price`, and is returned to the
-    ///         hub where it sizes the challenger reward.
+    /// @notice Reduction of Position.notifyChallengeSucceeded. `volumeZCHF` remains
+    ///         the repayment ceiling and is still returned. end() ignores it and
+    ///         sizes the challenger reward from the bid instead.
```

```diff
-        (address owner, uint256 effectiveBid, uint256 volume, uint256 repayment, uint32 reservePPM) =
+        (address owner, uint256 effectiveBid, , uint256 repayment, uint32 reservePPM) =
             challenge.position.notifyChallengeSucceeded(recipient, challenge.bid, challenge.size);
         if (effectiveBid < challenge.bid) {
             zchf.transfer(challenge.bidder, challenge.bid - effectiveBid);
         }
-        uint256 reward = (volume * CHALLENGER_REWARD) / 1000_000; // @> VULN: reward scales with attacker-set price (MintingHub.sol:L265)
+        uint256 reward = (effectiveBid * CHALLENGER_REWARD) / 1000_000; // 2% of the highest bid, not of the self-reported volume
```

**Why it stops the exploit.** `run` ends a challenge whose recorded bid is 0. The reward is 2% of that bid, so it is 0. `fundsNeeded` is 0, and `notifyLoss` is not called. `run` then requires the attacker balance to equal 20,000 ZCHF and reverts with `reward not received`. The attacker balance stays 0, the reserve stays 5,000 ZCHF, and total supply stays 5,000 ZCHF.

**Provenance.** Frankencoin's note on H-06 ([audits/V1/code4rena-audit.md](https://github.com/Frankencoin-ZCHF/Frankencoin/blob/main/audits/V1/code4rena-audit.md)) says the reward was made to depend on the highest bid. Commit 37bc6656c4 is that edit, and it also drops `volume` from the return of `notifyChallengeSucceeded`. This reduction still returns `volume`, because the hub unpacks that slot; `end` ignores it. The Remediation section above restates the warden recommendation (restrict when a challenge can start, and cap each price step). That recommendation is not the change that shipped, and this patch does not add those checks. The reduced hub has no `bid` function, so this attack's bid stays 0.

**Verified with Foundry.** The patched copy is [patch/src/test/20021-h-06-challenger-reward-can-be-used-to-drain-reserves-and-fre.sol](patch/src/test/20021-h-06-challenger-reward-can-be-used-to-drain-reserves-and-fre.sol). [test/20021-h-06-challenger-reward-can-be-used-to-drain-reserves-and-fre_patch.sol](test/20021-h-06-challenger-reward-can-be-used-to-drain-reserves-and-fre_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_challengerReward_drainsReserve_and_freeMints` (control, original code) | PASS: attacker balance 20,000 ZCHF, reserve 0, supply 20,000 ZCHF |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `reward not received`; attacker 0, reserve 5,000 ZCHF, supply 5,000 ZCHF |
| `test_patched_zeroBidChallengeLeavesReserve` (functionality) | PASS: owner sets the price to 2e18, the challenge closes, the challenger is paid 0, reserve stays 5,000 ZCHF |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. **Go to the fix** marks `reward = (effectiveBid * CHALLENGER_REWARD) / 1000_000` in `MintingHub.end`.

## How to reproduce

```bash
cd ~/RustroverProjects/audits/evm-hack-registry/20021-h-06-challenger-reward-can-be-used-to-drain-reserves-and-fre_exp
forge test -vvv
# Fully local — no fork, no RPC, no anvil_state required.
# Expected: both tests PASS:
#   test_challengerReward_drainsReserve_and_freeMints (attack: +20,000 ZCHF, reserve drained, supply inflated)
#   test_saneReward_isBounded                         (control: sane price -> negligible reward)
```

PoC source: [test/20021-h-06-challenger-reward-can-be-used-to-drain-reserves-and-fre.sol](test/20021-h-06-challenger-reward-can-be-used-to-drain-reserves-and-fre.sol)
— the verbatim reward / volume / notifyLoss lines plus the self-challenge attack
and a control test.

> Note: the reserve size (5,000), inflated price (1e24) and 1-unit challenge size
> are reduced-model parameters chosen for clean arithmetic (real Frankencoin's
> reward magnitude depends on live reserve/equity state, out of scope). The
> `reward = (volume * CHALLENGER_REWARD) / 1000_000` and
> `volumeZCHF = _mulD18(price, _size)` lines and the reserve-drain-then-mint
> `notifyLoss` behavior are faithful; the exact +20,000 magnitude validates the
> model.

---

*Reference: finding **#20021** by **Emmanuel** in the [Code4rena Frankencoin audit (Apr 2023)](https://code4rena.com/reports/2023-04-frankencoin) · curated by [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/20021-h-06-challenger-reward-can-be-used-to-drain-reserves-and-fre.md)*
