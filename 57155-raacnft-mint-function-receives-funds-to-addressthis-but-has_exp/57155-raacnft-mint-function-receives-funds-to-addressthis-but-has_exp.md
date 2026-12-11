# RAAC: minting an NFT locks the 5 crvUSD price inside the NFT contract

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57155-raacnft-mint-function-receives-funds-to-addressthis-but-has.md -->
<!-- date: 2025-02 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 5 crvUSD of the mint price stays in RAACNFT. The buyer is refunded only the 2 crvUSD overpayment |
| **Vulnerable contract** | `RAACNFT.mint` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-02 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Payment is pulled to `address(this)` and nothing can withdraw it |

## TL;DR

`mint` reads the house price, pulls `_amount` into the NFT contract, mints the token, and refunds only `_amount - price`. The contract has no transfer, approve, or sweep. A buyer who pays 7 crvUSD for a 5 crvUSD house gets 2 back. The 5 price is stuck. Sending the price to a receiver instead leaves the NFT balance at 0 and the receiver holding 5.

## Background

CodeHawks contest `2025-02-raac` (3–24 February 2025). The report is "RAACNFT mint function receives funds to address(this) but has no way of withdrawing them" by newspacexyz. The included test logs `Locked crvUSD balance: 5000000000000000000`.

## The vulnerable code

```solidity
function mint(uint256 _tokenId, uint256 _amount) public {
    uint256 price = raac_hp.tokenToHousePrice(_tokenId);
    if (price == 0) revert RAACNFT__HousePrice();
    if (price > _amount) revert RAACNFT__InsufficientFundsMint();
    // @> VULN: mint price is pulled to address(this) and nothing in the contract can withdraw or forward it
    token.safeTransferFrom(msg.sender, address(this), _amount);
    _safeMint(msg.sender, _tokenId);
    if (_amount > price) {
        uint256 refundAmount = _amount - price;
        token.safeTransfer(msg.sender, refundAmount);
    }
    emit NFTMinted(msg.sender, _tokenId, price);
}
```

`IRAACNFT` exposes `mint`, batch and URI setters, and views. It does not expose a token withdrawal.

## Root cause

The price is taken as custody of the NFT contract, and the only outbound transfer in `mint` is the refund of the overpayment. After that line the price has no path out.

## Preconditions

- House 2 is priced at 5 crvUSD.
- The buyer approves and pays 7 crvUSD.
- No other function on the NFT can move the token.

## Attack walkthrough

1. The oracle sets token 2's price to 5 crvUSD.
2. The buyer approves 7 and calls `mint(2, 7)`.
3. `safeTransferFrom` pulls 7 into the NFT contract.
4. The NFT is minted to the buyer.
5. The refund is `7 - 5 = 2`. The buyer holds 2. The contract holds 5.
6. The control pulls `price` straight to a receiver. The NFT balance is 0, the receiver holds 5, and the buyer still holds the unused 2.

## Diagrams

```mermaid
flowchart TD
    A["House 2 is priced at 5 crvUSD"] --> B["Buyer calls mint and pays 7"]
    B --> C["VULN safeTransferFrom pulls 7 into the NFT contract"]
    C --> D["Refund sends 2 back"]
    D --> E["5 crvUSD stays in the NFT and nothing can withdraw it"]
    B --> F["Control pulls the price to a receiver"]
    F --> G["Control NFT balance is 0 and the receiver holds 5"]
```

## Impact

Every mint locks that house's price in the NFT contract. In this run the locked amount is 5 crvUSD. The buyer receives the NFT and only the 2 crvUSD they overpaid. The control forwards the 5 and holds nothing.

## Remediation

`safeTransferFrom` the `price` to a receiver, and stop pulling the surplus into the contract. That is the first diff in the report. An owner `approve` is the alternative if a pull payment is required.

## Fix

**Pull only the house price, straight to a receiver.** `mint` transfers `price` from the buyer
to `RAAC_RECEIVER` instead of pulling the whole `_amount` to `address(this)` and refunding the
excess, so the refund branch goes away. `RAAC_RECEIVER` is a constant, so the storage layout and
the constructor are unchanged; `mint(uint256,uint256)` keeps its signature and both existing
checks, with `_amount` now the most the buyer agrees to pay.

```diff
         if (price > _amount) revert RAACNFT__InsufficientFundsMint();
-        // @> VULN: mint price is pulled to address(this) and nothing in the contract can withdraw or forward it
-        token.safeTransferFrom(msg.sender, address(this), _amount);
+        // FIX: pull only the price, straight to the receiver. Nothing stays on the NFT, so no refund is needed
+        token.safeTransferFrom(msg.sender, RAAC_RECEIVER, price);
         _safeMint(msg.sender, _tokenId);
-        if (_amount > price) {
-            uint256 refundAmount = _amount - price;
-            token.safeTransfer(msg.sender, refundAmount);
-        }
         emit NFTMinted(msg.sender, _tokenId, price);
     }
 
     function _safeMint(address to, uint256 tokenId) internal {
         ownerOf[tokenId] = to;
     }
+
+    // FIX: where mint payments go (the protocol treasury in a real deployment). A constant,
+    // so the storage layout and the two-argument constructor stay as they were.
+    address public constant RAAC_RECEIVER = address(0xBEEF);
 }
```

**Why it stops the exploit.** The harm is the 5 crvUSD price left on the NFT contract, which has
no function to move it. With the fix the NFT contract is never a recipient: the same mint of
house 2 (price 5, buyer allows 7) sends 5 crvUSD to the receiver and leaves the other 2 with the
buyer. The NFT holds 0, so the run's own check that 5 crvUSD is locked
(`require(locked == 5 ether, "locked")`) reverts with `locked`.

**Provenance.** The report's first recommendation: transfer the price from the buyer straight to
a receiver and drop the pull-to-self and refund. No RAAC fix commit is public. Two deviations
from the recommendation's diff: it declares `address public raacReceiver` but never sets it, and
it removes the `_amount` parameter. Here the receiver is a constant (the PoC's NFT is deployed by
the run with a two-argument constructor; a real deployment would set its treasury), and `_amount`
stays as the buyer's maximum price so the interface and the existing checks are unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57155-raacnft-mint-function-receives-funds-to-addressthis-but-has.sol](patch/src/test/57155-raacnft-mint-function-receives-funds-to-addressthis-but-has.sol);
[test/57155-raacnft-mint-function-receives-funds-to-addressthis-but-has_patch.sol](test/57155-raacnft-mint-function-receives-funds-to-addressthis-but-has_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_mint_price_locks_5_crvusd_in_the_nft` (control, original code) | PASS: 5 crvUSD locked on the NFT, buyer gets 2 back |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `locked`; the NFT holds 0 crvUSD |
| `test_patched_mintForwardsPriceToReceiver` (functionality) | PASS: NFT minted, receiver holds 5, buyer keeps 2, NFT holds 0; an exact 2 crvUSD mint of a second house brings the receiver to 7 |
| `test_patched_mintChecksUnchanged` (functionality) | PASS: unpriced house and an amount below the price still revert; nothing taken |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed NFT. "Go to the fix" stops on the transfer that now sends the price to
the receiver.

## How to reproduce

```bash
cd 57155-raacnft-mint-function-receives-funds-to-addressthis-but-has_exp
forge test -vv
```

`test_exploit_mint_price_locks_5_crvusd_in_the_nft` asserts 5 locked and 2 refunded. `test_control_price_is_forwarded_and_the_nft_holds_zero` asserts the receiver holds 5 and the NFT holds 0. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/57155-raacnft-mint-function-receives-funds-to-addressthis-but-has.md
- CodeHawks contest: https://codehawks.cyfrin.io/c/2025-02-raac
