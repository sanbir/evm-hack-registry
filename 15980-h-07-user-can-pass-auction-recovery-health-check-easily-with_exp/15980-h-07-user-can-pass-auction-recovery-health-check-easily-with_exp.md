# ParaSpace — flash-loan bypass of the auction recovery health check

> **Vulnerability classes:** vuln/reentrancy/single-function · vuln/logic/missing-validation · vuln/dos/lockup

> **Reproduction:** local, self-contained synthetic (no fork or RPC). The exact trace is in [output.txt](output.txt); the source and Foundry test are in [test/15980-h-07-user-can-pass-auction-recovery-health-check-easily-with.sol](test/15980-h-07-user-can-pass-auction-recovery-health-check-easily-with.sol) and [test/15980-h-07-user-can-pass-auction-recovery-health-check-easily-with_exp.sol](test/15980-h-07-user-can-pass-auction-recovery-health-check-easily-with_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/15980-h-07-user-can-pass-auction-recovery-health-check-easily-with.md -->
<!-- date: 2022-11 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `severity/high` · `sector/lending` · `sector/nft-lending` · `vuln/reentrancy/single-function`

## Key info

| | |
|---|---|
| **Loss** | Auction recovery can be cancelled while the borrower has no lasting recovery collateral; liquidation is delayed and NFT debt can become undercollateralized. |
| **Vulnerable contract** | `ParaSpacePool.setAuctionValidityTime()` (reduced from ParaSpace `PoolParameters.sol`). |
| **Attacker EOA** | The permissionless caller of `Exploit.run()`; no privileged role is required. |
| **Attack contract** | `Exploit` → `FlashLender` → `ParaSpacePool`. |
| **Attack tx** | One transaction: flash-loan, supply, cancel auction, withdraw, repay. |
| **Chain / block / date** | Local synthetic chain · block `0x1181d03` · report 2022-11. |
| **Compiler** | `solc 0.8.24` (Forge uses 0.8.35 compatible compiler). |
| **Bug class** | Missing persistence/delay in an instantaneous recovery health check. |

## TL;DR

ParaSpace checks that the NFT account is above the recovery threshold only at the instant `setAuctionValidityTime()` executes. A borrower can flash-borrow 1,000 WETH, supply it as collateral, pass the check, cancel the auction, withdraw the same 1,000 WETH, and repay before the transaction ends. The account returns to its original health factor, but its auction remains cancelled.

## Background

The auction mechanism liquidates NFT collateral after the account falls below the liquidation threshold. ParaSpace offers a recovery path: a borrower can top up the account above `_auctionRecoveryHealthFactor` and call `setAuctionValidityTime()` to invalidate the auction. That operation is safe only if the recovery collateral remains for a meaningful period.

## The vulnerable code

The finding blames `PoolParameters.sol` at the recovery check and validity timestamp assignment. The synthetic keeps the same check and state transition:

```solidity
function setAuctionValidityTime() external {
    UserConfig storage cfg = userConfig[msg.sender];
    uint256 erc721HealthFactor = healthFactor(msg.sender);
    require(
        erc721HealthFactor > AUCTION_RECOVERY_HEALTH_FACTOR,
        "ERC721 health factor not above threshold"
    );
    cfg.auctionValidityTime = block.timestamp; // @> VULN: instantaneous collateral is enough to cancel
    // FIX: hold the collateral for a delay (at least five minutes) before cancelling auctions.
    cfg.auctionActive = false;
}
```

## Root cause

The health factor is a point-in-time predicate and there is no lock, observation window, or minimum collateral age. A flash loan therefore turns a temporary balance into a durable auction cancellation.

## Preconditions

- The account has an active NFT auction and a debt position below the recovery threshold.
- A flash lender can provide the temporary collateral asset.
- The recovery function can supply and withdraw collateral in the same transaction.

## Attack walkthrough

1. `Exploit` seeds a position with 100 WETH collateral and 100 WETH debt (health factor 100), and marks its auction active (trace [output.txt:381](output.txt#L381), [output.txt:383](output.txt#L383)).
2. `FlashLender.flashLoan` sends 1,000 WETH to the callback. The callback approves and supplies it, making the health factor exceed 150 (trace [output.txt:410](output.txt#L410)).
3. The callback calls `setAuctionValidityTime()`. The vulnerable assignment at [test/…sol:120](test/15980-h-07-user-can-pass-auction-recovery-health-check-easily-with.sol#L120) cancels the auction with no persistence requirement (trace [output.txt:412](output.txt#L412)).
4. The callback withdraws the same 1,000 WETH and repays the lender. The account is back at health factor 100, but `auctionActive` is false (trace [output.txt:435](output.txt#L435), [output.txt:437](output.txt#L437)).

## Diagrams

```mermaid
sequenceDiagram
    participant A as Borrower / attacker
    participant F as FlashLender
    participant P as ParaSpacePool
    F->>A: flashLoan(1000 WETH)
    A->>P: supply(1000 WETH)
    P-->>A: health factor > recovery threshold
    A->>P: setAuctionValidityTime()
    Note over P: instant check cancels auction
    A->>P: withdraw(1000 WETH)
    A->>F: repay(1000 WETH)
    Note over P: debt and collateral return to unsafe state
```

## Impact

An attacker can invalidate recovery auctions without maintaining a recovered account. The protocol may delay liquidation of an underwater NFT position, allowing debt and collateral value to diverge while the auction is suppressed.

## Remediation

Escrow the recovery collateral and require it to remain above the recovery threshold for a delay (the report recommends at least five minutes) before setting `auctionValidityTime` and cancelling auctions. Re-check the account at release and prevent same-transaction withdrawal.

## Fix

**Only let an EOA cancel an auction with setAuctionValidityTime().** The function now starts
with `require(tx.origin == msg.sender, "CALLER_NOT_EOA")`, so it must be the top-level call of
its transaction. This is the fix ParaSpace shipped after the audit
([paraspace-core PR #290, commit 62408f6](https://github.com/parallel-finance/paraspace-core/commit/62408f6ff46e116b7947894d9607e54127816dec)).
The health check, the storage layout and the interface are unchanged; the old comment line
describing the audit's recommendation is removed.

```diff
     function setAuctionValidityTime() external {
+        require(tx.origin == msg.sender, "CALLER_NOT_EOA"); // FIX: no contract (so no flash-loan callback) can call
         UserConfig storage cfg = userConfig[msg.sender];
         uint256 erc721HealthFactor = healthFactor(msg.sender);
         require(
             erc721HealthFactor > AUCTION_RECOVERY_HEALTH_FACTOR,
             "ERC721 health factor not above threshold"
         );
         cfg.auctionValidityTime = block.timestamp; // @> VULN: instantaneous collateral is enough to cancel
-        // FIX: hold the collateral for a delay (at least five minutes) before cancelling auctions.
         cfg.auctionActive = false;
     }
```

**Why it stops the exploit.** The attack only works if the cancellation runs while the
borrowed 1,000 WETH is supplied, which means inside the flash-loan callback. There
`msg.sender` is the `Exploit` contract and `tx.origin` is the attacker EOA, so the call
reverts with `CALLER_NOT_EOA` before the health check. The revert unwinds the supply and the
flash loan: the auction stays active, the position keeps 100 WETH collateral against 100 WETH
debt (health factor 100), and the lender keeps its 1,000 WETH. A flash loan cannot outlive
its transaction, so an EOA's top-level call can only pass the health check with collateral
it really holds.

**Provenance.** The Code4rena issue has no sponsor reply. The warden recommended holding the
recovery collateral for at least five minutes before cancelling auctions; ParaSpace instead
added the EOA check to `PoolParameters.setAuctionValidityTime()` in commit 62408f6 (same commit:
an EOA check when an auction starts and a higher `MAX_AUCTION_HEALTH_FACTOR`, both unrelated to
this bug and left out). The patch uses ParaSpace's line, with its `Errors.CALLER_NOT_EOA`
constant written as a string. Two caveats: contract accounts (smart wallets) can no longer use
the recovery path, and ParaSpace removed the EOA checks again in
[PR #418](https://github.com/parallel-finance/paraspace-core/commit/f78e50c03bb37973a49ebbfaf951b430211919a4)
(2023-09). Since EIP-7702 an EOA that delegates to code can satisfy `tx.origin == msg.sender`
while running that code, so the warden's escrow-and-delay design is the more robust fix today.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/15980-h-07-user-can-pass-auction-recovery-health-check-easily-with.sol](patch/src/test/15980-h-07-user-can-pass-auction-recovery-health-check-easily-with.sol);
[test/15980-h-07-user-can-pass-auction-recovery-health-check-easily-with_patch.sol](test/15980-h-07-user-can-pass-auction-recovery-health-check-easily-with_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: auction cancelled; collateral back at 100 WETH, debt 100 WETH (health factor 100) |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `CALLER_NOT_EOA`; auction still active, `auctionValidityTime` 0, health factor 100, lender keeps 1,000 WETH |
| `test_patched_eoaRecoveryStillCancelsAuction` (recovery still works) | PASS: an EOA at health factor 100 is still refused; after a real 100 WETH top-up (health factor 200) it cancels its auction |
| `test_patched_contractCallerRejected` (the fix's trade-off) | PASS: a contract caller at health factor 200 is refused with `CALLER_NOT_EOA` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pool. "Go to the fix" stops on the EOA check that reverts inside
the flash-loan callback.

## How to reproduce

```text
cd audits/evm-hack-registry/15980-h-07-user-can-pass-auction-recovery-health-check-easily-with_exp
forge test -vvvvv
```

The Playground uses the same synthetic `Exploit.run()` entrypoint; `anvil_state.json` is the minimal local-deploy state stub.

## Sources

- [AuditVault finding #15980](https://github.com/Auditware/AuditVault/blob/main/findings/15980-h-07-user-can-pass-auction-recovery-health-check-easily-with.md)
- [Code4rena 2022-11 ParaSpace report](https://code4rena.com/reports/2022-11-paraspace)
- [ParaSpace `PoolParameters.sol` at the audited commit](https://github.com/code-423n4/2022-11-paraspace/blob/c6820a279c64a299a783955749fdc977de8f0449/paraspace-core/contracts/protocol/pool/PoolParameters.sol#L281)

*Reference: [Code4rena 2022-11 ParaSpace](https://code4rena.com/reports/2022-11-paraspace)*
