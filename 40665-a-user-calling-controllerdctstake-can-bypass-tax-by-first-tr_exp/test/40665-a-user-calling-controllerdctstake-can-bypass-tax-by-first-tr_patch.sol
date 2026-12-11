// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Controller.dctStake computes
// the 1% tax from the controller's DCT balance (the balance _stake() locks) instead of the
// caller-supplied amount_, as Goat fixed it. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/40665-a-user-calling-controllerdctstake-can-bypass-tax-by-first-tr.sol";

// Patch verification for finding 40665 (Goat Tech, Controller.dctStake tax bypass).
// The control (the bypass works on the original code) is the PoC's own test,
// test/40665-a-user-calling-controllerdctstake-can-bypass-tax-by-first-tr_exp.sol.
//
// Run offline: forge test --offline -vv
contract Goat40665PatchTest is Test {
    address internal constant DEAD = address(0xdead);

    /// Same attack, patched controller: pre-fund 100 DCT, then dctStake(0, ...).
    /// The tax is now taken from the 100 DCT the controller holds, so 1 DCT is burned
    /// and the exploit's own check that nothing was burned reverts the run.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken dct = e.dct();
        MockToken dLocker = e.dLocker();
        Controller controller = e.controller();

        vm.expectRevert(bytes("harm not demonstrated: tax was burned"));
        e.run();

        // Rolled back: no tax-free position was minted, the attacker keeps its DCT.
        assertEq(dLocker.balanceOf(address(e)), 0, "no dLocker minted");
        assertEq(dct.balanceOf(address(e)), 100 ether, "attacker still holds its 100 DCT");
        assertEq(dct.balanceOf(address(controller)), 0, "controller holds nothing");

        // The same two steps, done directly against the patched controller: the
        // pre-funded 100 DCT pays the 1% tax like any honest stake.
        vm.startPrank(address(e));
        dct.transfer(address(controller), 100 ether);
        controller.dctStake(0, address(e), 60 days);
        vm.stopPrank();

        assertEq(dct.balanceOf(DEAD), 1 ether, "1 DCT burned");
        assertEq(dLocker.balanceOf(address(e)), 99 ether, "only 99 DCT locked");
        console2.log("patched pre-fund + dctStake(0): burned, locked");
        console2.log(dct.balanceOf(DEAD));
        console2.log(dLocker.balanceOf(address(e)));
    }

    /// The honest path is unchanged: dctStake(amount_, ...) pulls amount_, burns 1% of it
    /// and locks the rest, for any amount. (The PoC's reduced _stake() mints dLocker but
    /// leaves the DCT in the controller, so each case uses a fresh controller.)
    function test_patched_honestStakeStillPaysOnePercent() public {
        _honestStake(100 ether, 1 ether, 99 ether);
        _honestStake(50 ether, 0.5 ether, 49.5 ether);
        _honestStake(1234 ether, 12.34 ether, 1221.66 ether);
    }

    function _honestStake(uint256 amount, uint256 expectedTax, uint256 expectedLocked) internal {
        MockToken dct = new MockToken();
        MockToken dLocker = new MockToken();
        Controller controller = new Controller(dct, dLocker);
        address alice = address(0xA11CE);

        dct.mint(alice, amount);
        vm.startPrank(alice);
        dct.approve(address(controller), amount);
        controller.dctStake(amount, alice, 60 days);
        vm.stopPrank();

        assertEq(dct.balanceOf(DEAD), expectedTax, "1% burned");
        assertEq(dLocker.balanceOf(alice), expectedLocked, "99% locked");
        assertEq(dct.balanceOf(alice), 0, "all of amount_ pulled");
    }

    /// Splitting the stake does not help either: pre-funding part and passing the rest
    /// as amount_ is taxed on the whole balance the controller locks.
    function test_patched_partialPrefundIsTaxedInFull() public {
        MockToken dct = new MockToken();
        MockToken dLocker = new MockToken();
        Controller controller = new Controller(dct, dLocker);

        dct.mint(address(this), 100 ether);
        dct.transfer(address(controller), 60 ether);
        dct.approve(address(controller), 40 ether);
        controller.dctStake(40 ether, address(this), 60 days);

        assertEq(dct.balanceOf(DEAD), 1 ether, "1% of the full 100 burned");
        assertEq(dLocker.balanceOf(address(this)), 99 ether, "99 locked");
    }
}
