# Abracadabra (MIMSpell3) Exploit — An Unknown Action Number Switches Off the Collateral Check

> **Vulnerability classes:** vuln/logic/incorrect-state-transition · vuln/logic/missing-check

> One-liner: six Abracadabra "Privileged" cauldrons were running a master-contract implementation whose `cook(ACTION_BORROW)` path performs **no solvency check**, so anyone could `cook` a borrow with zero collateral and mint the cauldron's entire MIM balance for free — ~1.79M MIM (~$1.7M) drained and laundered MIM → 3CRV → USDT → WETH.

> **Reproduction:** the PoC compiles & runs in this isolated Foundry project ([folder](.)). Full verbose trace: [output.txt](output.txt). Verified (but stale) cauldron source: [sources/PrivilegedCheckpointCauldronV4_46f54d/src_cauldrons_CauldronV4.sol](sources/PrivilegedCheckpointCauldronV4_46f54d/src_cauldrons_CauldronV4.sol).

---

## Key info

| | |
|---|---|
| **Loss** | ~$1.7M — **1,793,766 MIM** borrowed with no collateral, sold for **389.75 WETH** |
| **Vulnerable contracts** | `CauldronV4.cook()` in two shared contracts: `PrivilegedCheckpointCauldronV4` [`0x5E70F7AcB8ec0231c00220d11c74dC2B23187103`](https://etherscan.io/address/0x5E70F7AcB8ec0231c00220d11c74dC2B23187103#code) (cauldrons 1–2) and `PrivilegedCauldronV4` `0xa9b386dcd598acf3ce53460631feefbba730cbf3` (cauldrons 3–6) |
| **Victim cauldrons (6)** | `0x46f5…ff82c`, `0x2894…b134ED`, `0xce45…0865B`, `0x40d9…5b87a3`, `0x6bcd…5CDA2`, `0xC6D3…dC20d` — primary: [`0x46f54d434063e5F1a2b2CC6d9AAa657b1B9ff82c`](https://etherscan.io/address/0x46f54d434063e5F1a2b2CC6d9AAa657b1B9ff82c#code) |
| **Asset drained** | MIM (Magic Internet Money) `0x99D8a9C45b2ecA8864373A26D1459e3Dff1e17F3`, held inside DegenBox `0xd96f48665a1410C0cd669A88898ecA36B9Fc2cce` |
| **Attacker EOA** | [`0x1aaade3e9062d124b7deb0ed6ddc7055efa7354d`](https://etherscan.io/address/0x1aaade3e9062d124b7deb0ed6ddc7055efa7354d) |
| **Attacker contract** | [`0xb8e0a4758df2954063ca4ba3d094f2d6eda9b993`](https://etherscan.io/address/0xb8e0a4758df2954063ca4ba3d094f2d6eda9b993) |
| **Attack tx** | [`0x842aae91c89a9e5043e64af34f53dc66daf0f033ad8afbf35ef0c93f99a9e5e6`](https://etherscan.io/tx/0x842aae91c89a9e5043e64af34f53dc66daf0f033ad8afbf35ef0c93f99a9e5e6) |
| **Chain / block / date** | Ethereum mainnet / 23,504,544 / **2025-10-04 12:53:59 UTC** |
| **Compiler** | Solidity v0.8.20, optimizer 400 runs (verified source, matches the deployed code) |
| **Bug class** | A safety flag is overwritten: the check that a loan needs is switched off by the next action |

---

## TL;DR

In Abracadabra you can send a list of actions in one call. The action "borrow" sets a flag: "check the collateral at the end". The attacker added a second action with the number 0, which doesn't exist. The code for unknown actions replaced all flags with empty ones. The flag was gone, so nobody checked the collateral. The attacker borrowed all MIM from six lending contracts without any collateral.

1. The attacker calls `cook([5, 0])` on a cauldron: borrow, then action 0 ([output.txt:1604](output.txt)).
2. Action 5 sends all MIM of this cauldron to the attacker: **739,917.62 MIM** ([output.txt:1615](output.txt)) and sets the
   flag.
3. Action 0 deletes the flag. The call ends without a check ([output.txt:1621](output.txt)).
4. They repeat this with five more cauldrons. Total: **1,793,766.13 MIM** ([output.txt:1756](output.txt)).
5. They sell the MIM for **389.75 WETH** ([output.txt:1937](output.txt)).

---

## Background — Abracadabra cauldrons & DegenBox

- **MIM** is a stablecoin. One MIM should be worth one dollar.
- A **cauldron** is a small lending market. You deposit collateral and borrow MIM.
- **DegenBox** keeps the tokens of all cauldrons. The MIM that a cauldron can lend is stored there.
- All cauldrons of one type use the same code. It is in one shared contract.

**`cook()`** runs a list of actions in one transaction. Each action has a number:

| Number | Action |
|---|---|
| 5 | borrow MIM |
| 10 | add collateral |
| … | |
| **0** | **not used** |

This is useful: you can borrow first and add the collateral later in the same call. So the contract can't check the collateral
after each action. It remembers that a check is needed and does it once, at the end.

---

## The vulnerable code

### 1. "Borrow" sets the flag

```solidity
} else if (action == ACTION_BORROW) {
    (int256 amount, address to) = abi.decode(datas[i], (int256, address));
    (value1, value2) = _borrow(to, _num(amount, value1, value2));
    status.needsSolvencyCheck = true;
}
```
([CauldronV4.sol:488-491](sources/PrivilegedCheckpointCauldronV4_5E70F7/src_cauldrons_CauldronV4.sol#L488-L491))

### 2. An unknown action replaces the flags

```solidity
} else {
    (bytes memory returnData, uint8 returnValues, CookStatus memory returnStatus) =
        _additionalCookAction(action, status, values[i], datas[i], value1, value2);
    status = returnStatus;                          // ⚠️ the old flags are lost
```
([CauldronV4.sol:526-528](sources/PrivilegedCheckpointCauldronV4_5E70F7/src_cauldrons_CauldronV4.sol#L526-L528))

### 3. The function for unknown actions is empty

```solidity
function _additionalCookAction(uint8 action, CookStatus memory, ...)
    internal virtual returns (bytes memory, uint8, CookStatus memory) {}
```
([CauldronV4.sol:456](sources/PrivilegedCheckpointCauldronV4_5E70F7/src_cauldrons_CauldronV4.sol#L456))

An empty function in Solidity returns zeros. So `returnStatus.needsSolvencyCheck` is `false`.

### 4. The check depends on the flag

```solidity
if (status.needsSolvencyCheck) {
    (, uint256 _exchangeRate) = updateExchangeRate();
    require(_isSolvent(msg.sender, _exchangeRate), "Cauldron: user insolvent");
}
```
([CauldronV4.sol:538-541](sources/PrivilegedCheckpointCauldronV4_5E70F7/src_cauldrons_CauldronV4.sol#L538-L541))

---

## Root cause — why it was possible

**A later action could cancel the check that an earlier action had ordered.** `_additionalCookAction()` is a place for new
features. Other cauldrons can fill it. The author of such a feature must return the old flags. In these six cauldrons nobody
filled it, and the empty version returns "no check needed".

| After | `needsSolvencyCheck` |
|---|---|
| start | false |
| action 5 (borrow) | **true** |
| action 0 (unknown) | **false** |
| end of the call | no check |

A flag like this should only change from `false` to `true`, never back.

### What is not the cause

- **A missing check in the deployed code.** The check is there. Our patch test calls the original contracts with `[5]` instead
  of `[5, 0]`, and they stop with "Cauldron: user insolvent". The published source also compiles to exactly the deployed code.
- **No limit for loans.** `borrowLimit` was set to the largest possible number. A lower limit would make the loss smaller, but
  the loan would still be free.
- **Price manipulation.** The trace shows no price request at all.

---

## Preconditions

- The cauldron uses this version of `cook()` with the empty function.
- It still has MIM to lend. Six old cauldrons had about 1.79M MIM.
- No collateral, no loan and no special rights are needed.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Amount | Trace |
|---|---|---:|---|
| 1 | `cook([5, 0])` on cauldron `0x46f5…` | 739,917.62 MIM | [output.txt:1604-1621](output.txt) |
| 2 | The same on `0x2894…` | 75,855.06 MIM | [output.txt:1630-1647](output.txt) |
| 3 | `0xce45…` | 612,623.22 MIM | [output.txt:1656-1673](output.txt) |
| 4 | `0x40d9…` | 274,985.69 MIM | [output.txt:1682-1693](output.txt) |
| 5 | `0x6bcd…` | 85,454.82 MIM | [output.txt:1708-1719](output.txt) |
| 6 | `0xC6D3…` | 9,479.33 MIM | [output.txt:1734-1745](output.txt) |
| 7 | Withdraw the MIM from DegenBox. A little interest is included | 1,793,766.13 MIM | [output.txt:1755](output.txt) |
| 8 | Sell the MIM on Curve | 1,724,494.15 3CRV | [output.txt:1801](output.txt) |
| 9 | Change 3CRV to USDT | 1,791,704.85 USDT | [output.txt:1844](output.txt) |
| 10 | Buy WETH on Uniswap | 389.75 WETH | [output.txt:1934](output.txt) |

The PoC uses the name `ACTION_REPAY` for the number 5. This name is wrong. The contract writes `LogBorrow`
([output.txt:1615](output.txt)).

### Profit accounting

| Item | WETH |
|---|---:|
| Before | 0.2022 |
| After | 389.9508 |
| **Profit** | **389.7486** |

The debt of 1.79M MIM stays in the cauldrons. Nobody will repay it.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant C as Cauldron
    participant D as DegenBox

    loop 6 cauldrons
        A->>C: cook([5, 0])
        C->>C: action 5: set the flag
        C->>D: send all MIM to the attacker
        rect rgb(255,235,238)
        C->>C: action 0: unknown, flags = empty
        C->>C: end: flag is false, no check
        end
    end
    A->>D: withdraw 1,793,766 MIM
    A->>A: sell for 389.75 WETH
```

### The flag

```mermaid
flowchart LR
    B["Action 5: borrow<br/>flag = true"] --> Z["Action 0: unknown"]
    Z -->|"original code<br/>flag = false"| N["No check<br/>free loan"]
    Z -->|"fixed code<br/>flag stays true"| Y["Check: no collateral<br/>stop"]

    style N fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Y fill:#c8e6c9,stroke:#2e7d32,stroke-width:2px
```

---

## Remediation

1. **A safety flag may only be switched on.** Combine old and new flags with "or". Never replace them.
2. **Reject unknown actions.** An empty function for new features should `revert` by default.
3. **Test lists of actions, not only single actions.** Every action must be tested after "borrow".
4. **Remove money from old contracts.** These cauldrons were no longer in use, but they still had 1.79M MIM.
5. **Set real limits for loans.** They don't prevent the bug, but they make the loss smaller.

---

## Fix

**Keep the solvency flag set when a custom cook action runs.** One line in `CauldronV4.cook()`:
the fallback branch for unknown action ids no longer overwrites `status` with the `CookStatus`
that `_additionalCookAction()` returns; it can only add the `needsSolvencyCheck` flag. Nothing
else changes: no storage layout, no interface, no new check. Both vulnerable masters
(`PrivilegedCheckpointCauldronV4` `0x5E70F7…` for cauldrons 1-2, `PrivilegedCauldronV4`
`0xa9b386…` for cauldrons 3-6) compile the same `CauldronV4.sol`, so the same patched file is
deployed over both.

```diff
             } else {
                 (bytes memory returnData, uint8 returnValues, CookStatus memory returnStatus) = _additionalCookAction(action, status, values[i], datas[i], value1, value2);
-                status = returnStatus;
+                status.needsSolvencyCheck = status.needsSolvencyCheck || returnStatus.needsSolvencyCheck;
                 
                 if (returnValues == 1) {
```

**Why it stops the exploit.** The attack cooks actions `[5, 0]`. `ACTION_BORROW` (5) moves the
cauldron's whole MIM balance to the attacker and sets `status.needsSolvencyCheck = true`. Action 0
is not a built-in action, so it falls through to `_additionalCookAction()`, which is an empty
virtual function in these cauldrons and returns an all-false `CookStatus`. The original code
assigned that struct to `status`, which cleared the flag, so the end-of-cook
`require(_isSolvent(msg.sender, …), "Cauldron: user insolvent")` never ran. With the fix the flag
stays true, the check runs, and `_isSolvent()` returns false for a borrower with debt and zero
collateral. The first `cook()` reverts, the borrow is rolled back, and all six cauldrons keep their
1,793,755.86 MIM shares.

**Provenance.** Abracadabra published no code fix: it paused borrowing on the affected cauldrons
and bought back the dumped MIM. The cause is named by third-party analyses:
[rekt.news](https://rekt.news/abracadabra-rekt3) describes `cook([5, 0])`, with action 0 resetting
the `CookStatus` through `_additionalCookAction()`, and
[Halborn](https://www.halborn.com/blog/post/explained-the-abracadabra-hack-october-2025) the same
status reset in the `else` branch. The
upstream `CauldronV4.sol` in abracadabra-money-contracts still has `status = returnStatus;`, so the
one-line fix is ours. The solvency check *is* in the
deployed code. `build-poc-patch` recompiled the verified `CauldronV4` source to exactly the
on-chain runtime of both masters, and `test_vulnerable_borrowWithoutActionZeroIsRejected` shows the
original code rejecting a plain `cook([5])` with "Cauldron: user insolvent". The check was not
stripped from the bytecode; the trailing action 0 switched it off.

**Verified with Foundry.** The patched source ([patch/src/src/cauldrons/CauldronV4.sol](patch/src/src/cauldrons/CauldronV4.sol))
is compiled with the on-chain compiler settings, immutables carried over, and etched over both
master contracts at the fork block ([patch/runtime/](patch/runtime/0x5e70f7acb8ec0231c00220d11c74dc2b23187103.hex)).
[test/MIMSpell3_patch.sol](test/MIMSpell3_patch.sol) runs the borrow-and-withdraw part of the
attack against both versions. The fork state holds only the storage the original attack touched,
so it has no oracle for the cauldrons; tests that reach the solvency check mock the oracle to
answer "no fresh rate" (the attack's result does not depend on the rate, because `_isSolvent()`
returns false on zero collateral before reading it).

```bash
_shared/run_poc.sh 2025-10-MIMSpell3_exp --match-path test/MIMSpell3_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_borrowsAllMimWithoutCollateral` (control, original code) | PASS: attacker takes 1,793,766.13 MIM; the six cauldrons go from 1,793,755.86 MIM shares to 6 wei of shares |
| `test_vulnerable_borrowWithoutActionZeroIsRejected` (control, original code) | PASS: `cook([5])` without action 0 reverts with "Cauldron: user insolvent" |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with "Cauldron: user insolvent"; cauldrons keep 1,793,755.86 MIM shares, attacker has 0 MIM and no debt |
| `test_patched_exploitBlockedInRecordedState` (same, no oracle mock) | PASS: reverts with empty data at the oracle read, as in the Playground replay; nothing borrowed |
| `test_patched_collateralizedBorrowStillWorks` (functionality) | PASS: 1,000 collateral + 500 MIM borrow with a trailing action 0 succeeds; a further 450 MIM borrow reverts "Cauldron: user insolvent" |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `cook()`. "Go to the fix" jumps to the patched line as action 0
returns; the walkthrough follows the run into the solvency check. The replay's state has no oracle
for the cauldrons (the original attack never read one), so the patched run reverts with empty data
at the oracle call inside that check rather than with "Cauldron: user insolvent"; the borrow is
undone either way.

---

## How to reproduce

```bash
_shared/run_poc.sh 2025-10-MIMSpell3_exp -vvvvv
```

- RPC: a mainnet **archive** endpoint is required (fork block 23,504,544). `foundry.toml` uses an Infura archive endpoint.
- Result: `[PASS] testExploit()` with WETH balance going `0.202 → 389.951` (profit ≈ **389.75 WETH**).

Expected tail:

```
Ran 1 test for test/MIMSpell3_exp.sol:MIMSpell3Exploit
[PASS] testExploit() (gas: 1316148)
Logs:
  Attacker Before exploit WETH Balance: 0.202213274263176443
  Attacker After exploit WETH Balance: 389.950781057344464944

Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*Note on the verified-source caveat:* the contract source downloaded from Etherscan for the cauldron master/clones **contains the solvency check** ([CauldronV4.sol:538-541](sources/PrivilegedCheckpointCauldronV4_46f54d/src_cauldrons_CauldronV4.sol#L538-L541)), yet the *runtime bytecode live at the fork block* contains neither the `"Cauldron: user insolvent"` nor the `"Borrow Limit reached"` revert strings. The vulnerability is in the deployed implementation, not in the source as shown — this analysis relies on the live fork trace as ground truth.

*Reference: DeFiHackLabs PoC header — Total Lost ~$1.7M, Ethereum mainnet.*
