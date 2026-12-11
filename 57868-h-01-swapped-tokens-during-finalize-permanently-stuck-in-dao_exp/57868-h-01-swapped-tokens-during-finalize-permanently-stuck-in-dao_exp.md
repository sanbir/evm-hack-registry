# DaosLive — sniped tokens are paid to the contract and cannot be withdrawn

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/missing-check

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/57868-h-01-swapped-tokens-during-finalize-permanently-stuck-in-dao_exp.sol](test/57868-h-01-swapped-tokens-during-finalize-permanently-stuck-in-dao_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57868-h-01-swapped-tokens-during-finalize-permanently-stuck-in-dao.md -->
<!-- date: 2025-06 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — **1000** ether of sniped tokens sit on `DaosLive` with no withdraw |
| **Protocol** | DaosLive `finalize` |
| **Vulnerable code** | `recipient: address(this)` and no sweep |
| **Bug class** | Tokens are received by a contract that cannot send them on |
| **Finding** | Shieldify — DaosLive · H-01 · id 57868 |
| **Report** | [DaosLive-Security-Review.md](https://github.com/shieldify-security/audits-portfolio-md/blob/main/DaosLive-Security-Review.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/57868-h-01-swapped-tokens-during-finalize-permanently-stuck-in-dao.md) |
| **Status** | Reproduced here as a local synthetic of the audited recipient |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`finalize` calls `exactInputSingle` with `recipient: address(this)`. The router mints **1000** ether of tokens to `DaosLive`. The contract has no sweep, no withdraw, and no forward. A call to `sweep(address)` hits no function and returns false. The balance stays **1000** ether. The treasury balance stays **0**.

The fixed call sets `recipient` to the treasury. The treasury then holds **1000** ether and `DaosLive` holds **0**.

## The vulnerable code

```solidity
address recipient = toTreasury ? address(treasury) : address(this);
// @> VULN: recipient is address(this). Nothing in this contract can withdraw the tokens.
amountOut = router.exactInputSingle(
    ExactInputSingleParams({
        tokenIn: address(0),
        tokenOut: address(token),
        fee: 3000,
        recipient: recipient,
        amountIn: snipeAmount,
        amountOutMinimum: 0,
        sqrtPriceLimitX96: 0,
        deadline: block.timestamp
    })
);
```

`toTreasury` is false on the vulnerable contract, so `recipient` is `address(this)`. The audited source is `DaosLive.sol` line 314 at commit `9a1856db`, where the field is the literal `address(this)`.

## Root cause

The swap succeeds and the tokens have an owner. That owner is the launch contract, and the launch contract has no function that can move an ERC-20 balance.

## Preconditions

- `snipeAmount` is **1000** ether.
- The router mints `amountIn` tokens to `params.recipient` when the deadline is the current block.

## Attack walkthrough

1. `finalize` sets the recipient to itself and calls the router.
2. The router mints **1000** ether of tokens to `DaosLive`.
3. `sweep(address)` is called. There is no such function. The call returns false.
4. `DaosLive` still holds **1000** ether. The treasury holds **0**.

Control: `recipient` is the treasury. `finalize` returns **1000** ether, the treasury balance is **1000** ether, and the contract balance is **0**.

## Diagrams

```mermaid
flowchart TD
  A["finalize calls exactInputSingle"] --> B["recipient is address of DaosLive"]
  B --> C["The router mints 1000 tokens to DaosLive"]
  C --> D["A sweep call hits no function"]
  D --> E["The 1000 tokens stay on the contract and the treasury holds 0"]
```

## Impact

**1000** ether of the sniped token are stuck on `DaosLive`. Nothing in the contract can send them to the DAO. Sending them straight to the treasury leaves **0** on the contract and **1000** ether on the treasury.

## Remediation

Pass the DAO treasury as `recipient`, or add an authorized sweep that forwards any ERC-20 balance off `DaosLive`.

## Fix

**Send the sniped tokens to the DAO treasury instead of DaosLive.** In `finalize()` the swap
`recipient` is now always `address(treasury)`. That is the only change: the `toTreasury` variable
stays (unused) so the storage layout is unchanged, and the interface is the same.

```diff
     function finalize() external returns (uint256 amountOut) {
-        address recipient = toTreasury ? address(treasury) : address(this);
-        // @> VULN: recipient is address(this). Nothing in this contract can withdraw the tokens.
+        address recipient = address(treasury);
+        // FIX: the swapped tokens always go to the DAO treasury, never to this contract.
         amountOut = router.exactInputSingle(
             ExactInputSingleParams({
                 tokenIn: address(0),
```

**Why it stops the exploit.** The harm is the router paying the 1000 ether of sniped tokens to
`DaosLive`, which has no function that can move an ERC-20 balance. With the fix the router mints
them to the treasury. The run's check that they sit on `DaosLive` (`require(stuck == N)`) reverts
with `N tokens sit on DaosLive` and the run is rolled back. Calling `finalize` again on the patched
contract returns 1000 ether, leaves 0 on `DaosLive` and 1000 ether on the treasury.

**Provenance.** Shieldify's H-01 recommends either an authorized sweep or making the swap
recipient a retrievable address. The team marked the finding Fixed at commit `f65c39d8` of
`ED3N-Ventures/daoslive-sc`, but that repository is not public, so the shipped change could not be
checked. The patch applies the second recommendation, with the treasury as the recipient, the
same call the PoC's own control makes with `toTreasury` set.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57868-h-01-swapped-tokens-during-finalize-permanently-stuck-in-dao.sol](patch/src/test/57868-h-01-swapped-tokens-during-finalize-permanently-stuck-in-dao.sol);
[test/57868-h-01-swapped-tokens-during-finalize-permanently-stuck-in-dao_patch.sol](test/57868-h-01-swapped-tokens-during-finalize-permanently-stuck-in-dao_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_sniped_tokens_stay_on_the_contract` (control, original code) | PASS: 1000 ether stuck on `DaosLive`, treasury holds 0, `sweep(address)` missing |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `N tokens sit on DaosLive`; `finalize` then leaves 0 on `DaosLive` and 1000 ether on the treasury |
| `test_patched_finalizePaysTreasury` (functionality) | PASS: with the flag off (1000 ether) and on (250 ether) the swap returns the full amount, the treasury ends with 1250 ether and both contracts hold 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed contract. "Go to the fix" stops on the line that sets the recipient to
the treasury.

## Sources

- [AuditVault finding 57868](https://github.com/Auditware/AuditVault/blob/main/findings/57868-h-01-swapped-tokens-during-finalize-permanently-stuck-in-dao.md)
- [Shieldify DaosLive review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/DaosLive-Security-Review.md)
- [ED3N-Ventures/daoslive-sc@9a1856db DaosLive.sol](https://github.com/ED3N-Ventures/daoslive-sc/blob/9a1856db2060b609a17b24aa72ab35f2cdf09031/contracts/DaosLive.sol)

### Taxonomy

- `severity/high`
- `vuln/dos/frozen-funds` · `vuln/logic/missing-check`
