// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BuyBurner.buy takes the
// minimum BEAM out from the buyer instead of deriving it from router.getAmountsOut on
// the current reserves (Pashov H-01 recommendation). The Exploit is unchanged apart
// from reaching the old one-argument buy through the IBuyBurnerV1 interface.
import "../patch/src/test/44430-h-01-manipulatable-oracle-and-breaking-slippage-protection-p.sol";

// Patch verification for finding 44430 (BuyBurner H-01, spot-price slippage floor).
// The control (the sandwich succeeds on the original code) is the PoC's own test,
// test/44430-h-01-manipulatable-oracle-and-breaking-slippage-protection-p_exp.sol.
//
// Run offline: forge test --offline -vv
contract BuyBurnerPatchTest is Test {
    uint256 constant SPEND = 100 ether;
    uint256 constant FRONTRUN = 10000 ether;

    /// Same attack, patched BuyBurner: the old one-argument buy, which set the floor from the
    /// skewed spot quote, no longer exists, so the sandwich's middle leg reverts and the whole
    /// run (including the frontrun swap) is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockToken weth = exploit.weth();
        MockToken beam = exploit.beam();
        address pair = address(exploit.pair());
        address burner = address(exploit.burner());

        vm.expectRevert(bytes(""));
        exploit.run();

        assertEq(exploit.profit(), 0, "no profit recorded");
        assertEq(weth.balanceOf(burner), SPEND, "protocol keeps its 100 WETH");
        assertEq(beam.balanceOf(burner), 0, "no dust fill");
        assertEq(weth.balanceOf(address(exploit)), FRONTRUN, "attacker WETH unchanged");
        assertEq(weth.balanceOf(pair), 1000 ether, "pool WETH unchanged");
        assertEq(beam.balanceOf(pair), 1000 ether, "pool BEAM unchanged");
    }

    /// The real-world sequence the fix is for: the buyer fixes minBeamOut from a fair quote
    /// before sending, an attacker frontruns with 10000 WETH, and the buy reverts on
    /// "slippage" instead of accepting 0.819 BEAM for 100 WETH.
    function test_patched_sandwichedBuyRevertsOnSlippage() public {
        Exploit exploit = new Exploit();
        MockToken weth = exploit.weth();
        MockToken beam = exploit.beam();
        Pair pair = exploit.pair();
        BuyBurner burner = exploit.burner();

        // Buyer's quote, taken before the frontrun (unmanipulated 1000/1000 pool).
        uint256 minBeamOut = burner._getAmountOutMin(SPEND);
        assertEq(minBeamOut, 89999999999999999999, "fair floor: 99% of 90.909 BEAM");

        // Attacker frontruns.
        address attacker = address(0xBEEF);
        weth.mint(attacker, FRONTRUN);
        vm.startPrank(attacker);
        weth.approve(address(pair), FRONTRUN);
        pair.swap(address(weth), FRONTRUN, attacker);
        vm.stopPrank();
        // What the protocol's 100 WETH would now buy: dust.
        assertEq(pair.getAmountOut(SPEND, weth.balanceOf(address(pair)), beam.balanceOf(address(pair))),
            819000819000819000, "skewed fill");

        vm.expectRevert(bytes("slippage"));
        burner.buy(SPEND, minBeamOut);

        assertEq(weth.balanceOf(address(burner)), SPEND, "protocol keeps its 100 WETH");
        assertEq(beam.balanceOf(address(burner)), 0, "no dust fill");
    }

    /// An honest buy at the fair price still works and receives the full quote.
    function test_patched_buyAtFairPriceStillWorks() public {
        Exploit exploit = new Exploit();
        MockToken weth = exploit.weth();
        MockToken beam = exploit.beam();
        BuyBurner burner = exploit.burner();

        uint256 minBeamOut = burner._getAmountOutMin(SPEND);
        burner.buy(SPEND, minBeamOut);

        assertEq(beam.balanceOf(address(burner)), 90909090909090909090, "BEAM bought at 1000/1000");
        assertGe(beam.balanceOf(address(burner)), minBeamOut, "floor respected");
        assertEq(weth.balanceOf(address(burner)), 0, "100 WETH spent");
    }
}
