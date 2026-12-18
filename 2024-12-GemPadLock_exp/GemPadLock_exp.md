# GemPadLock reentrancy (Dec 2024) — multi-chain ~$2M

<!-- non-defihacklabs -->

## Summary

| Field | Value |
|-------|--------|
| **Date** | 2024-12-17 |
| **Chains** | Ethereum, BSC, Base (same lock proxy family) |
| **Loss** | ~$1.9–2.2M locked LP / ERC20 inventory |
| **Bug class** | Missing `nonReentrant` + balance-delta fee collect + re-enter `multipleLock` via malicious ERC20 |
| **Proxy** | `0x10B5F02956d242aB770605D59B7D27E51E45774C` |
| **Pre-fix impl** | `0xc25c516eb7d86b5ec38c07182f4a2f73ac81eead` |
| **Post-fix** | `nonReentrant` on public lock/fee paths (impl upgraded) |

## Root cause

1. `collectFees(lockId)` snapshots GemPad balances, calls `INonfungiblePositionManager.collect()` on a UniV3 NFT lock, then refunds balance deltas to the lock owner.
2. `collect()` eventually `transfer`s pool tokens. If the fee token is **attacker-controlled**, `transfer` re-enters `multipleLock`.
3. `multipleLock` pulls attacker tokens into GemPad and registers a **new lockId** while still inside the fee-collect balance window.
4. The balance delta after re-entry is refunded to the attacker; the free lockId later `unlock`s victim inventory (this PoC: FOMO–WETH UniV2 LP).

Call chain:

```text
GemPadLock.collectFees
  → NPM.collect → UniV3Pool.collect
    → MaliciousToken.transfer
      → GemPadLock.multipleLock  // free lock over victim ERC20/LP
```

## Addresses (Ethereum PoC path)

| Role | Address |
|------|---------|
| Attacker EOA | `0xFDd9b0A7e7e16b5Fd48a3D1e242aF362bC81bCaa` |
| Attack contract (historical) | `0x8e18Fb32061600A82225CAbD7fecF5b1be477c43` |
| GemPadLock proxy | `0x10B5F02956d242aB770605D59B7D27E51E45774C` |
| Victim LP example | FOMO `0x9028C2A7f8C8530450549915c5338841Db2a5fEa` / WETH UniV2 pair |
| BSC attack tx | `0x5c21611ae260cf795c304cf9fcf777450acf29916d162964b7ec61c37632a07e` |
| ETH attack tx | `0x7b67e39cd253724372d67da78221a38eca98d2a6b69027a89010bca2101dd02a` |

## PoC

| Field | Value |
|-------|--------|
| Folder | `2024-12-GemPadLock_exp` |
| Test | `test/GemPadLock_exp.sol` |
| Fork | Ethereum block **21420584** (pre-fix / Decurity educational block) |
| RPC used | `https://eth.drpc.org` (archive) |
| Offline anvil_state | not shipped (ONLINE archive) |

### Run

```bash
unset ETH_RPC_URL FOUNDRY_ETH_RPC_URL   # avoid non-archive override
cd 2024-12-GemPadLock_exp
forge test --match-contract GemPadLock_exp -vv --gas-limit 100000000
```

### Expected

- `free lockIds minted via reentrancy: > 0` (PoC logs 10)
- Attacker ETH balance increases after unlock + removeLiquidity (observed ~**+44 ETH** in this run)

## Fix

**Guard collectFees and the lock functions with nonReentrant.** The patched
implementation gets the reentrancy guard GemPad shipped after the hack: a `_status` slot
appended after the last state variable (`isAvailableNFT`), a `nonReentrant` modifier, and
`nonReentrant` on `collectFees`, `multipleLock`, `multipleVestingLock`, `lockLpV3`, `unlock`,
`editLock`, `increaseLiquidityCurrentRange`, `decreaseLiquidityCurrentRange`,
`editLockDescription` and `editProjectTokenMetaData`. No existing state variable moves and the
external interface is unchanged. This is the guard GemPad deployed in its fixed implementation
([`0x5d5c5d58…` on Etherscan](https://etherscan.io/address/0x5d5c5d5898b486ad907c9fbad610324f45d29fad#code)).

```diff
     mapping(address => bool) public isAvailableNFT;
+    uint256 private constant NOT_ENTERED = 1;
+    uint256 private constant ENTERED = 2;
+
+    uint256 private _status;
+
+    error ReentrancyGuardReentrantCall();
 ...
         require(userLock.nftManager != address(0), "No V3 LP lock");
         _;
     }
+    modifier nonReentrant() {
+        _nonReentrantBefore();
+        _;
+        _nonReentrantAfter();
+    }
 
+    function _nonReentrantBefore() private {
+        // On the first call to nonReentrant, _status will be NOT_ENTERED
+        if (_status == ENTERED) {
+            revert ReentrancyGuardReentrantCall();
+        }
+
+        // Any calls to nonReentrant after this point will fail
+        _status = ENTERED;
+    }
+
+    function _nonReentrantAfter() private {
+        // By storing the original value once again, a refund is triggered (see
+        // https://eips.ethereum.org/EIPS/eip-2200)
+        _status = NOT_ENTERED;
+    }
+
 ...
     function multipleLock(
 ...
-    ) external payable override returns (uint256[] memory) {
+    ) external payable override nonReentrant returns (uint256[] memory) {
         _payFee(projectToken, false, isLpToken);
 ...
     function collectFees(
         uint256 lockId
-    ) external isLockOwner(lockId) validLockLPv3(lockId) returns (uint256 amount0, uint256 amount1) {
+    ) external isLockOwner(lockId) validLockLPv3(lockId) nonReentrant returns (uint256 amount0, uint256 amount1) {
```

The other eight functions get the same one-word `nonReentrant` addition
([full diff](patch/fix.diff)).

**Why it stops the exploit.** The attack needs `multipleLock` to run while `collectFees` sits
between its two balance snapshots, so that the LP pulled in by `multipleLock` is counted as
collected fees and refunded. With the guard, `collectFees` sets `_status = ENTERED` before it
takes the snapshots. When the malicious fee token's `transfer()` calls `multipleLock`, the guard
reverts with `ReentrancyGuardReentrantCall`; the pool's transfer fails (`TF`), and `collect()`,
`collectFees()` and `exploit_it()` revert with it. No free lock is minted and GemPad keeps all
37,947.331 FOMO–WETH LP it held (the original code lost 37,622.665 of them, leaving 324.666).

**Provenance.** GemPad upgraded the proxy three times after the attack: `0x3f73f94d…` (block
21,421,557, unverified), `0xe050ab4f…` (verified, a rescue build) and `0x5d5c5d58…` (block
21,587,581, verified, the current implementation). Diffing the pre-fix implementation
`0xc25c516e…` against `0x5d5c5d58…` gives the guard above, adopted verbatim with one deviation:
`_status` is declared without the `= NOT_ENTERED` initializer, because the patched runtime is
etched over the implementation and constructor code never runs. That changes nothing on the
proxy, whose slot is never initialized either: it is 0 at the fork block, and 0 is not
`ENTERED`. The same release also made `collectFees` collect straight to the lock owner
(dropping the balance-delta refund and its return values) and changed unrelated things (fee
caps, refund of overpaid fees, fee-on-transfer accounting in `_multipleLock`/`editLock`,
removal of `unlockAllAvailable` and `getLocksForToken`, `withdrawETH`). Those are left out: the
guard alone closes the window, and the interface stays as it was.

**Verified with Foundry.** The patched source
([patch/src/contracts/Lock/GempadLock.sol](patch/src/contracts/Lock/GempadLock.sol)) is
compiled with the on-chain implementation's exact settings (solc 0.8.22, via-IR, 200 runs,
paris) and etched over the pre-fix implementation at the fork block
([patch/runtime/](patch/runtime/0xc25c516eb7d86b5ec38c07182f4a2f73ac81eead.hex)); the proxy
delegatecalls into it. [test/GemPadLock_patch.sol](test/GemPadLock_patch.sol) runs the PoC's
`GemPadExploitToken` against both versions:

```bash
_shared/run_poc.sh 2024-12-GemPadLock_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_freeLocksDrainLockedLp` (control, original code) | PASS: 10 free lockIds; GemPad's FOMO–WETH LP 37,947.331 → 324.666; 12.0006 ETH in, 56.0006 ETH out |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `exploit_it()` reverts with `TF`; 0 free locks, lock count unchanged, LP stays 37,947.331; `unlock()` returns only the 12.0006 ETH the exploit held |
| `test_patched_multipleLockAndUnlockStillWork` (functionality) | PASS: a two-owner `multipleLock` of a plain ERC20, then two `unlock` calls after the date, return all 150 tokens |
| `test_patched_collectFeesStillWorks` (functionality) | PASS: honest V3 lock via `lockLpV3`; after a trade each way, `collectFees` pays the owner 0.005 of each token (0.05% fee) and the NFT stays locked |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed implementation. "Go to the fix" jumps to the guard's revert inside
the re-entrant `multipleLock` call.

## References

- TenArmor: https://x.com/TenArmorAlert/status/1869579224291623314
- Decurity deep dive + PoC source: https://blog.decurity.io/gempad-1-8m-incident-super-deep-dive-687cb4acb299
- Halborn: https://www.halborn.com/blog/post/explained-the-gempad-hack-december-2024
- pcaversaccio list: ETH victim/proxy + exploit tx

## Notes

- Fixed live code has `nonReentrant`; fork **must** be pre-upgrade.
- Teaching PoC reimplements Decurity’s malicious-token + UniV3 fee path (not byte-identical to attacker bytecode).
- Multi-chain: same proxy address pattern on BSC/Base; this folder ships ETH FOMO-LP path only.
