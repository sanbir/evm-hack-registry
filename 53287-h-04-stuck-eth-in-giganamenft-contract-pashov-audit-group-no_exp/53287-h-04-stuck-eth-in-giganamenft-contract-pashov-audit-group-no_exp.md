# mintUsername keeps 1 ETH and the NFT has no withdraw

> **Vulnerability classes:** vuln/dos/frozen-funds
>
> **Reproduction:** self-contained synthetic Foundry reduction; see [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53287-h-04-stuck-eth-in-giganamenft-contract-pashov-audit-group-no.md -->
<!-- date: 2025-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1 ETH paid to `mintUsername` stays in `GigaNameNFT`. Control withdraw sends 1 ETH to the manager |
| **Vulnerable contract** | `GigaNameNFT.mintUsername` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` with `msg.value` of 2 ETH |
| **Chain / block / date** | Ethereum model · block 0 · 2025-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | The mint is payable and neither this contract nor `GameNFT` can withdraw |

## TL;DR

`mintUsername` takes 1 ETH and increments the token id. `GigaNameNFT` does not forward the ETH, and the finding says the parent `GameNFT` has no withdraw either. After the mint the contract balance is 1 ETH. A control NFT with the same mint plus `withdraw` sends that 1 ETH to the manager and ends at 0.

## Background

Pashov Audit Group reviewed Gigaverse on 2025-01-18. Finding H-04 says `GigaNameNFT` receives ETH when the minter calls `mintUsername` and neither that contract nor `GameNFT` can withdraw it, so the collected ETH is stuck. This reduction is that payable mint, with a control contract that has the missing withdraw.

## The vulnerable code

```solidity
function mintUsername() external payable {
    require(msg.value == 1 ether, "fee");
    // @> VULN: the mint fee stays here; this contract has no withdraw
    nextId += 1;
}
```

There is no `withdraw`, `sweep`, or `receive` forwarder. The control contract adds `withdraw`, which transfers `address(this).balance` to the manager.

## Root cause

The fee is accepted and then there is no function that can move ETH out. The id increment does not change the balance. The ETH is stuck for the manager as well as for the minter.

## Preconditions

- The mint fee is 1 ETH. The transaction carries 2 ETH so the buggy mint and the control mint can each be paid.
- The buggy NFT starts at balance 0.
- The control NFT is minted and then withdrawn in the same transaction. No warp.

## Attack walkthrough

1. The buggy NFT balance is 1000000000000000000 ([output.txt:9](output.txt)).
2. The manager receives 1000000000000000000 from the control withdraw ([output.txt:11](output.txt)).
3. The control NFT is left at 0 ([output.txt:13](output.txt)).
4. `[PASS]` ([output.txt:6](output.txt)).

## Diagrams

```mermaid
flowchart TD
    Mint["mintUsername is paid 1 ETH"] --> Keep["Balance stays 1 ETH"]
    Keep --> NoFn["No withdraw exists"]
    NoFn --> Stuck["The 1 ETH cannot leave"]
    Stuck --> Out["Control withdraw pays the manager 1 ETH"]
```

## Impact

The 1 ETH mint fee is permanently locked in `GigaNameNFT`. The manager cannot recover it. The same fee on a contract that implements `withdraw` is paid to the manager and the NFT balance returns to 0.

## Remediation

Add a manager withdraw on `GigaNameNFT` or on `GameNFT` that sends the contract's ETH balance to a treasury address.

```diff
+function withdraw(address payable to) external {
+    to.transfer(address(this).balance);
+}
```

Gate it with the manager role used by the rest of the game contracts.

## Fix

**Add a manager withdraw so the mint fee can leave GigaNameNFT.** `GigaNameNFT` gains a manager-only, non-reentrant `withdraw(uint256 amount, address payable to)`. The manager is the deployer, stored as an immutable in the constructor. `mintUsername` still requires and keeps 1 ETH, and `nextId` stays in slot 0. `FixedGameNFT`, `Manager` and `Harm` are unchanged. This is the fix Gigaverse shipped: the verified `GigaNameNFT` on Abstract ([0x57E8994e2Ac2e49974b0aE685C15b468d1C09259](https://explorer.mainnet.abs.xyz/address/0x57E8994e2Ac2e49974b0aE685C15b468d1C09259)) inherits `GameNFT.withdraw(uint256 amount) external nonReentrant onlyRole(MANAGER_ROLE)`.

```diff
 contract GigaNameNFT {
     uint256 public nextId;
+    // FIX: the deployer is the manager in this reduction (GameNFT uses MANAGER_ROLE)
+    address public immutable manager;
+    uint256 private _reentrancyStatus;
 
+    constructor() {
+        manager = msg.sender;
+        _reentrancyStatus = 1;
+    }
+
     function mintUsername() external payable {
         require(msg.value == 1 ether, "fee");
-        // @> VULN: the mint fee stays here; this contract has no withdraw
+        // FIX: the mint fee stays here until the manager withdraws it
         nextId += 1;
     }
+
+    // FIX: manager withdraw. Deployed GameNFT pays msg.sender; this reduction's
+    // deployer is Exploit, which has no receive(), so the recipient is named
+    // the same way the control FixedGameNFT.withdraw already does.
+    function withdraw(uint256 amount, address payable to) external {
+        require(msg.sender == manager, "manager");
+        require(_reentrancyStatus != 2, "ReentrancyGuard: reentrant call");
+        _reentrancyStatus = 2;
+        (bool success, ) = to.call{value: amount}("");
+        require(success, "Transfer failed");
+        _reentrancyStatus = 1;
+    }
 }
```

The PoC's `run()` gains one line so that the manager uses the new function before the balance is measured:

```diff
         buggy.mintUsername{value: FEE}();
         mintedId = buggy.nextId();
         require(mintedId == 1, "minted");
+        buggy.withdraw(FEE, payable(address(manager))); // FIX: the manager now collects the fee before the check
         stuck = address(buggy).balance;
         require(stuck == FEE, "stuck");
```

**Why it stops the exploit.** The harm is that the 1 ETH mint fee has no way out. `run()` reads the NFT's balance right after `mintUsername`, when even a fixed contract still holds the fee, so the patched copy of `run()` first has the manager (`Exploit`, which deployed the NFT) call `withdraw(1 ether, manager)`, as the PoC already does for the control `FixedGameNFT`. `GigaNameNFT` goes from 1 ETH to 0, `stuck` reads 0, and the PoC's own `require(stuck == FEE, "stuck")` reverts: no STUCK-ETH is minted to the probe. A caller that is not the manager is rejected with `manager`.

**Provenance.** The Pashov Audit Group report lists the fixes review commit `e9cf5c47deb344a0e3dc770208502db8d4a10e31` in `0xgarnish/gigaverse-contracts`; that repository is no longer public. The deployed `GameNFT.withdraw` pays `msg.sender` and is gated by `MANAGER_ROLE`. This reduction has no `AccessControl`, so the deployer is the manager. The deployer is `Exploit`, which has no `receive()`, so the patched `withdraw` takes a recipient, as the control `FixedGameNFT.withdraw` already does. The extra line in `run()` is ours: it only exercises the new function at the point where the PoC measures the harm. The `## Remediation` sketch above sends the whole balance with `transfer` and leaves the access check as a note; the shipped fix takes an amount, uses `call`, and is manager-only and non-reentrant.

**Verified with Foundry.** Patched source: [patch/src/test/53287-h-04-stuck-eth-in-giganamenft-contract-pashov-audit-group-no.sol](patch/src/test/53287-h-04-stuck-eth-in-giganamenft-contract-pashov-audit-group-no.sol). Test: [test/53287-h-04-stuck-eth-in-giganamenft-contract-pashov-audit-group-no_patch.sol](test/53287-h-04-stuck-eth-in-giganamenft-contract-pashov-audit-group-no_patch.sol).

```bash
cd 53287-h-04-stuck-eth-in-giganamenft-contract-pashov-audit-group-no_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_mint_fee_stays_in_the_nft_and_control_withdraws` (control, original code) | PASS: stuck 1000000000000000000, control rescued 1000000000000000000, control left 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `stuck`; STUCK-ETH minted to the probe 0, NFT balance 0 |
| `test_patched_managerRecoversFeeAfterMint` (functionality) | PASS: after a 1 ETH mint the manager withdraws it; NFT balance 0, the Manager contract holds 1000000000000000000 |
| `test_patched_managerWithdrawsMintFee` (functionality) | PASS: an honest mint still takes 1 ETH; a stranger is rejected with `manager`; the manager withdraws 0.4 ETH and then 0.6 ETH; a further withdraw reverts with `Transfer failed` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same `run()` call against the fixed code. "Go to the fix" jumps to the line in `withdraw` that sends the 1 ETH out of `GigaNameNFT`; the run then reverts with `stuck` and no STUCK-ETH is minted.

## How to reproduce

```bash
cd 53287-h-04-stuck-eth-in-giganamenft-contract-pashov-audit-group-no_exp
forge test -vv
```

## Sources

- AuditVault finding: [53287-h-04-stuck-eth-in-giganamenft-contract-pashov-audit-group-no](https://github.com/Auditware/AuditVault/blob/main/findings/53287-h-04-stuck-eth-in-giganamenft-contract-pashov-audit-group-no.md)
- Pashov Audit Group, Gigaverse, 2025-01-18: https://github.com/pashov/audits/blob/master/team/md/Gigaverse-security-review_2025-01-18.md
- H-04, stuck ETH in `GigaNameNFT`
