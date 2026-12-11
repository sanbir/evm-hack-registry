// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OracleMaker.updatePrice keeps
// the first price stored in a block and ignores later updates in the same block, so a
// deposit and a withdraw in one transaction are priced by the same update. Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/32162-h-1-two-pyth-prices-can-be-used-in-the-same-transaction-to-a.sol";

// Patch verification for finding 32162 (two Pyth prices in one transaction).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/32162-h-1-two-pyth-prices-can-be-used-in-the-same-transaction-to-a_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding32162PatchTest is Test {
    /// Same attack, patched maker: the second updatePrice in the block is ignored, the share
    /// is withdrawn at price 100 for exactly the 100 deposited, and run()'s own check that it
    /// got 150 reverts with "out".
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        OracleMaker maker = e.maker();
        Asset token = e.token();

        vm.expectRevert(bytes("out"));
        e.run();

        // The reverted run left nothing behind.
        assertEq(token.balanceOf(address(e)), 100 ether, "attacker keeps only its 100");
        assertEq(maker.totalSupply(), 1 ether, "no shares minted");

        // Replay the same steps without run()'s assertions to show what the attacker now gets.
        token.mint(address(maker), 200 ether); // the same 200 reserve the PoC gives the maker
        token.mint(address(this), 100 ether);
        maker.updatePrice(100 ether, block.timestamp);
        uint256 shares = maker.deposit(100 ether);
        maker.updatePrice(200 ether, block.timestamp); // ignored: a price is already stored in this block
        assertEq(maker.price(), 100 ether, "second price in the block ignored");
        uint256 out = maker.withdraw(shares);

        console2.log("minted shares", shares);
        console2.log("withdrawn", out);

        assertEq(shares, 1 ether, "1 share at price 100");
        assertEq(out, 100 ether, "withdraws exactly the deposit");
        assertEq(token.balanceOf(address(this)), 100 ether, "no extra collateral");
        assertEq(token.balanceOf(address(maker)), 200 ether, "maker reserve intact");
    }

    /// Honest LP flow: one price per block, a deposit and a withdraw at that price return the
    /// deposit, and a new price is accepted in the next block.
    function test_patched_depositWithdrawAndNextBlockUpdate() public {
        Asset token = new Asset();
        OracleMaker maker = new OracleMaker(token);
        token.mint(address(maker), 200 ether);
        token.mint(address(this), 100 ether);

        maker.updatePrice(200 ether, block.timestamp);
        assertEq(maker.price(), 200 ether, "first price of the block stored");
        uint256 shares = maker.deposit(100 ether);
        assertEq(shares, 0.5 ether, "0.5 share at price 200");
        assertEq(maker.withdraw(shares), 100 ether, "withdraws the deposit");
        assertEq(token.balanceOf(address(this)), 100 ether, "LP made whole");

        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 12);
        maker.updatePrice(150 ether, block.timestamp);
        assertEq(maker.price(), 150 ether, "next block takes a new price");
        assertEq(maker.priceBlock(), block.number, "price block recorded");

        // The freshness checks are unchanged.
        vm.expectRevert(bytes("future"));
        maker.updatePrice(1 ether, block.timestamp + 1);
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 2 hours);
        vm.expectRevert(bytes("stale"));
        maker.updatePrice(1 ether, block.timestamp - 1 hours - 1);
    }
}
