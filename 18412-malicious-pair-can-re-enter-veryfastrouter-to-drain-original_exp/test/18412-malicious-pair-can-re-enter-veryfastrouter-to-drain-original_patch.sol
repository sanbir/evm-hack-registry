// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VeryFastRouter.swap() is
// `nonReentrant`, as Cyfrin recommended. Everything else is byte-for-byte the vulnerable
// file, including the EvilPair, the Attacker, the Victim and the Exploit that runs them.
import "../patch/src/test/18412-malicious-pair-can-re-enter-veryfastrouter-to-drain-original.sol";

/// A well-behaved ETH pair for the functionality test: fixed price per NFT, pays sellers,
/// charges buyers and returns any excess ETH to the router, like a real LSSVMPair does
/// when it is called by the router.
contract HonestPair {
    uint128 public constant PRICE = 1 ether;
    uint256 public nftsSold;
    uint256 public nftsBought;

    function spotPrice() external pure returns (uint128) {
        return PRICE;
    }

    function swapNFTsForToken(uint256[] calldata nftIds, uint256 minOut, address payable tokenRecipient, bool, address)
        external
        returns (uint256 out)
    {
        out = PRICE * nftIds.length;
        require(out >= minOut, "slippage");
        nftsBought += nftIds.length;
        (bool ok,) = tokenRecipient.call{value: out}("");
        require(ok, "pay seller");
    }

    function swapTokenForSpecificNFTs(uint256[] calldata nftIds, uint256 maxIn, address, bool, address)
        external
        payable
        returns (uint256 cost)
    {
        cost = PRICE * nftIds.length;
        require(cost <= maxIn && cost <= msg.value, "slippage");
        nftsSold += nftIds.length;
        (bool ok,) = msg.sender.call{value: msg.value - cost}("");
        require(ok, "refund excess");
    }

    receive() external payable {}
}

// Patch verification for finding 18412 (malicious pair re-enters VeryFastRouter.swap).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/18412-malicious-pair-can-re-enter-veryfastrouter-to-drain-original_exp.sol.
//
// Run offline: forge test --offline -vv
contract VeryFastRouterPatchTest is Test {
    uint256 constant STAKE = 100 ether;

    /// Same attack, patched router: EvilPair's re-entrant swap() reverts with REENTRANCY,
    /// which unwinds the victim's whole swap. Nobody loses or gains ETH.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Attacker attacker = exploit.attacker();
        Victim victim = exploit.victim();
        VeryFastRouter router = exploit.router();
        EvilPair pair = exploit.pair();
        vm.deal(address(this), STAKE);

        vm.expectRevert(bytes("REENTRANCY"));
        exploit.run{value: STAKE}();

        // The stake never left the caller; the attacker got nothing.
        assertEq(address(this).balance, STAKE, "stake returned to caller");
        assertEq(address(attacker).balance, 0, "attacker got nothing");
        assertEq(address(victim).balance, 0, "victim funding rolled back");
        assertEq(address(router).balance, 0, "router holds nothing");
        assertEq(address(pair).balance, 0, "malicious pair holds nothing");
    }

    /// The router still works for honest pairs: a recycled sell, a buy with excess ETH and
    /// the final refund all settle correctly, and the lock is released for the next call.
    function test_patched_honestSwapStillWorks() public {
        VeryFastRouter router = new VeryFastRouter();
        HonestPair pair = new HonestPair();
        vm.deal(address(pair), 10 ether); // the pair's ETH liquidity for buying NFTs

        address user = makeAddr("user");
        vm.deal(user, 5 ether);

        uint256[] memory sellIds = new uint256[](1);
        sellIds[0] = 7;
        uint256[] memory buyIds = new uint256[](2);
        buyIds[0] = 1;
        buyIds[1] = 2;

        VeryFastRouter.SellOrderWithPartialFill[] memory sells = new VeryFastRouter.SellOrderWithPartialFill[](1);
        sells[0] = VeryFastRouter.SellOrderWithPartialFill({
            pair: LSSVMPair(address(pair)),
            isETHSell: true,
            isERC721: true,
            nftIds: sellIds,
            expectedSpotPrice: 1 ether,
            minExpectedOutput: 1 ether
        });
        VeryFastRouter.BuyOrderWithPartialFill[] memory buys = new VeryFastRouter.BuyOrderWithPartialFill[](1);
        buys[0] = VeryFastRouter.BuyOrderWithPartialFill({
            pair: LSSVMPair(address(pair)),
            isERC721: true,
            nftIds: buyIds,
            maxInputAmount: 3 ether,
            ethAmount: 3 ether,
            expectedSpotPrice: 1 ether
        });
        VeryFastRouter.Order memory o = VeryFastRouter.Order({
            buyOrders: buys,
            sellOrders: sells,
            tokenRecipient: payable(user),
            nftRecipient: user,
            recycleETH: true
        });

        vm.prank(user);
        uint256[] memory results = router.swap{value: 5 ether}(o);

        assertEq(results[0], 1 ether, "sell output");
        assertEq(results[1], 2 ether, "buy input");
        // 5 sent + 1 from the sale - 2 for the two NFTs = 4 ETH refunded.
        assertEq(user.balance, 4 ether, "user refunded the unspent ETH");
        assertEq(address(router).balance, 0, "router keeps nothing");
        assertEq(address(pair).balance, 11 ether, "pair: 10 - 1 paid + 2 received");
        assertEq(pair.nftsBought(), 1, "one NFT sold to the pair");
        assertEq(pair.nftsSold(), 2, "two NFTs bought from the pair");

        // The lock was released: a second, plain buy goes through.
        VeryFastRouter.SellOrderWithPartialFill[] memory noSells = new VeryFastRouter.SellOrderWithPartialFill[](0);
        o.sellOrders = noSells;
        buys[0].nftIds = sellIds;
        buys[0].ethAmount = 1 ether;
        buys[0].maxInputAmount = 1 ether;
        o.buyOrders = buys;
        vm.prank(user);
        router.swap{value: 1 ether}(o);
        assertEq(user.balance, 3 ether, "second swap spent exactly 1 ETH");
        assertEq(pair.nftsSold(), 3, "third NFT bought");
    }

    receive() external payable {}
}
