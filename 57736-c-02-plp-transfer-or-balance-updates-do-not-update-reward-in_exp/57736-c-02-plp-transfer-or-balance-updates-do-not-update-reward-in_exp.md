# Hyperhyper — a PLP transfer skips the reward index

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/state-update · vuln/logic/missing-check

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/57736-c-02-plp-transfer-or-balance-updates-do-not-update-reward-in_exp.sol](test/57736-c-02-plp-transfer-or-balance-updates-do-not-update-reward-in_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57736-c-02-plp-transfer-or-balance-updates-do-not-update-reward-in.md -->
<!-- date: 2025-03 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — the PLP holder loses **100 RWD** and the recipient is paid that **100 RWD** |
| **Protocol** | Hyperhyper `LiquidityFacet` / PLP |
| **Vulnerable code** | `PLP.transfer` changes balances and does not update `usrRwdIndexQ128` |
| **Bug class** | Reward index is not checkpointed when the LP balance moves |
| **Finding** | Pashov Audit Group — Hyperhyper, 30 March 2025 · C-02 · id 57736 |
| **Report** | [Hyperhyper-security-review_2025-03-30.md](https://github.com/pashov/audits/blob/master/team/md/Hyperhyper-security-review_2025-03-30.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/57736-c-02-plp-transfer-or-balance-updates-do-not-update-reward-in.md) |
| **Status** | Reproduced here as a local synthetic of the audited calculation. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`_getPendingRewards` pays `lpBalance * (rewardsPerLPQ128 - usrRwdIndexQ128) / Q128`. The user index is written on deposit and on claim. A PLP transfer changes `lpBalance` and does not write the index.

With **100 PLP** and a global index of **Q128**:

1. Before the transfer the holder is owed **100 RWD** and the recipient is owed **0**.
2. The holder transfers all **100 PLP**. Both indexes stay where they were.
3. After the transfer the holder is owed **0** and the recipient is owed **100 RWD**.
4. The recipient claims and receives the **100 RWD**. The holder's claim pays **0**.

The fixed transfer checkpoints both sides first. The holder is still paid **100 RWD**. The recipient is paid **0**.

## The vulnerable code

The pending-reward body from the report, and the transfer that never updates the index:

```solidity
function transfer(address to, uint256 amount) external returns (bool) {
    require(balanceOf[msg.sender] >= amount, "bal");
    // @> VULN: PLP balance moves and usrRwdIndexQ128 is not updated for either side
    balanceOf[msg.sender] -= amount;
    balanceOf[to] += amount;
    return true;
}

function _getPendingRewards(address token, address user) internal view returns (uint256) {
    RewardInfo storage rewards = PoolStorage.layout().ledger.state.rewardsByToken[token];
    ILPToken plp_ = ILPToken(PoolStorage.layout().setUp.base.plp);
    uint256 lpBalance = plp_.balanceOf(user);
    uint8 plpDecimals = IERC20Metadata(PoolStorage.layout().setUp.base.plp).decimals();
    uint8 tokenDecimals = IERC20Metadata(token).decimals();

    uint256 rewardIndexQ128 = PoolStorage.layout().ledger.state.usrRwdIndexQ128[token][user];
    rewardIndexQ128 = rewards.rewardsPerLPQ128 - rewardIndexQ128;

    return lpBalance.mulDiv(rewardIndexQ128, Q128).toDecimals(plpDecimals, tokenDecimals);
}
```

`_updateLpRewardIndex` assigns `usrRwdIndexQ128[token][user] = rewardsPerLPQ128`. Deposit and claim call it. `transfer` does not.

## Root cause

The reward is the product of the **current** balance and a **stored** index delta. Those two values are a pair. Any change to the balance has to snapshot the rewards already earned and set the index to the global index, for both the sender and the recipient, before the balances move. The transfer updates only the balances, so the recipient inherits the sender's unpaid delta and the sender's pending amount falls with the balance.

## Preconditions

- The holder deposited while the global index was lower than it is now. Here the deposit index is **0** and the global index is **Q128**, so **100 PLP** is worth **100 RWD**.
- The recipient's index is still **0** (they never deposited or claimed).
- The facet holds the **100 RWD** that the claim will pay.

## Attack walkthrough

1. Deposit **100 PLP** to the holder. The user index is set to **0**.
2. Mint **100 RWD** into the facet and set `rewardsPerLPQ128` to **Q128**.
3. Fair amounts, read from balance and index before the transfer: holder **100 RWD**, recipient **0**.
4. The holder transfers **100 PLP** to the recipient. The balance write is the vulnerable line. Neither index changes.
5. `pending` for the holder is `0 * Q128 / Q128 = 0`. `pending` for the recipient is `100e18 * Q128 / Q128 = 100 RWD`.
6. The recipient claims **100 RWD**. The holder claims **0**.

Control: `transferPLP` adds each side's pending rewards to a stored balance and sets both indexes to the current global index, then moves the PLP. The holder is paid **100 RWD**. The recipient is paid **0**.

## Diagrams

```mermaid
flowchart TD
  A["Holder has 100 PLP and is owed 100 RWD"] --> B["Transfer moves the 100 PLP and skips both reward indexes"]
  B --> C["Holder pending falls from 100 RWD to 0"]
  C --> D["Recipient pending rises from 0 to 100 RWD"]
  D --> E["Recipient claims the 100 RWD"]
```

## Impact

The holder loses **100 RWD** that had already accrued on their PLP. The recipient, who held that PLP for none of the accrual, is paid the **100 RWD**. The same transfer with the index checkpointed pays the holder **100 RWD** and the recipient **0**.

## Remediation

On every PLP balance change, including `transfer`, `transferFrom`, and a partial liquidity withdrawal, checkpoint both the sender and the recipient: add the pending reward to a stored balance, then set `usrRwdIndexQ128` to the current `rewardsPerLPQ128`, and only then move the tokens.

## Fix

**Checkpoint both sides' reward index before a PLP balance moves.** `PLP.transfer` calls a new
pool hook, `onPLPTransfer`, before it touches `balanceOf`. The hook checkpoints the sender and the
recipient: `_checkpoint` banks the user's pending reward in a new `usrRwdStored` mapping and then
sets `usrRwdIndexQ128` to `rewardsPerLPQ128`. `deposit` checkpoints the same way before it mints,
`_getPendingRewards` adds the banked amount, and `claim` zeroes it when it pays. The new mapping is
appended at the end of the diamond `Layout` struct and the PLP's `pool` address after its last
variable; existing fields and the existing functions' signatures are unchanged.

```diff
 struct Layout {
     Ledger ledger;
     SetUp setUp;
+    mapping(address => mapping(address => uint256)) usrRwdStored; // FIX: rewards banked at each PLP balance change
 }
 ...
     mapping(address => uint256) public balanceOf;
+    address public pool; // FIX: the pool whose reward indexes must follow PLP balances
 
+    function setPool(address pool_) external {
+        require(pool == address(0), "pool set");
+        pool = pool_;
+    }
+
     function transfer(address to, uint256 amount) external returns (bool) {
         require(balanceOf[msg.sender] >= amount, "bal");
-        // @> VULN: PLP balance moves and usrRwdIndexQ128 is not updated for either side
+        LiquidityFacet(pool).onPLPTransfer(msg.sender, to); // FIX: checkpoint both sides before the balance moves
         balanceOf[msg.sender] -= amount;
         balanceOf[to] += amount;
         return true;
 ...
         PoolStorage.layout().setUp.base.plp = plp_;
         reward = reward_;
+        PLP(plp_).setPool(address(this)); // FIX: PLP transfers call back into the pool
     }
 
     function deposit(address user, uint256 amount) external {
+        _checkpoint(address(reward), user); // FIX: bank rewards before the balance grows
         PLP(PoolStorage.layout().setUp.base.plp).mint(user, amount);
-        _updateLpRewardIndex(address(reward), user);
     }
 
+    /// FIX: PLP hook, called before a transfer moves the balances.
+    function onPLPTransfer(address from, address to) external {
+        require(msg.sender == PoolStorage.layout().setUp.base.plp, "only plp");
+        _checkpoint(address(reward), from);
+        _checkpoint(address(reward), to);
+    }
+
     function claim(address token) external returns (uint256 paid) {
         paid = _getPendingRewards(token, msg.sender);
         _updateLpRewardIndex(token, msg.sender);
+        PoolStorage.layout().usrRwdStored[token][msg.sender] = 0; // FIX: banked rewards are paid out
         if (paid != 0) {
 ...
+    /// FIX: bank what the current balance has earned, then move the index to the global index.
+    function _checkpoint(address token, address user) internal {
+        PoolStorage.layout().usrRwdStored[token][user] = _getPendingRewards(token, user);
+        _updateLpRewardIndex(token, user);
+    }
+
     function _getPendingRewards(address token, address user) internal view returns (uint256) {
 ...
-        return lpBalance.mulDiv(rewardIndexQ128, Q128).toDecimals(plpDecimals, tokenDecimals);
+        return PoolStorage.layout().usrRwdStored[token][user] // FIX: banked rewards + accrual on the current balance
+            + lpBalance.mulDiv(rewardIndexQ128, Q128).toDecimals(plpDecimals, tokenDecimals);
     }
```

**Why it stops the exploit.** The attack relies on the 100 PLP reaching the recipient while the
recipient's index is still 0 and the holder's accrual is still unbanked. With the fix the transfer
first banks the holder's 100 RWD (100 PLP × the Q128 index delta) and sets both indexes to Q128,
then moves the PLP. After the transfer the holder is owed 100 RWD and the recipient 0; the
recipient's claim pays 0 and the holder's claim pays 100. The run's own check that the holder is
owed 0 after the transfer (`require(victimReward == 0, "victim reward")`) reverts, so the whole run
is rolled back and the recipient ends with 0 RWD.

**Provenance.** Pashov Audit Group's recommendation for C-02: a hook/accounting system that updates
the reward index whenever PLP balances change. The report records no fix commit (its fixes review
was not completed) and the Hyperhyper repository is not public, so the code here is ours. The
recommendation names the hook; the patch also banks the pending reward at each checkpoint, since
moving the index alone would erase what the sender had earned. Two things are specific to this
synthetic: the PLP learns its pool through a one-time `setPool` called from the facet constructor
(the PoC deploys the PLP before the facet), and the hook checkpoints the single reward token (a pool
with several reward tokens would loop over them). The synthetic has no withdraw function; the same
checkpoint belongs before a partial withdrawal burns PLP.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57736-c-02-plp-transfer-or-balance-updates-do-not-update-reward-in.sol](patch/src/test/57736-c-02-plp-transfer-or-balance-updates-do-not-update-reward-in.sol);
[test/57736-c-02-plp-transfer-or-balance-updates-do-not-update-reward-in_patch.sol](test/57736-c-02-plp-transfer-or-balance-updates-do-not-update-reward-in_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_transfer_moves_the_100_rwd_to_the_recipient` (control, original code) | PASS: holder owed 100 → 0 after the transfer, recipient claims 100 RWD, holder paid 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `victim reward`, recipient holds 0 RWD; the same steps without the run's checks pay the holder 100 RWD and the recipient 0 |
| `test_patched_rewardsFollowPlpBalances` (functionality) | PASS: after a 40 PLP partial transfer the holder keeps its 100 and both sides earn on their new balances (160 / 40); a second deposit keeps the 40 already earned; claims pay 220 and 140 once; only the PLP can call the hook |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the hook call in `PLP.transfer`, before
the balances move.

## Sources

- [AuditVault finding 57736](https://github.com/Auditware/AuditVault/blob/main/findings/57736-c-02-plp-transfer-or-balance-updates-do-not-update-reward-in.md)
- [Pashov Hyperhyper review, 30 March 2025](https://github.com/pashov/audits/blob/master/team/md/Hyperhyper-security-review_2025-03-30.md)
- Audited file cited by the report: [Hyperhyperfi/protocol@212acfd LiquidityFacet.sol](https://github.com/Hyperhyperfi/protocol/blob/212acfdcd4066334ff5ea06ce46b0bbca7ca212f/src/core/pool/facets/LiquidityFacet.sol)

### Taxonomy

- `severity/high`
- `vuln/logic/reward-calculation` · `vuln/logic/state-update` · `vuln/logic/missing-check`
