// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff):
// LSSVMRouter.swapNFTsForSpecificNFTsThroughETH buys from the full budget
// (`outputAmount`, not `outputAmount - minOutput`), so _swapETHForSpecificNFTs
// refunds every unspent wei, and the slippage floor becomes a check on that
// refund: require(outputAmount >= minOutput). Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the swap it runs.
import "../patch/src/test/18411-specified-minoutput-will-remain-locked-in-lssvmrouterswapnft.sol";

// Patch verification for finding 18411 (minOutput locked in LSSVMRouter).
// The control (the swap strands minOutput on the original code) is the PoC's own
// test, test/18411-specified-minoutput-will-remain-locked-in-lssvmrouterswapnft_exp.sol.
//
// Run offline: forge test --offline -vv
contract MinOutputLockedPatchTest is Test {
    uint256 constant MSG_VALUE = 1 ether;
    uint256 constant MIN_OUTPUT = 0.79 ether;
    uint256 constant PRICE = 0.9 ether; // sale proceeds == buy cost in the PoC

    /// Same Exploit, same swap, patched router: nothing is stranded, so the PoC's own
    /// harm assertion `routerLocked == MIN_OUTPUT` fails and run() reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockWETH weth = e.weth();
        MockNFT nft = e.nft();
        LSSVMRouter router = e.router();

        vm.expectRevert(bytes("minOutput not locked in router"));
        e.run();

        // The revert rolled everything back; the router holds nothing either way.
        assertEq(weth.balanceOf(address(router)), 0, "router holds no WETH");
        assertEq(weth.balanceOf(address(e)), MSG_VALUE, "alice keeps her 1 WETH");
        assertEq(nft.ownerOf(e.SELL_ID()), address(e), "alice keeps NFT #1");
    }

    /// The exact swap from the PoC, done directly against the patched router with the
    /// same 0.79 minOutput: the user gets the NFT and the full 1.0 WETH surplus back,
    /// and the router ends with a zero balance.
    function test_patched_minOutputRefundedInFull() public {
        (MockWETH weth, MockNFT nft, LSSVMRouter router, LSSVMRouter.NFTsForSpecificNFTsTrade memory trade) =
            _scene();

        uint256 out = router.swapNFTsForSpecificNFTsThroughETH(trade, MIN_OUTPUT, address(this), address(this), MSG_VALUE);

        uint256 fairRefund = PRICE + MSG_VALUE - PRICE; // 1.0 WETH
        assertEq(nft.ownerOf(4), address(this), "bought NFT received");
        assertEq(weth.balanceOf(address(this)), fairRefund, "full surplus refunded");
        assertEq(out, fairRefund, "return value matches the ETH actually refunded");
        assertEq(weth.balanceOf(address(router)), 0, "nothing stranded in the router");

        emit log_named_decimal_uint("alice refund (patched)", weth.balanceOf(address(this)), 18);
        emit log_named_decimal_uint("router balance        ", weth.balanceOf(address(router)), 18);
    }

    /// The slippage floor still protects the user: a minOutput above the real surplus
    /// reverts the whole swap instead of silently under-refunding.
    function test_patched_minOutputAboveSurplusReverts() public {
        (MockWETH weth, MockNFT nft, LSSVMRouter router, LSSVMRouter.NFTsForSpecificNFTsTrade memory trade) =
            _scene();

        vm.expectRevert(bytes("outputAmount too low"));
        router.swapNFTsForSpecificNFTsThroughETH(trade, 1 ether + 1, address(this), address(this), MSG_VALUE);

        assertEq(weth.balanceOf(address(this)), MSG_VALUE, "user keeps the attached WETH");
        assertEq(nft.ownerOf(1), address(this), "user keeps NFT #1");
        assertEq(weth.balanceOf(address(router)), 0, "router holds nothing");
    }

    /// Same scene as the PoC: the pool holds NFT #4 and 100 WETH, the user holds NFT #1
    /// and 1 WETH; sell #1 for 0.9, buy #4 for 0.9.
    function _scene()
        internal
        returns (MockWETH weth, MockNFT nft, LSSVMRouter router, LSSVMRouter.NFTsForSpecificNFTsTrade memory trade)
    {
        weth = new MockWETH();
        nft = new MockNFT();
        MockPair pair = new MockPair(nft, weth, PRICE, PRICE);
        router = new LSSVMRouter(weth);

        nft.mint(address(pair), 4);
        weth.mint(address(pair), 100 ether);
        nft.mint(address(this), 1);
        weth.mint(address(this), MSG_VALUE);
        nft.setApprovalForAll(address(pair), true);
        weth.approve(address(router), type(uint256).max);

        uint256[] memory sellIds = new uint256[](1);
        sellIds[0] = 1;
        uint256[] memory buyIds = new uint256[](1);
        buyIds[0] = 4;
        LSSVMRouter.PairSwapSpecific[] memory nftToToken = new LSSVMRouter.PairSwapSpecific[](1);
        nftToToken[0] = LSSVMRouter.PairSwapSpecific({pair: pair, nftIds: sellIds});
        LSSVMRouter.PairSwapSpecific[] memory tokenToNFT = new LSSVMRouter.PairSwapSpecific[](1);
        tokenToNFT[0] = LSSVMRouter.PairSwapSpecific({pair: pair, nftIds: buyIds});
        trade = LSSVMRouter.NFTsForSpecificNFTsTrade({nftToTokenTrades: nftToToken, tokenToNFTTrades: tokenToNFT});
    }
}
