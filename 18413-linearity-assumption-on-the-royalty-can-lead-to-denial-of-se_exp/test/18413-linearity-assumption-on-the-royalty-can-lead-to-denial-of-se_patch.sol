// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VeryFastRouter.quoteLinear
// subtracts the royalty the pair actually charges for this fill size instead of a constant
// 10 percent, as Cyfrin recommends. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the sale it runs.
import {
    Exploit,
    VeryFastRouter,
    LSSVMPair,
    Erc20
} from "../patch/src/test/18413-linearity-assumption-on-the-royalty-can-lead-to-denial-of-se.sol";

// Patch verification for finding 18413 (Sudoswap linear royalty assumption in the sell quote).
// The control (the 2-NFT sale reverts and the NFTs stay in the pair on the original code) is the
// PoC's own test, test/18413-linearity-assumption-on-the-royalty-can-lead-to-denial-of-se_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding18413PatchTest is Test {
    function _market() internal returns (Erc20 nft, Erc20 weth, LSSVMPair pair, VeryFastRouter router) {
        nft = new Erc20("Collection", "NFT", 0);
        weth = new Erc20("Ether", "WETH", 18);
        pair = new LSSVMPair(nft, weth);
        router = new VeryFastRouter(pair);
        weth.mint(address(pair), 1 ether);
    }

    /// Same run, patched router: the 2-NFT sale now goes through, so the exploit's
    /// `require(!sold)` fails and the run reverts; then the same sale, done by hand,
    /// pays the seller and leaves no NFTs in the pair.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Erc20 nft = e.nft();
        Erc20 weth = e.weth();
        LSSVMPair pair = e.pair();
        VeryFastRouter router = e.router();

        vm.expectRevert(bytes("sell succeeded"));
        e.run();

        // The quote for 2 NFTs is the 0.2 ETH the pair can pay, not the linear 0.9 ETH.
        assertEq(router.quoteLinear(2), 0.2 ether, "quote is the payable output");
        assertEq(router.quoteLinear(2), pair.actualOutput(2), "quote matches the pair");

        // The same sale as run(): escrow 2 NFTs in the pair, sell them through the router.
        (Erc20 nft2, Erc20 weth2, LSSVMPair pair2, VeryFastRouter router2) = _market();
        nft2.mint(address(this), 2);
        nft2.transfer(address(pair2), 2);
        bool sold = router2.trySell(address(this), 2);

        assertTrue(sold, "sale completes");
        assertEq(nft2.balanceOf(address(pair2)), 0, "no NFTs stuck in the pair");
        assertEq(weth2.balanceOf(address(this)), 0.2 ether, "seller paid 0.2 ETH");
        assertEq(weth2.balanceOf(address(pair2)), 0.8 ether, "royalty stays with the pair");

        // The reverted run left the exploit's market untouched.
        assertEq(nft.balanceOf(address(pair)), 0, "run rolled back");
        assertEq(weth.balanceOf(address(pair)), 1 ether, "pair weth");

        console2.log("patched quote for 2 NFTs");
        console2.log(router2.quoteLinear(2));
        console2.log("seller paid");
        console2.log(weth2.balanceOf(address(this)));
        console2.log("NFTs left in the pair");
        console2.log(nft2.balanceOf(address(pair2)));
    }

    /// The patched quote still prices a linear-royalty fill as before (1 NFT: 0.5 ETH minus
    /// 10 percent = 0.45 ETH) and that sale pays exactly the quote.
    function test_patched_linearRoyaltySaleStillPaysQuote() public {
        (Erc20 nft, Erc20 weth, LSSVMPair pair, VeryFastRouter router) = _market();
        assertEq(router.quoteLinear(1), 0.45 ether, "1 NFT: 0.5 ETH less 10 percent");

        nft.mint(address(this), 1);
        nft.transfer(address(pair), 1);
        uint256 paid = router.sell(address(this), 1);

        assertEq(paid, 0.45 ether, "paid the quote");
        assertEq(weth.balanceOf(address(this)), 0.45 ether, "seller weth");
        assertEq(nft.balanceOf(address(pair)), 0, "NFT left the pair");
        assertEq(nft.balanceOf(address(router)), 1, "NFT delivered");
    }
}
