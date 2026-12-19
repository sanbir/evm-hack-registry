// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Basket.handleFees sets
// lastFee = block.timestamp before returning when totalSupply is 0, the mitigation
// Code4rena H-01 recommends. Everything else is the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/19837-h-01-wrong-fee-calculation-after-totalsupply-was-0-code4rena.sol";

// Patch verification for finding 19837 (stale lastFee after totalSupply hits 0).
// The control (the stale fee is minted on the original code) is the PoC's own test,
// test/19837-h-01-wrong-fee-calculation-after-totalsupply-was-0-code4rena_exp.sol.
//
// Run offline: forge test --offline -vv
contract StaleFeeCheckpointPatchTest is Test {
    address internal constant FEE_RECIPIENT = address(0xFEE);
    uint256 internal constant FEE_RATE = 100_000;
    uint256 internal constant INITIAL_SUPPLY = 1_000 ether;
    uint256 internal constant RESUPPLY = 100 ether;

    /// Same attack, patched basket: the first resupply checkpoints lastFee, the second
    /// mint in this block adds 0 fee tokens, and run() reverts on its stale-fee check.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Basket basket = e.basket();
        assertEq(basket.totalSupply(), INITIAL_SUPPLY, "setup supply");
        assertEq(basket.balanceOf(FEE_RECIPIENT), 0, "setup fees");
        assertEq(basket.balanceOf(address(e)), INITIAL_SUPPLY, "setup holder");
        assertEq(basket.lastFee(), 0, "setup checkpoint");

        vm.expectRevert(bytes("stale fee was not minted"));
        e.run();

        // The run was rolled back: still the constructed basket, no fee supply.
        assertEq(basket.balanceOf(FEE_RECIPIENT), 0, "no fee tokens");
        assertEq(basket.totalSupply(), INITIAL_SUPPLY, "supply undiluted");
        assertEq(basket.balanceOf(address(e)), INITIAL_SUPPLY, "holder intact");
        assertEq(basket.lastFee(), 0, "checkpoint unchanged by the revert");

        // The same burn, mint, mint sequence, sent by the holder. Vulnerable code mints
        // timeDiff * FEE_RATE (100_000 at Foundry's timestamp 1). The patch mints 0.
        vm.startPrank(address(e));
        basket.burn(INITIAL_SUPPLY);
        assertEq(basket.totalSupply(), 0, "burned to zero");
        basket.mint(RESUPPLY);
        assertEq(basket.balanceOf(FEE_RECIPIENT), 0, "first resupply mints no fee");
        assertEq(basket.lastFee(), block.timestamp, "empty interval checkpointed");
        assertEq(basket.totalSupply(), RESUPPLY, "first mint is exactly the deposit");

        basket.mint(RESUPPLY);
        assertEq(basket.balanceOf(FEE_RECIPIENT), 0, "second mint adds no stale fee");
        assertEq(basket.totalSupply(), RESUPPLY * 2, "supply is the two deposits");
        assertEq(basket.balanceOf(address(e)), RESUPPLY * 2, "holder has both deposits");
        assertEq(basket.lastFee(), block.timestamp, "checkpoint stays on this block");
        vm.stopPrank();
        console2.log("patched second-mint fees", basket.balanceOf(FEE_RECIPIENT));
        console2.log("patched second-mint supply", basket.totalSupply());
    }

    /// A live basket is still billed for elapsed time. A day with zero supply is not,
    /// and fees resume only for time after the basket has supply again.
    function test_patched_emptyIntervalIsNotBilled() public {
        Basket live = new Basket(address(this), INITIAL_SUPPLY, FEE_RATE, FEE_RECIPIENT);
        vm.warp(block.timestamp + 5);
        live.mint(1 ether);
        // Constructor left lastFee at 0 because timestamp 1 is under one day.
        // timeDiff is 6, so the fee is 6 * FEE_RATE.
        assertEq(live.balanceOf(FEE_RECIPIENT), 6 * FEE_RATE, "live supply billed");
        assertEq(live.lastFee(), block.timestamp, "live checkpoint");
        assertEq(live.totalSupply(), INITIAL_SUPPLY + 1 ether + 6 * FEE_RATE, "live supply");
        console2.log("live fee", live.balanceOf(FEE_RECIPIENT));

        Basket basket = new Basket(address(this), INITIAL_SUPPLY, FEE_RATE, FEE_RECIPIENT);
        basket.burn(INITIAL_SUPPLY);
        assertEq(basket.totalSupply(), 0, "empty");
        assertEq(basket.lastFee(), 0, "checkpoint still old");

        vm.warp(block.timestamp + 1 days);
        basket.mint(RESUPPLY);
        assertEq(basket.balanceOf(FEE_RECIPIENT), 0, "empty day minted no fees");
        assertEq(basket.totalSupply(), RESUPPLY, "resupply is exactly the mint");
        assertEq(basket.lastFee(), block.timestamp, "gap checkpointed");
        console2.log("fee after empty day", basket.balanceOf(FEE_RECIPIENT));

        vm.warp(block.timestamp + 10);
        basket.mint(50 ether);
        assertEq(basket.balanceOf(FEE_RECIPIENT), 10 * FEE_RATE, "ten live seconds");
        assertEq(basket.totalSupply(), RESUPPLY + 50 ether + 10 * FEE_RATE, "fees only for the live window");
        assertEq(basket.balanceOf(address(this)), RESUPPLY + 50 ether, "holder not diluted by the gap");
        assertEq(basket.lastFee(), block.timestamp, "checkpoint follows the live mint");
        console2.log("fee after ten live seconds", basket.balanceOf(FEE_RECIPIENT));
    }
}
