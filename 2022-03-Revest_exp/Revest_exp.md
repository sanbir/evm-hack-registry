# Revest Finance Exploit — Reentrancy in FNFT `mintAddressLock`/`withdraw`

> **Vulnerability classes:** vuln/reentrancy/cross-function

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [Revest](sources/Revest_2320A2),
> [FNFTHandler](sources/FNFTHandler_e952bd), [Rena](sources/Rena_56de8B).

---

## Key info

| | |
|---|---|
| **Loss** | The PoC extracts 352,835,865,880,437,990,126,099 RENA (~$2M at the time) |
| **Vulnerable contract** | `Revest` — `0x2320A28f52334d62622cc2EaFa15DE55F9987eD9`; `FNFTHandler` — `0xe952bd…` |
| **Flash source** | RENA/WETH Uniswap V2 pair — `0xbC2C5392b0B841832bEC8b9C30747BADdA7b70ca` |
| **Chain / block / date** | Ethereum mainnet / 14,465,356 / Mar 2022 |
| **Bug class** | Reentrancy — Revest's FNFT mint/withdraw path triggers a token callback (`onFNFT`/ERC1155 receiver) on the lock-creator contract before balances settle, letting the attacker re-enter and claim duplicated FNFT value. |

---

## TL;DR

Revest lets you lock tokens inside an ERC-1155 "FNFT" with an address-lock condition. The mint and
withdraw flows call back into the lock-creator/recipient contract (via the ERC-1155 receiver hook and
Revest's own callback). The state (which FNFTs exist, their deposit amounts, quantities) was updated
**after** those callbacks, so the attacker's callback could `withdraw`/re-mint while the system still
held a stale view of the locks.

Attack shape:

1. Flash-borrow 5 RENA from the pair (`pair.swap(5e18, 0, …)`).
2. In `uniswapV2Call`: approve Revest, then **mint two address-lock FNFTs**: one with `quantity=2`
   (`mintAddressLock` → `fnftId`), and a second with `quantity=360_000`. The reentrant callback
   manipulates the FNFT accounting so the 360,000-quantity lock is honoured against the tiny 5-RENA
   deposit.
3. Withdraw the FNFTs → receive a huge RENA payout.
4. Repay the flash (5 RENA + fee) and keep the surplus: `352,835,865,880,437,990,126,099` RENA.

The enormous quantity (360,000) on a 5-RENA deposit is the smoking gun: the reentrant mint inflated the
claimable amount before Revest settled the deposit.

---

## Root cause

A **CEI violation + missing reentrancy guard** in the FNFT mint/withdraw flow, combined with an
ERC-1155/Revest callback that hands control to an attacker-controlled contract mid-operation. The FNFT
quantity/deposit accounting was applied after the external callback, so a nested `mintAddressLock` /
`withdraw` saw inconsistent state and inflated the attacker's claim.

---

## Preconditions

- Flash-borrowable RENA (the Uniswap pair).
- A lock-creator contract that implements the Revest/ERC-1155 receiver callback to re-enter.

---

## Diagrams

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker
    participant P as RENA/WETH pair
    participant R as Revest
    participant F as FNFTHandler (ERC1155 callback)

    A->>P: swap(flash 5 RENA)
    P-->>A: RENA (→ uniswapV2Call)
    A->>R: mintAddressLock(..., qty=2) → fnftId
    R->>F: mint FNFT → ERC1155 receiver callback
    F->>A: onReceive (reentrant)
    A->>R: mintAddressLock(..., qty=360_000)  ⚠️ qty honored vs tiny deposit
    A->>R: withdraw(fnftId)  ⚠️ claim inflated RENA
    R-->>A: huge RENA
    A->>P: repay flash + fee
```

```mermaid
flowchart TD
    M["mintAddressLock → FNFT mint"] --> CB["ERC1155/Revest callback to attacker"]
    CB --> RE["re-enter: mint(qty=360k) / withdraw<br/>accounting not yet settled"]
    RE --> OUT(["claim 3.53e23 RENA; repay flash, keep surplus"])

    style CB fill:#fff3e0,stroke:#ef6c00
    style RE fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style OUT fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **`nonReentrant`** on `mintAddressLock`, `withdrawAddressLock`, and all FNFT-mint/burn entry points.
2. **CEI**: record the FNFT quantity/deposit and update `FNFTHandler` state **before** any external
   callback (mint → receiver hook).
3. **Validate deposit vs quantity**: a FNFT with quantity `q` must be backed by `q × depositAmount`;
   reject mismatches.
4. **Callbacks must be untrusted**: do not allow state-changing re-entry during a mint/withdraw.

---

## Fix

**Put Revest's existing nonReentrant guard on every FNFT entry point.** `Revest` already
inherits OpenZeppelin's `ReentrancyGuard` (through `RevestReentrancyGuard`) but never used its
`nonReentrant` modifier. The patch adds it to `mintTimeLock`, `mintValueLock`, `mintAddressLock`,
`withdrawFNFT` (replacing the per-id `revestNonReentrant(fnftId)`), `unlockFNFT`, `splitFNFT`,
`extendFNFTMaturity` and `depositAdditionalToFNFT`. Nothing else changes: the guard's `_status`
slot already exists, so the storage layout and the external interface are the same. This is the
reentrancy part of the fix Revest shipped in v1.3.1
([commit 42f86b7](https://github.com/Revest-Finance/RevestContracts/commit/42f86b70ea91874354fa2dbccf061e8dd8014540)).

```diff
     function mintTimeLock(
         ...
-    ) external payable override returns (uint) {
+    ) external payable override nonReentrant returns (uint) {

     function mintValueLock(
         ...
-    ) external payable override returns (uint) {
+    ) external payable override nonReentrant returns (uint) {

     function mintAddressLock(
         ...
-    ) external payable override returns (uint) {
+    ) external payable override nonReentrant returns (uint) {

-    function withdrawFNFT(uint fnftId, uint quantity) external override revestNonReentrant(fnftId) {
+    function withdrawFNFT(uint fnftId, uint quantity) external override nonReentrant {

-    function unlockFNFT(uint fnftId) external override {
+    function unlockFNFT(uint fnftId) external override nonReentrant {

     function splitFNFT(
         ...
-    ) external override returns (uint[] memory) {
+    ) external override nonReentrant returns (uint[] memory) {

     function extendFNFTMaturity(
         ...
-    ) external returns (uint) {
+    ) external nonReentrant returns (uint) {

     function depositAdditionalToFNFT(
         uint fnftId,
         uint amount,
         uint quantity
-    ) external override returns (uint) {
+    ) external override nonReentrant returns (uint) {
```

(`...` stands for the unchanged parameter lists; [patch/fix.diff](patch/fix.diff) has the full hunks.)

**Why it stops the exploit.** `FNFTHandler.mint` calls `_mint` (and with it the attacker's
`onERC1155Received` hook) before it increments `fnftsCreated`. Inside the hook,
`depositAdditionalToFNFT(fnftId, 1e18, 1)` on the 2-unit bait FNFT splits off a new series at
`getNextId()`, which is still the id of the 360,000-unit FNFT being minted, and books 1e18 RENA
per unit on it. With the patch, the outer `mintAddressLock` holds Revest's reentrancy lock for the
whole mint, so the hook's `depositAdditionalToFNFT` reverts with
`ReentrancyGuard: reentrant call` before it reads the id. The revert bubbles up through the
ERC-1155 mint and the flash swap: the attack transaction fails, the attacker gains 0 RENA and the
`TokenVault` keeps its 364,710 RENA (the unpatched run leaves it 4,709.99).

**Provenance.** Four days after the exploit Revest published v1.3.1, which redeployed the `Revest`
entry contract with `nonReentrant` on all of these functions. The same release also disabled
`splitFNFT` and ERC-20 `depositAdditionalToFNFT`, and the repository moved `fnftsCreated += 1`
before `_mint` in `FNFTHandler`. Only the guard is adopted here: it is the part that removes this
exploit's re-entry, and it keeps every function usable. BlockSec's analysis
([Revest Finance Vulnerabilities: More than Re-entrancy](https://blocksec.com/blog/revest-finance-vulnerabilities-more-than-re-entrancy))
reports that `FNFTHandler` and `TokenVault` were not redeployed, and that `TokenVault.handleMultipleDeposits`
has a separate bug (it also overwrites the old series' `depositAmount`) that this guard does not
address.

**Verified with Foundry.** The patched source ([patch/src/contracts/Revest.sol](patch/src/contracts/Revest.sol))
is compiled with the on-chain contract's exact compiler settings (the unpatched source reproduces
the deployed bytecode), immutables carried over, and etched over the live `Revest` at the fork
block ([patch/runtime/](patch/runtime/0x2320a28f52334d62622cc2eafa15de55f9987ed9.hex)).
[test/Revest_patch.sol](test/Revest_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2022-03-Revest_exp --match-path test/Revest_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsVault` (control, original code) | PASS: attacker profit 352,835.87 RENA; `TokenVault` 364,710 → 4,709.99 RENA |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `ReentrancyGuard: reentrant call`; `TokenVault` keeps 364,710 RENA, no FNFT minted, attacker gains 0 |
| `test_patched_mintDepositWithdrawStillWorks` (honest flow) | PASS: mint 2 units at 100 RENA, top up 10 RENA per unit, withdraw: 217.80 RENA back on both versions (RENA takes a transfer fee) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `Revest`. "Go to the fix" jumps to `depositAdditionalToFNFT`, where
the re-entrant call from the receiver hook now reverts.

---

## How to reproduce

```bash
_shared/run_poc.sh 2022-03-Revest_exp --mt testExploit -vvvvv
```

- RPC: mainnet archive (block 14,465,356). Infura mainnet in `foundry.toml`.
- Result: `[PASS]` — `After exploit, Rena balance of attacker: 352835865880437990126099`.

---

*Reference: Revest Finance FNFT reentrancy, Mar 2022 (~$2M).*
