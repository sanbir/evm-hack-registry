// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PredictionMarketV3ManagerCLOB
// .resolveMarket accepts only oracle outcomes 0 and 1 and reverts with
// "oracle: invalid outcome" on -1, the fix Myriad shipped in Polkamarkets commit 9169487.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/65418-oracle-void-outcome-leaves-predictionmarketv3managerclobvoid.sol";

// Patch verification for finding 65418 (oracle void outcome leaves voidedPayouts unset).
// The control (collateral is frozen on the original code) is the PoC's own test,
// test/65418-oracle-void-outcome-leaves-predictionmarketv3managerclobvoid_exp.sol.
//
// Run offline: forge test --offline -vv
contract OracleVoidPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant HOLDER = 0x1111111111111111111111111111111111111111;
    uint256 internal constant DEPOSIT = 1e18;

    /// Same run, patched manager: resolveMarket refuses the oracle's -1, so no market can
    /// end up resolved-as-void with voidedPayouts = [0, 0]. The run reverts and nothing is
    /// marked as locked. On the same state the market stays open for a proper admin void,
    /// after which the holder redeems the full deposit.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken marker = e.marker();
        MiniToken collateral = e.collateral();
        ConditionalTokens ct = e.conditionalTokens();

        vm.expectRevert(bytes("oracle: invalid outcome"));
        e.run();

        // The run was rolled back: no LOCKED-COLL marked, nothing stuck in ConditionalTokens.
        assertEq(marker.balanceOf(SINK), 0, "no locked collateral marked");
        assertEq(collateral.balanceOf(address(ct)), 0, "nothing frozen");

        // Rebuild the exploit's state step by step on the patched contracts.
        PredictionMarketV3ManagerCLOB manager = e.manager();
        MockMarketOracle oracle = e.oracle();
        oracle.setResult(-1, true);
        uint256 marketId = manager.createMarket(address(oracle), IERC20Like(address(collateral)));

        vm.startPrank(HOLDER);
        collateral.mint(HOLDER, DEPOSIT);
        collateral.approve(address(ct), DEPOSIT);
        ct.splitPosition(marketId, DEPOSIT);
        vm.stopPrank();
        assertEq(collateral.balanceOf(address(ct)), DEPOSIT, "deposit held");

        // The oracle's -1 is rejected: the market is NOT resolved, outcome still unresolved.
        vm.expectRevert(bytes("oracle: invalid outcome"));
        manager.resolveMarket(marketId);
        assertEq(manager.getMarketResolvedOutcome(marketId), -3, "still unresolved");

        // The void goes through adminVoidMarket, which sets payouts summing to 1e18.
        manager.adminVoidMarket(marketId, 0.5e18, 0.5e18);
        (uint256 p0, uint256 p1) = manager.getVoidedPayouts(marketId);
        assertEq(p0 + p1, 1e18, "payouts sum to 1e18");

        vm.prank(HOLDER);
        ct.redeemVoided(marketId);
        assertEq(collateral.balanceOf(HOLDER), DEPOSIT, "holder recovers the full deposit");
        assertEq(collateral.balanceOf(address(ct)), 0, "no collateral left frozen");
        console2.log("holder redeemed after admin void");
        console2.log(collateral.balanceOf(HOLDER));
    }

    /// The patched manager still resolves through the oracle for real outcomes 0 and 1,
    /// still rejects other values, and still refuses a second resolution.
    function test_patched_oracleYesNoStillResolve() public {
        MiniToken collateral = new MiniToken("Collateral", "COLL");
        PredictionMarketV3ManagerCLOB manager = new PredictionMarketV3ManagerCLOB();

        MockMarketOracle yes = new MockMarketOracle();
        yes.setResult(0, true);
        uint256 m0 = manager.createMarket(address(yes), IERC20Like(address(collateral)));
        assertEq(manager.resolveMarket(m0), 0, "YES resolves");
        assertEq(manager.getMarketResolvedOutcome(m0), 0, "stored YES");
        vm.expectRevert(bytes("resolved"));
        manager.resolveMarket(m0);

        MockMarketOracle no = new MockMarketOracle();
        no.setResult(1, true);
        uint256 m1 = manager.createMarket(address(no), IERC20Like(address(collateral)));
        assertEq(manager.resolveMarket(m1), 1, "NO resolves");
        assertEq(manager.getMarketResolvedOutcome(m1), 1, "stored NO");

        MockMarketOracle bad = new MockMarketOracle();
        bad.setResult(5, true);
        uint256 m2 = manager.createMarket(address(bad), IERC20Like(address(collateral)));
        vm.expectRevert(bytes("oracle: invalid outcome"));
        manager.resolveMarket(m2);

        MockMarketOracle pending = new MockMarketOracle();
        pending.setResult(0, false);
        uint256 m3 = manager.createMarket(address(pending), IERC20Like(address(collateral)));
        vm.expectRevert(bytes("oracle: not resolved"));
        manager.resolveMarket(m3);
    }
}
