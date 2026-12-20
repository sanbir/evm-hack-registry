// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): swapDragonXToVyperAndBurn
// sends 50 percent of the swapped VYPER to vyper.treasury() before burnVyper(), the
// allocation Shieldify recommended and the live VyperBoostBuyAndBurn performs.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and
// the run it performs.
import "../patch/src/test/44320-h-01-vyper-is-not-sent-to-the-treasury-in-buyandburnswapdrag.sol";

// Patch verification for finding 44320 (BuyAndBurn burns the VYPER that should go
// to the treasury). The control (the treasury receives 0 on the original code) is
// the PoC's own test,
// test/44320-h-01-vyper-is-not-sent-to-the-treasury-in-buyandburnswapdrag_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44320PatchTest is Test {
    /// Same run, patched BuyAndBurn: the treasury receives 50 VYPER, so the exploit's
    /// require(treasury == 0) reverts and the 92 VYPER burn does not stick.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token vyper = e.vyper();
        BuyAndBurn burner = e.burner();

        vm.expectRevert(bytes("treasury 0"));
        e.run();

        // The demonstration rolled back: no VYPER was minted or burned.
        assertEq(vyper.balanceOf(address(e.treasury())), 0, "run rolled back");
        assertEq(vyper.balanceOf(burner.DEAD()), 0, "nothing burned");
        assertEq(vyper.balanceOf(address(burner)), 0, "burner empty");

        // The same interval the exploit funds now pays the treasury its half.
        e.dragonX().mint(address(burner), 1000 ether);
        burner.seed(1000 ether);
        burner.swapDragonXToVyperAndBurn(type(uint32).max);
        assertEq(vyper.balanceOf(address(e.treasury())), 50 ether, "treasury 50");
        assertEq(vyper.balanceOf(address(e.liquidity())), 8 ether, "lp 8");
        assertEq(vyper.balanceOf(burner.DEAD()), 42 ether, "burned 42");
        assertEq(vyper.balanceOf(address(burner)), 0, "none left");
        console.log("patched treasury", vyper.balanceOf(address(e.treasury())));
        console.log("patched burned", vyper.balanceOf(burner.DEAD()));
    }

    /// An honest keeper call still pays the 1 percent DragonX incentive and splits
    /// the 100 VYPER swap into 8 liquidity, 50 treasury, and 42 burned.
    function test_patched_treasuryReceivesHalfAndRestIsBurned() public {
        Token dragonX = new Token("DragonX", "DRX", address(0));
        address treasury = address(0xBEEF);
        Token vyper = new Token("Vyper", "VYPER", treasury);
        address liquidity = address(0xCAFE);
        BuyAndBurn burner = new BuyAndBurn(dragonX, vyper, liquidity);

        dragonX.mint(address(burner), 1000 ether);
        burner.seed(1000 ether);

        uint256 callerBefore = dragonX.balanceOf(address(this));
        burner.swapDragonXToVyperAndBurn(type(uint32).max);

        assertEq(vyper.balanceOf(treasury), 50 ether, "treasury 50");
        assertEq(vyper.balanceOf(liquidity), 8 ether, "lp 8");
        assertEq(vyper.balanceOf(burner.DEAD()), 42 ether, "burned 42");
        assertEq(vyper.balanceOf(address(burner)), 0, "burner empty");
        assertEq(dragonX.balanceOf(address(this)) - callerBefore, 10 ether, "incentive 10");
        console.log("honest treasury", vyper.balanceOf(treasury));
        console.log("honest burned", vyper.balanceOf(burner.DEAD()));
    }
}
