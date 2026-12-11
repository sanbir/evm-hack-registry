// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CrossChainRouter.
// _executeLiquidationCore resolves the Chain A collateral lToken first and passes it
// to liquidateCalculateSeizeTokens, so seizeTokens is priced with the exchange rate of
// the lToken that is actually seized. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/58374-lend-wrong-l-token-seize-amount-in-liquidatecrosschain.sol";

// Patch verification for finding 58374 (liquidateCrossChain seizes with the Chain B rate).
// The control (the borrower is over-seized on the original code) is the PoC's own test,
// test/58374-lend-wrong-l-token-seize-amount-in-liquidatecrosschain_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58374PatchTest is Test {
    address internal constant BORROWED_ASSET = address(0xBEEF);
    address internal constant BORROWER = address(0xB0B);
    uint32 internal constant SRC_EID = 1;

    /// Same run, patched router: the seize is 275e18 (Chain A rate 0.4), not 550e18, so
    /// the exploit's check that the Chain B rate was used fails and the run is rolled back.
    /// Replaying the same liquidation outside the run seizes exactly the correct amount.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniLToken colA = e.collateralLTokenA();
        CrossChainRouter router = e.router();

        vm.expectRevert(bytes("seize calc did not use Chain B rate"));
        e.run();

        // Rolled back: nothing seized, nothing credited to the liquidator.
        assertEq(colA.balanceOf(address(e)), 0, "liquidator got nothing");
        assertEq(router.lastSeizeTokens(), 0, "no seize sent");

        // The same liquidation (same borrower position, same repay, same lTokenToSeize)
        // against the patched router: the borrower loses exactly the Chain A amount.
        colA.mint(BORROWER, 1000 ether);
        (, uint256 correct) = e.lendtroller()
            .liquidateCalculateSeizeTokens(address(e.borrowedLToken()), address(colA), 100 ether);
        router.liquidateCrossChain(BORROWER, 100 ether, SRC_EID, address(e.collateralLTokenB()), BORROWED_ASSET);

        uint256 borrowerLoss = 1000 ether - colA.balanceOf(BORROWER);
        emit log_named_uint("correct seize (Chain A rate)", correct);
        emit log_named_uint("patched seize", router.lastSeizeTokens());
        emit log_named_uint("borrower loss", borrowerLoss);
        emit log_named_uint("liquidator gain", colA.balanceOf(address(this)));

        assertEq(correct, 275 ether, "correct Chain A seize");
        assertEq(router.lastSeizeTokens(), 275 ether, "seize priced with Chain A rate");
        assertEq(router.lastDestlToken(), address(colA), "seized on Chain A lToken");
        assertEq(borrowerLoss, 275 ether, "borrower loses only the correct amount");
        assertEq(colA.balanceOf(address(this)), 275 ether, "liquidator gets 110e18 underlying at rate 0.4");
    }

    /// Honest liquidations through the patched router: the seize always matches the
    /// Chain A lToken's own rate, whichever way the two chains' rates diverge, and is
    /// unchanged when the rates agree.
    function test_patched_seizeFollowsChainARate() public {
        // Chain A rate below Chain B's: the old code under-seized (550e18); now 1100e18.
        (CrossChainRouter r1, MiniLToken a1, address b1) = _deploy(2e17, 1e17);
        a1.mint(BORROWER, 2000 ether);
        r1.liquidateCrossChain(BORROWER, 100 ether, SRC_EID, b1, BORROWED_ASSET);
        assertEq(r1.lastSeizeTokens(), 1100 ether, "110e18 underlying / 0.1");
        assertEq(a1.balanceOf(BORROWER), 900 ether, "borrower seized 1100e18");
        assertEq(a1.balanceOf(address(this)), 1100 ether, "liquidator credited");

        // Equal rates: same result as the original code (110e18 / 0.2 = 550e18).
        (CrossChainRouter r2, MiniLToken a2, address b2) = _deploy(2e17, 2e17);
        a2.mint(BORROWER, 1000 ether);
        r2.liquidateCrossChain(BORROWER, 100 ether, SRC_EID, b2, BORROWED_ASSET);
        assertEq(r2.lastSeizeTokens(), 550 ether, "unchanged when rates agree");
        assertEq(a2.balanceOf(BORROWER), 450 ether, "borrower seized 550e18");

        // Guards still hold.
        vm.prank(BORROWER);
        vm.expectRevert(bytes("Liquidator cannot be borrower"));
        r2.liquidateCrossChain(BORROWER, 100 ether, SRC_EID, b2, BORROWED_ASSET);
        vm.expectRevert(bytes("Repay amount cannot be zero"));
        r2.liquidateCrossChain(BORROWER, 0, SRC_EID, b2, BORROWED_ASSET);
    }

    function _deploy(uint256 rateB, uint256 rateA)
        internal
        returns (CrossChainRouter router, MiniLToken colA, address colB)
    {
        MiniOracle oracle = new MiniOracle();
        MiniLToken borrowed = new MiniLToken("lBORROW", 1e18);
        MiniLToken b = new MiniLToken("lCOL-B", rateB);
        colA = new MiniLToken("lCOL-A", rateA);
        Lendtroller lt = new Lendtroller(oracle, 1.1e18);
        LendStorage ls = new LendStorage();
        router = new CrossChainRouter(ls, address(lt));
        oracle.setPrice(address(borrowed), 1e18);
        oracle.setPrice(address(b), 1e18);
        oracle.setPrice(address(colA), 1e18);
        ls.setUnderlyingTolToken(BORROWED_ASSET, address(borrowed));
        ls.setCrossChainLTokenMap(address(b), SRC_EID, address(colA));
        colB = address(b);
    }
}
