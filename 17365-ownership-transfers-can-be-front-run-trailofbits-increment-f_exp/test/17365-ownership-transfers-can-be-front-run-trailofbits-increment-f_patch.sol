// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PerpOwnable sets perp to its
// deployer in the constructor and transferPerpOwner is restricted to the current perp,
// the fix Increment shipped in its release of contracts/utils/PerpOwnable.sol. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/17365-ownership-transfers-can-be-front-run-trailofbits-increment-f.sol";

// Patch verification for finding 17365 (transferPerpOwner can be front-run).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/17365-ownership-transfers-can-be-front-run-trailofbits-increment-f_exp.sol.
//
// Run: forge test --offline -vv
contract Finding17365PatchTest is Test {
    address constant MARKET = 0x3333333333333333333333333333333333333333;

    /// Same attack, patched PerpOwnable: Eve's transferPerpOwner reverts, so run() reverts,
    /// perp stays with the deployer and nobody pulls the reserves.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        PerpOwnable book = e.book();
        Token token = e.token();
        assertEq(book.perp(), address(e), "setup: the deployer holds perp");

        vm.expectRevert(PerpOwnable.PerpOwnable_NotPerp.selector);
        e.run();

        assertEq(book.perp(), address(e), "perp still the deployer, not eve");
        assertTrue(book.perp() != address(e.eve()), "eve is not perp");
        assertEq(token.balanceOf(e.ATTACKER()), 0, "attacker received nothing");

        console2.log("perp is deployer", book.perp() == address(e) ? 1 : 0);
        console2.log("attacker UA", token.balanceOf(e.ATTACKER()));
    }

    /// With 1,000 UA already in the book, Eve can neither claim perp nor pull, and the
    /// reserves stay where they are.
    function test_patched_fundedBookStaysWithDeployer() public {
        Token token = new Token();
        PerpOwnable book = new PerpOwnable(token);
        Eve eve = new Eve();
        token.mint(address(book), 1000 ether);

        vm.expectRevert(PerpOwnable.PerpOwnable_NotPerp.selector);
        eve.take(book);
        vm.expectRevert(PerpOwnable.PerpOwnable_NotPerp.selector);
        eve.grab(book, address(eve), 1000 ether);

        assertEq(book.perp(), address(this), "deployer still perp");
        assertEq(token.balanceOf(address(book)), 1000 ether, "reserves intact");
        assertEq(token.balanceOf(address(eve)), 0, "eve got nothing");
    }

    /// The honest flow still works: the deployer hands perp to the market once, the market
    /// pulls the reserves, and perp cannot be moved again by the old deployer or Eve.
    function test_patched_deployerHandsPerpToMarket() public {
        Token token = new Token();
        PerpOwnable book = new PerpOwnable(token);
        Eve eve = new Eve();
        token.mint(address(book), 1000 ether);

        book.transferPerpOwner(MARKET);
        assertEq(book.perp(), MARKET, "market is perp");

        vm.prank(MARKET);
        book.pull(address(0xBEEF), 1000 ether);
        assertEq(token.balanceOf(address(0xBEEF)), 1000 ether, "market pulled the reserves");
        assertEq(token.balanceOf(address(book)), 0, "book emptied by the market");

        vm.expectRevert(PerpOwnable.PerpOwnable_NotPerp.selector);
        book.transferPerpOwner(address(this));
        vm.expectRevert(PerpOwnable.PerpOwnable_NotPerp.selector);
        eve.take(book);
        vm.expectRevert(PerpOwnable.PerpOwnable_TransferZeroAddress.selector);
        vm.prank(MARKET);
        book.transferPerpOwner(address(0));
        assertEq(book.perp(), MARKET, "perp unchanged");

        console2.log("market pulled", token.balanceOf(address(0xBEEF)));
    }
}
