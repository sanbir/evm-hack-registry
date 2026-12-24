# XCarnival Exploit — The Borrow Check Ignores That the NFT Was Already Withdrawn

> **Vulnerability classes:** vuln/logic/missing-check · vuln/logic/incorrect-state-transition

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains several unrelated
> PoCs that do not all compile together, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [XNFT](sources/XNFT_39360a/contracts_XNFT.sol),
> [XToken](sources/XToken_5417da/contracts_XToken.sol),
> [P2Controller](sources/P2Controller_34ca24/contracts_P2Controller.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **~3,087 ETH (~$3.87M)** in the live attack (PeckShield/BlockSec figure). The bundled PoC reproduces the mechanism with 33 orders × 36 ETH = **1,188 ETH** drained from the ETH lending pool in a single forked transaction. |
| **Vulnerable contract** | XCarnival `P2Controller` (impl [`0x34ca24ddcdaf00105a3bf10ba5aae67953178b85`](https://etherscan.io/address/0x34ca24ddcdaf00105a3bf10ba5aae67953178b85#code)), which approves every loan. The NFT vault `XNFT` is at [`0xb14B3b9682990ccC16F52eB04146C3ceAB01169A`](https://etherscan.io/address/0xb14B3b9682990ccC16F52eB04146C3ceAB01169A#code) |
| **Victim pool / vault** | XCarnival ETH lending pool — `XToken` (impl [`0x5417Da20ac8157dd5C07230Cfc2B226FdcFC5663`](https://etherscan.io/address/0x5417da20ac8157dd5c07230cfc2b226fdcfc5663#code), proxy [`0xB38707E31C813f832ef71c70731ed80B45b85b2d`](https://etherscan.io/address/0xB38707E31C813f832ef71c70731ed80B45b85b2d#code)) — the pool that lends ETH against pledged NFTs |
| **Attacker EOA** | [`0xb7CBB4d43F1e08327A90B32A8417688C9D0B800a`](https://etherscan.io/address/0xb7CBB4d43F1e08327A90B32A8417688C9D0B800a) |
| **Attacker contract** | [`0xf70f691d30ce23786cfb3a1522cfd76d159aca8d`](https://etherscan.io/address/0xf70f691d30ce23786cfb3a1522cfd76d159aca8d) (deploys 33 child `payloadContract` instances) |
| **Attack tx (first `pledge` leg)** | [`0x422e7b0a449deba30bfe922b5c34282efbdbf860205ff04b14fd8129c5b91433`](https://etherscan.io/tx/0x422e7b0a449deba30bfe922b5c34282efbdbf860205ff04b14fd8129c5b91433) |
| **Attack tx (first `Start` / borrow leg)** | [`0xabfcfaf3620bbb2d41a3ffea6e31e93b9b5f61c061b9cfc5a53c74ebe890294d`](https://etherscan.io/tx/0xabfcfaf3620bbb2d41a3ffea6e31e93b9b5f61c061b9cfc5a53c74ebe890294d) |
| **Chain / block / date** | Ethereum mainnet / block 15,028,846 / June 23, 2022 (fork block used by the PoC) |
| **Compiler / optimizer** | Solidity **v0.8.2** (`v0.8.2+commit.661d1103`), optimizer **enabled**, **200 runs** (all three of `XNFT`, `XToken`, `P2Controller`, plus the proxy). |
| **Bug class** | Missing check: a loan is approved against an order whose NFT has already been withdrawn |

---

## TL;DR

XCarnival lent ETH against NFTs. When a user withdrew an NFT, the protocol kept the old order and only marked it "withdrawn". The code that approves loans never looked at that mark. So the attacker deposited an NFT, took it back, and then borrowed 36 ETH against the empty order. They repeated this with one Bored Ape.

1. The attacker deposits BAYC #5110 and gets order 11. They owe nothing, so they withdraw the NFT at once
   ([output.txt:1668](output.txt)). The order stays, marked `isWithdraw = true` ([output.txt:1689](output.txt)).
2. They repeat this with 33 helper contracts and the same NFT. Now there are **33 empty orders**.
3. Each helper asks the real pool for **36 ETH** against its order. `borrowAllowed` finds the order, sees a Bored Ape
   worth 91.99 ETH and approves ([output.txt:5300-5319](output.txt)).
4. The attacker collects **33 × 36 = 1,188 ETH** in this reproduction ([output.txt:1569](output.txt)) and still owns the
   NFT. The real attack took about 3,087 ETH.

---

## Background — what XCarnival does

Three contracts work together:

- **`XNFT`** holds the deposited NFTs. Each deposit creates an **order**: the NFT, its owner, and a flag `isWithdraw`.
- **`XToken`** is the ETH pool. It pays out loans.
- **`P2Controller`** decides whether a loan is allowed. It checks the NFT's price and the loan limit.

| Item | Value | Source |
|---|---:|---|
| Price of one Bored Ape | 91.99 ETH | [output.txt:5319](output.txt) |
| Loan per order | 36 ETH | [output.txt:5294](output.txt) |
| First attacker order | 11 | [output.txt:1654](output.txt) |
| Orders created | 33 (11 to 43) | [output.txt:7467](output.txt) |

---

## The vulnerable code

### 1. Withdrawing leaves the order in place

```solidity
function withdrawNFT(uint256 orderId) external nonReentrant whenNotPaused(2){
    ...
    require(!_order.isWithdraw, "the order has been drawn");
    require(_order.pledger != address(0) && msg.sender == _order.pledger, "withdraw auth failed");
    uint256 borrowBalance = controller.getOrderBorrowBalanceCurrent(orderId);
    require(borrowBalance == 0, "order has debt");
    transferNftInternal(address(this), _order.pledger, _order.collection, _order.tokenId, _order.nftType);
    ...
    _order.isWithdraw = true;          // the only sign that the NFT is gone
}
```
([contracts_XNFT.sol:242](sources/XNFT_39360a/contracts_XNFT.sol#L242))

This part is correct. A user without debt may take the NFT back.

### 2. The loan check never reads that flag

```solidity
function orderAllowed(uint256 orderId, address borrower) internal view returns(address){
    (address _collection , , address _pledger) = xNFT.getOrderDetail(orderId);

    require((_collection != address(0) && _pledger != address(0)), "order not exist");
    require(_pledger == borrower, "borrower don't hold the order");

    bool isLiquidated = xNFT.isOrderLiquidated(orderId);
    require(!isLiquidated, "order has been liquidated");
    return _collection;                // ⚠️ nothing asks whether the NFT is still in the vault
}
```
([contracts_P2Controller.sol:48-57](sources/P2Controller_34ca24/contracts_P2Controller.sol#L48-L57))

`borrowAllowed` calls this function, then checks the price and the limit
([contracts_P2Controller.sol:66](sources/P2Controller_34ca24/contracts_P2Controller.sol#L66)). It checks that the order exists, belongs to the borrower and was not
liquidated. It doesn't check `isWithdraw`.

---

## Root cause — why it was possible

**`borrowAllowed` treats an old order as proof of collateral.** The order says which NFT was deposited. It doesn't say
that the NFT is still there. The flag that says so exists, and other `XNFT` functions use it, but the loan check never
reads it.

### The fake `xToken` is not the cause

The attacker deposited through `pledgeAndBorrow`, which deposits an NFT and borrows in one call. They passed the address
of their own contract as the pool, so the "borrow" did nothing. Accepting any address there is bad practice, but the
attack doesn't need it. `XNFT` also has a plain `pledge()` function that deposits without borrowing. Our test uses
`pledge()`, then `withdrawNFT()`, then borrows 36 ETH against the empty order.

The price was honest too: 91.99 ETH was a normal price for this NFT.

---

## Preconditions

- One NFT from a collection that XCarnival accepts.
- ETH in the pool. It held 3,014.42 ETH at this block.
- No flash loan and no price manipulation.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Result | Trace |
|---|---|---|---|
| 1 | Helper 1 calls `pledgeAndBorrow` with a fake pool and amount 0 | order 11 is created, no debt | [output.txt:1651-1654](output.txt) |
| 2 | Helper 1 calls `withdrawNFT(11)`; its debt is 0 | BAYC #5110 is returned | [output.txt:1668-1673](output.txt) |
| 3 | The order is marked as withdrawn | `isWithdraw`: 0 → 1 | [output.txt:1689](output.txt) |
| 4 | Steps 1–3 are repeated with 32 more helpers | orders 12 to 43, all empty | — |
| 5 | Helper 1 calls `XToken.borrow(11, …, 36 ETH)` | `borrowAllowed` approves it | [output.txt:5294-5319](output.txt) |
| 6 | The pool pays | +36 ETH | [output.txt:5352](output.txt) |
| 7 | Steps 5–6 are repeated for the other 32 orders | the last loan is on order 43 | [output.txt:7467](output.txt) |
| 8 | **Total** | **1,188 ETH** | [output.txt:1569](output.txt) |

The pool now has 33 loans of 36 ETH and no NFT behind any of them. The attacker has no reason to repay.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker's helper
    participant X as XNFT vault
    participant T as ETH pool
    participant C as P2Controller

    A->>X: deposit BAYC 5110
    Note over X: order 11 created
    A->>X: withdrawNFT(11)
    X-->>A: BAYC 5110
    Note over X: order 11 stays<br/>isWithdraw = true
    rect rgb(255,235,238)
    A->>T: borrow 36 ETH against order 11
    T->>C: borrowAllowed(order 11)?
    Note over C: order exists, right owner<br/>price 91.99 ETH<br/>isWithdraw is never read
    C-->>T: allowed
    T-->>A: 36 ETH
    end
    Note over A,T: repeated for 33 orders<br/>with the same NFT
```

### What the loan check looks at

```mermaid
flowchart TD
    A["borrow against order 11"] --> B{"order exists?"}
    B -->|"yes"| C{"borrower owns the order?"}
    C -->|"yes"| D{"not liquidated?"}
    D -->|"yes"| E{"36 ETH within the limit<br/>for a 91.99 ETH NFT?"}
    E -->|"yes"| F["pay 36 ETH"]
    D -.->|"missing check"| G{"is the NFT still in the vault?"}
    G -.->|"no"| H["reject"]

    style F fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style G fill:#fff3e0,stroke:#ef6c00,stroke-width:2px
    style H fill:#c8e6c9,stroke:#2e7d32
```

---

## Why each magic number

- **`5110`:** the ID of the Bored Ape. One NFT is enough, because it comes back after every deposit.
- **`721`:** tells `XNFT` that the token is a standard ERC-721 NFT.
- **`0xA04EC236…2304`:** the attacker's fake pool. Its `borrow` function does nothing.
- **`0`:** the amount in the fake loan, so no debt is recorded.
- **`36 ether`:** below the limit for an NFT priced at 91.99 ETH.
- **`33`:** the number of helpers in this reproduction. The real attack took more.

---

## Remediation

1. **Check that the collateral is still there before every loan.** Read `isWithdraw`, or ask the NFT contract whether the
   vault still owns the token. This one check stops the attack.
2. **Close an order when its collateral leaves.** If the order is deleted, no other function can use it by mistake.
3. **Accept only listed pools in `pledgeAndBorrow`.** It wouldn't have stopped this attack, but a user should not be able
   to choose the contract that the vault calls.
4. **Test the order of actions.** Deposit, withdraw, then borrow must fail.

---

## Fix

**Refuse to borrow against an order whose NFT has been withdrawn.** `P2Controller.borrowAllowed`
now reads the order's `isWithdraw` flag from `XNFT.allOrders` (the public getter `XNFT` already
has) and reverts with `order has been withdrawn`. The `IXNFT` interface gains that getter's
declaration. Nothing else changes: no storage, constructor or external-interface change, and the
repay and liquidation paths are untouched. `XNFT` itself is not modified.

```diff
         require(poolStates[xToken].isListed, "token not listed");
 
         orderAllowed(orderId, borrower);
+        {
+            (, , , , bool _isWithdraw) = xNFT.allOrders(orderId);
+            require(!_isWithdraw, "order has been withdrawn");
+        }
 
         (address _collection , , ) = xNFT.getOrderDetail(orderId);
```

```diff
     function getOrderDetail(uint256 orderId) external view returns(address collection, uint256 tokenId, address pledger);
+    function allOrders(uint256 orderId) external view returns(address pledger, address collection, uint256 tokenId, uint256 nftType, bool isWithdraw);
     function isOrderLiquidated(uint256 orderId) external view returns(bool);
```

(The block scope keeps `_isWithdraw` off the stack for the rest of `borrowAllowed`, which
otherwise hits "Stack too deep" under the original compiler settings.)

**Why it stops the exploit.** The attack still creates its 33 orders: the fake `xToken` still
lets `pledgeAndBorrow` record a zero-debt order, and `withdrawNFT` still hands BAYC #5110 back
and sets `isWithdraw = true`. The step that pays out is the later real `XToken.borrow(orderId, …,
36 ether)`, and that now fails in `borrowAllowed` because the order's NFT has left the vault. All
33 borrows revert with `order has been withdrawn`: the attacker gets 0 ETH and the pool keeps its
3,014.42 ETH, against 1,188 ETH drained on the original code. Validating the `xToken` argument
alone would not be enough: the patch test shows that on the original code a plain `pledge()` plus
`withdrawNFT()` leaves the same borrowable order (36 ETH borrowed, NFT kept), and the patched
controller blocks that path too.

**Provenance.** SlowMist's
[analysis](https://slowmist.medium.com/xcarnival-nft-lending-protocol-vulnerability-analysis-583474cede61)
names the cause: `borrowAllowed` and `orderAllowed` never look at `_order.isWithdraw`, so a
withdrawn order still backs a loan (PeckShield and BlockSec describe the same flaw). XCarnival's
response was operational: it paused the contracts and negotiated the return of 1,467 ETH. No
fixed code is published, and the `XNFT`, `XToken` and `P2Controller` proxies still point at the
exploited implementations (EIP-1967 slots read on mainnet). The
code change here is ours: the missing `isWithdraw` check, placed only in `borrowAllowed` (the one
function that creates new debt) rather than in `orderAllowed`, which the repay and liquidation
paths also use.

**Verified with Foundry.** The patched sources
([patch/src/contracts/P2Controller.sol](patch/src/contracts/P2Controller.sol),
[patch/src/contracts/interface/IXNFT.sol](patch/src/contracts/interface/IXNFT.sol)) compile with
the on-chain contract's exact settings (solc 0.8.2, optimizer 200 runs; the original source
reproduces the deployed bytecode) and are etched over the `P2Controller` implementation
`0x34ca…8b85` that the controller proxy delegatecalls into
([patch/runtime/](patch/runtime/0x34ca24ddcdaf00105a3bf10ba5aae67953178b85.hex)).
[test/XCarnival_patch.sol](test/XCarnival_patch.sol) runs the attack against both versions at the
PoC's fork block (each pledge and borrow is its own call, because one call holding all 33
iterations runs out of the fork's 30M block gas):

```bash
_shared/run_poc.sh 2022-06-XCarnival_exp --match-path test/XCarnival_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_ghostOrdersDrainPool` (control, original code) | PASS: 33 ghost orders borrow 36 ETH each; attacker 1,188 ETH, pool loses 1,188 ETH, attacker keeps BAYC #5110 |
| `test_vulnerable_plainPledgeGhostOrderBorrows` (control, original code) | PASS: `pledge()` + `withdrawNFT()` without the fake `xToken`, then 36 ETH borrowed against the withdrawn order |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: all 33 borrows revert with `order has been withdrawn`; attacker 0 ETH; pool 3,014.42 ETH before and after; `totalBorrows` unchanged |
| `test_patched_withdrawnPlainPledgeCannotBorrow` (patched code) | PASS: the plain-pledge ghost order is refused too |
| `test_patched_pledgeBorrowRepayWithdrawStillWorks` (functionality) | PASS: `pledgeAndBorrow` with the real pool borrows 10 ETH, a top-up borrow of 1 ETH works, `withdrawNFT` is refused while in debt, repay clears the debt, the NFT is returned, the pool ends with its starting cash, and the withdrawn order cannot borrow again |

The DeFiHackLabs test `test/XCarnival_exp.sol` currently fails on its own with a `CreateCollision`
when it deploys its first `payloadContract` (the fork state already has code at that address);
the patch test deploys its attack contract with CREATE2 to avoid it.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed controller. "Go to the fix" jumps to the new `require` in
`borrowAllowed`, where the first 36 ETH borrow reverts and unwinds the whole attack.

---

## How to reproduce

The PoC runs offline against a local Anvil snapshot pinned to the attack block (no public RPC needed):

```bash
_shared/run_poc.sh 2022-06-XCarnival_exp --mt testExploit -vvvvv
```

- The test forks via `createSelectFork("http://127.0.0.1:8545", 15_028_846)` — the fork is served from the
  bundled `anvil_state.json` by the shared harness; no external archive RPC is required.
- `evm_version = "cancun"` in `foundry.toml`; the PoC itself is Solidity `^0.8.10` and compiles with the
  harness's Solc 0.8.34.
- Result: `[PASS] testExploit()` with `Attacker Contract ETH Balance: 1188.000000000000000000`.

Expected tail ([output.txt:1561-1569](output.txt), [output.txt end](output.txt)):

```
Ran 1 test for test/XCarnival_exp.sol:mainAttackContract
[PASS] testExploit() (gas: 74051238)
Logs:
  [*] Attacker Contract ETH Balance: 0.000000000000000000
  	Attacker send BAYC#5110 to Attack Contract...
  [Exploit] Making pledged record...
  [Exploit] Dumping ETH from borrow...
  [*] Exploit Execution Completed!
  [*] Attacker Contract ETH Balance: 1188.000000000000000000

...

Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 165.74s (161.67s CPU time)
```

---

*Reference: PeckShield alert — https://twitter.com/peckshield/status/1541047171453034501 ; BlockSec alert — https://twitter.com/BlockSecTeam/status/1541070850505723905 ; XCarnival official announcement — https://twitter.com/XCarnival_Lab/status/1541226298399653888 (XCarnival NFT-lending over-borrow, Ethereum mainnet, June 2022, ~3,087 ETH / ~$3.87M).*
