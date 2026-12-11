// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Core.repay calls
// _addToken(msg.sender, CE_ID) in the branch that mints ceTokens from an overpayment,
// as Zokyo's recommendation asks. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/37520-minted-cetokens-not-added-to-users-list-if-minted-using-repa.sol";

// Patch verification for finding 37520 (Cedro Core.repay mints ceTokens off the user list).
// The control (the healthy borrower is liquidated on the original code) is the PoC's own test,
// test/37520-minted-cetokens-not-added-to-users-list-if-minted-using-repa_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding37520PatchTest is Test {
    /// Same run, patched Core: the overpaying repay lists the ceToken id, so the
    /// exploit's check that the id stayed unlisted fails and nothing is liquidated.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Coll coll = e.coll();
        Core core = e.core();
        address victim = address(e.victim());

        vm.expectRevert(bytes("ceToken id was listed"));
        e.run();

        // The run was rolled back: the liquidator holds no COLL, the borrower's
        // 100 COLL never left their wallet.
        assertEq(coll.balanceOf(address(e)), 0, "liquidator seized nothing");
        assertEq(coll.balanceOf(victim), 100 ether, "borrower keeps 100 COLL");
        assertEq(coll.balanceOf(address(core)), 0, "nothing escrowed");

        // Rebuild the same position step by step on the patched Core (deposit 100,
        // borrow 200, repay 250, borrow 120): health is 150 against 120 and the
        // liquidation reverts.
        Victim v = Victim(victim);
        v.approveAndDeposit(coll, core, 100 ether);
        v.borrow(core, 200 ether);
        v.repay(core, 250 ether);
        assertEq(core.balance(victim, 2), 50 ether, "50 ceTokens minted");
        assertEq(core.listed(victim), 2, "ceToken id listed");
        assertEq(core.listedId(victim, 1), 2, "second listed id is CE_ID");
        v.borrow(core, 120 ether);
        (uint256 seen, uint256 owed) = core.healthFactor(victim);
        assertEq(seen, 150 ether, "100 COLL + 50 ceTokens");
        assertEq(owed, 120 ether, "debt 120");

        vm.expectRevert(Core.Healthy.selector);
        core.liquidate(victim);
        assertEq(core.balance(victim, 1), 100 ether, "collateral still credited");
        assertEq(coll.balanceOf(address(core)), 100 ether, "COLL stays escrowed");
        assertEq(coll.balanceOf(address(this)), 0, "liquidator received nothing");
        console2.log("patched health collateral", seen);
        console2.log("patched debt", owed);
    }

    /// repay still clears debt exactly, mints only the excess, lists CE_ID once across
    /// repeated overpayments, and an exact or partial repay adds nothing to the list.
    function test_patched_repayListsCeTokenOnce() public {
        Coll coll = new Coll();
        Core core = new Core(coll);
        Victim v = new Victim();
        coll.mint(address(v), 100 ether);
        v.approveAndDeposit(coll, core, 100 ether);

        // Partial and exact repays: no excess, no ceTokens, list unchanged.
        v.borrow(core, 80 ether);
        v.repay(core, 30 ether);
        assertEq(core.debt(address(v)), 50 ether, "partial repay");
        v.repay(core, 50 ether);
        assertEq(core.debt(address(v)), 0, "exact repay");
        assertEq(core.balance(address(v), 2), 0, "no ceTokens without excess");
        assertEq(core.listed(address(v)), 1, "only the collateral id");

        // Two overpayments: both excesses minted, CE_ID listed once.
        v.borrow(core, 10 ether);
        v.repay(core, 15 ether);
        v.repay(core, 7 ether);
        assertEq(core.debt(address(v)), 0, "debt cleared");
        assertEq(core.balance(address(v), 2), 12 ether, "5 + 7 ceTokens");
        assertEq(core.listed(address(v)), 2, "CE_ID listed once");
        (uint256 seen,) = core.healthFactor(address(v));
        assertEq(seen, 112 ether, "100 COLL + 12 ceTokens");

        // A truly undercollateralised position is still liquidatable.
        v.borrow(core, 113 ether);
        core.liquidate(address(v));
        assertEq(coll.balanceOf(address(this)), 100 ether, "liquidation still works below 1:1");
        assertEq(core.debt(address(v)), 0, "debt cleared by liquidation");
    }
}
