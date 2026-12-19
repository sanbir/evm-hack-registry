// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Exchange.fillAskOrder
// caps the fill at the pool's listed orderAmount and requires msg.value == price * fill,
// the accounting H-03 asked for, adapted to the listed size this model stores.
// ExchangeFixed, the exploit, and the rest of the file are unchanged.
import "../patch/src/test/41367-h-03-orderamount-not-accounted-when-filling-pashov-audit-gro.sol";

// Patch verification for finding 41367 (fillAskOrder ignores the listed amount).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/41367-h-03-orderamount-not-accounted-when-filling-pashov-audit-gro_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41367PatchTest is Test {
    /// Same attack, patched router: amount 5 paid with 1 ETH reverts, so the pool
    /// keeps its 10 NFTs and receives no ETH.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.pool().orderAmount(), 2, "listed amount");
        assertEq(e.nft().balanceOf(address(e.pool())), 10, "pool starts with 10");

        vm.expectRevert(bytes("payment"));
        e.run{value: 1 ether}();

        assertEq(e.nft().balanceOf(address(e)), 0, "filler received nothing");
        assertEq(e.nft().balanceOf(address(e.pool())), 10, "pool kept its NFTs");
        assertEq(e.pool().filled(), 0, "nothing recorded as filled");
        assertEq(address(e.pool()).balance, 0, "pool received no ETH");
    }

    /// An exact listing fill charges price * amount. A request above the listing,
    /// paid for the cap, transfers only orderAmount.
    function test_patched_capsFillAndChargesUnitPrice() public {
        Nft nft = new Nft();
        OrderPool pool = new OrderPool(nft);
        Exchange router = new Exchange();
        nft.mint(address(pool), 10);

        router.fillAskOrder{value: 2 ether}(
            Exchange.FulfillOrder({orderPool: pool, nftId: 1, amount: 2, price: 1 ether})
        );
        assertEq(nft.balanceOf(address(this)), 2, "exact fill of the listing");
        assertEq(pool.filled(), 2, "pool recorded 2");
        assertEq(nft.balanceOf(address(pool)), 8, "unsold inventory stays");
        assertEq(address(pool).balance, 2 ether, "paid price times 2");

        router.fillAskOrder{value: 2 ether}(
            Exchange.FulfillOrder({orderPool: pool, nftId: 1, amount: 5, price: 1 ether})
        );
        assertEq(nft.balanceOf(address(this)), 4, "oversized request capped at 2");
        assertEq(pool.filled(), 2, "second fill also recorded the cap");
        assertEq(nft.balanceOf(address(pool)), 6, "three extra NFTs were not taken");
        assertEq(address(pool).balance, 4 ether, "paid another 2 ETH, not 5");
    }
}
