// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CToken.accrueInterest()
// returns the stored exchange rate on the same-block short-circuit instead of
// NO_ERROR (0), the first option of Hexens' remediation for FNG-15. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and its run().
import "../patch/src/test/62381-fng-15-cerc721-liquidation-will-always-revert-if-interest-st.sol";

// Patch verification for finding 62381 (Fungify FNG-15).
// The control (the liquidation is blocked on the original code) is the PoC's own test,
// test/62381-fng-15-cerc721-liquidation-will-always-revert-if-interest-st_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62381PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same attack, patched market: the liquidation after a same-block accrue now
    /// seizes the collateral, so run()'s `require(seized == 0)` fails and nothing is
    /// left unseized.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("liquidation paid"));
        e.run();
        // The whole run is rolled back: no market is left holding collateral, no UNSEIZED is marked.
        assertEq(address(e.market()), address(0), "run rolled back");
        assertEq(address(e.marker()), address(0), "no marker minted");

        // The same two calls on a patched market, step by step: accrue, then liquidate in the same block.
        CToken market = new CToken();
        assertEq(market.accrueInterest(), 2 ether, "first accrue returns the rate");
        assertEq(market.accrueInterest(), 2 ether, "same-block accrue returns the stored rate, not 0");
        uint256 seized = market.liquidate();
        assertEq(seized, 100 ether, "liquidation seizes the 100");
        assertEq(market.collateral(), 0, "no collateral left behind");
        assertEq(market.lastSeized(), 100 ether, "seize amount recorded");
    }

    /// A liquidation that is the first touch of the block works as before.
    function test_patched_firstLiquidationInBlockSeizes() public {
        CToken market = new CToken();
        uint256 seized = market.liquidate();
        assertEq(seized, 100 ether, "seized");
        assertEq(market.collateral(), 0, "collateral paid out");
        assertEq(market.accrualBlockNumber(), block.number, "block recorded");
    }

    /// accrueInterest still records the block once and returns the rate in later blocks.
    function test_patched_accrueStillTracksBlocks() public {
        CToken market = new CToken();
        assertEq(market.accrueInterest(), 2 ether, "first accrue");
        assertEq(market.accrualBlockNumber(), block.number, "block stored");
        assertEq(market.accrueInterest(), 2 ether, "same block");
        assertEq(market.accrualBlockNumber(), block.number, "block unchanged by short-circuit");
        vm.roll(block.number + 1);
        assertEq(market.accrueInterest(), 2 ether, "next block");
        assertEq(market.accrualBlockNumber(), block.number, "new block stored");
        assertEq(market.liquidate(), 100 ether, "liquidation after an accrue in the new block");
    }
}
