// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff), after Ammplify PR #38:
// the decomposer settles its residual with its caller through RFTLib.settle (pay, then
// tokenRequestCB), and NFTManager.tokenRequestCB forwards residuals coming from the
// decomposer to _currentTokenRequester, the user who called decomposeAndMint.
// Everything else is the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/63170-h-4-uncollected-fees-from-users-nft-position-are-stuck-in-nf.sol";

// Patch verification for finding 63170 (Ammplify H-4: uncollected fees stuck in NFTManager).
// The control (the fees are stranded on the original code) is the PoC's own test,
// test/63170-h-4-uncollected-fees-from-users-nft-position-are-stuck-in-nf_exp.sol.
//
// Run offline: forge test --offline -vv
contract UncollectedFeesPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    uint256 internal constant POSITION_ID = 42;
    uint256 internal constant FEE = 100 ether;

    /// Same run, patched code: the user receives the 100 + 100 fees, so the exploit's
    /// check that the user got nothing fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("user unexpectedly received fees"));
        e.run();

        // Nothing was recorded as stranded: the run was rolled back.
        assertEq(e.strandedFees(), 0, "no stranded fees recorded");
        assertEq(e.sinkMarkerBalance(), 0, "no LOCKED-FEES marked");
        assertEq(e.nftManagerAddr(), address(0), "run state rolled back");

        // The same scenario outside the reverting wrapper: the user gets the fees,
        // nothing stays in NFTManager.
        (MiniToken t0, MiniToken t1, NFTManager nft, User user) = _setup(FEE, FEE);
        user.doDecompose(nft, POSITION_ID);

        assertEq(t0.balanceOf(address(user)), FEE, "user receives fee0");
        assertEq(t1.balanceOf(address(user)), FEE, "user receives fee1");
        assertEq(t0.balanceOf(address(nft)), 0, "no fee0 stuck in NFTManager");
        assertEq(t1.balanceOf(address(nft)), 0, "no fee1 stuck in NFTManager");
        console2.log("user fee0 after decomposeAndMint", t0.balanceOf(address(user)));
        console2.log("user fee1 after decomposeAndMint", t1.balanceOf(address(user)));
        console2.log("NFTManager fee0+fee1 left", t0.balanceOf(address(nft)) + t1.balanceOf(address(nft)));
    }

    /// decomposeAndMint still mints the asset NFT to the caller and records the mapping,
    /// with or without uncollected fees (no residual -> no callback).
    function test_patched_decomposeAndMintStillMints() public {
        (MiniToken t0, MiniToken t1, NFTManager nft, User user) = _setup(FEE, 0);
        user.doDecompose(nft, POSITION_ID);

        assertEq(nft.ownerOf(0), address(user), "NFT 0 minted to the user");
        assertEq(nft.nftBalanceOf(address(user)), 1, "one NFT");
        assertEq(nft.assetToToken(1), 0, "asset 1 -> token 0");
        assertEq(nft.tokenToAsset(0), 1, "token 0 -> asset 1");
        assertEq(t0.balanceOf(address(user)), FEE, "fee0 forwarded");
        assertEq(t1.balanceOf(address(user)), 0, "no fee1 to forward");
        assertEq(t0.balanceOf(address(nft)) + t1.balanceOf(address(nft)), 0, "nothing stuck");

        // A position with no uncollected fees decomposes and mints as before.
        (MiniToken u0, MiniToken u1, NFTManager nft2, User user2) = _setup(0, 0);
        user2.doDecompose(nft2, POSITION_ID);
        assertEq(nft2.ownerOf(0), address(user2), "minted with no fees");
        assertEq(u0.balanceOf(address(user2)) + u1.balanceOf(address(user2)), 0, "no fees, nothing sent");
    }

    /// The new callback only accepts the decomposer: nobody else can make NFTManager pay out.
    function test_patched_callbackOnlyFromDecomposer() public {
        (MiniToken t0,, NFTManager nft,) = _setup(FEE, FEE);
        t0.mint(address(nft), 5 ether); // tokens that happen to sit in NFTManager

        address[] memory tokens = new address[](1);
        tokens[0] = address(t0);
        int256[] memory requests = new int256[](1);
        requests[0] = -5 ether;

        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("OnlyDecomposer"));
        nft.tokenRequestCB(tokens, requests, "");
        assertEq(t0.balanceOf(address(nft)), 5 ether, "NFTManager balance untouched");

        // A plain (non-RFTPayer) caller of the decomposer is still paid by transfer:
        // the unchanged NFTManagerFixed forwards it itself.
        MiniToken a = new MiniToken("A", "A");
        MiniToken b = new MiniToken("B", "B");
        Decomposer d = new Decomposer();
        NFTManagerFixed fixedNft = new NFTManagerFixed(address(d));
        d.setPositionFees(POSITION_ID, address(a), address(b), FEE, FEE);
        address alice = address(0xA11CE);
        vm.prank(alice);
        fixedNft.decomposeAndMint(POSITION_ID, false, 0, 0, "");
        assertEq(a.balanceOf(alice) + b.balanceOf(alice), 2 * FEE, "plain caller paid");
    }

    function _setup(uint256 fee0, uint256 fee1)
        internal
        returns (MiniToken t0, MiniToken t1, NFTManager nft, User user)
    {
        t0 = new MiniToken("Fee Token 0", "FEE0");
        t1 = new MiniToken("Fee Token 1", "FEE1");
        Decomposer decomposer = new Decomposer();
        nft = new NFTManager(address(decomposer));
        user = new User();
        decomposer.setPositionFees(POSITION_ID, address(t0), address(t1), fee0, fee1);
    }
}
