// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LiquidRon.totalAssets()
// subtracts operatorFeeAmount, the fix Liquid Ron shipped in commit c30c35b
// (OwlOfMoistness/liquid_ron). Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/50051-h-01-the-calculation-of-totalassets-could-be-wrong-if-operat.sol";

// Patch verification for finding 50051 (Liquid Ron H-01: totalAssets counts the operator fee).
// The control (the new depositor redeems less than previewed on the original code) is the
// PoC's own test, test/50051-h-01-the-calculation-of-totalassets-could-be-wrong-if-operat_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding50051PatchTest is Test {
    /// Same run, patched vault: once the 10 ETH fee is booked, totalAssets() reports 100 ETH,
    /// not 110, so the run's check that the fee is counted (`ta includes fee`) reverts and the
    /// whole run is rolled back. The full scenario is then replayed by hand: fetching the fee
    /// no longer moves totalAssets, and User2 redeems exactly what previewRedeem promised.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LiquidRon vault = e.vault();
        vm.deal(address(e), 250 ether);

        vm.expectRevert(bytes("ta includes fee"));
        e.run();

        // Rolled back: no deposits, no fee, nothing paid out.
        assertEq(address(vault).balance, 0, "vault untouched");
        assertEq(vault.totalSupply(), 0, "no shares");
        assertEq(address(e).balance, 250 ether, "exploit keeps its ETH");
        assertEq(e.loss(), 0, "no loss recorded");

        // Same steps as Exploit.run, without its bug-asserting checks.
        (uint256 expected, uint256 actual, uint256 opGot) = _scenario(e);
        console2.log("patched: user2 previewRedeem", expected);
        console2.log("patched: user2 redeemed     ", actual);
        assertEq(actual, expected, "user2 redeems exactly the preview: no loss from the fee fetch");
        assertEq(opGot, 10 ether, "operator still collects its 10 ETH fee");
    }

    /// The vault still works: the booked fee is not priced into shares, the operator can
    /// still fetch it without moving the share price, ordinary rewards still accrue to the
    /// depositor, and the vault empties cleanly (no fee stranded, none paid by depositors).
    function test_patched_feeFetchDoesNotMovePrice() public {
        Operator op = new Operator();
        LiquidRon vault = new LiquidRon(address(op));
        User u1 = new User(vault);
        vm.deal(address(this), 200 ether);

        u1.doDeposit{value: 100 ether}();
        assertEq(vault.balanceOf(address(u1)), 100 ether, "first deposit 1:1");
        assertEq(vault.totalAssets(), 100 ether, "no fee yet");

        // 10 ETH of rewards arrive and are all booked as operator fee: price unchanged.
        (bool ok,) = payable(address(vault)).call{value: 10 ether}("");
        assertTrue(ok);
        op.doHarvest(vault, 10 ether);
        assertEq(vault.totalAssets(), 100 ether, "fee excluded from totalAssets");
        assertEq(vault.previewRedeem(100 ether), 100 ether, "preview before fee fetch");

        op.doFetch(vault);
        assertEq(address(op).balance, 10 ether, "operator paid its fee");
        assertEq(vault.operatorFeeAmount(), 0, "fee cleared");
        assertEq(vault.totalAssets(), 100 ether, "fee fetch does not move totalAssets");
        assertEq(vault.previewRedeem(100 ether), 100 ether, "preview after fee fetch");

        // Ordinary (non-fee) rewards still go to the depositor.
        (ok,) = payable(address(vault)).call{value: 20 ether}("");
        assertTrue(ok);
        assertEq(vault.previewRedeem(100 ether), 120 ether, "yield accrues");

        u1.doRedeem(100 ether);
        assertEq(address(u1).balance, 120 ether, "principal + yield");
        assertEq(address(vault).balance, 0, "vault emptied, no stranded fee");
        assertEq(vault.totalSupply(), 0, "all shares burned");
    }

    function _scenario(Exploit e) internal returns (uint256 expected, uint256 actual, uint256 opGot) {
        LiquidRon vault = e.vault();
        User user1 = e.user1();
        User user2 = e.user2();
        Operator op = e.op();
        vm.deal(address(this), 210 ether);

        user1.doDeposit{value: 100 ether}();
        (bool ok,) = payable(address(vault)).call{value: 10 ether}("");
        assertTrue(ok);
        op.doHarvest(vault, 10 ether);
        assertEq(vault.totalAssets(), 100 ether, "fee booked, not counted");

        user2.doDeposit{value: 100 ether}();
        uint256 shares = vault.balanceOf(address(user2));
        expected = vault.previewRedeem(shares);

        uint256 taBefore = vault.totalAssets();
        op.doFetch(vault);
        opGot = address(op).balance;
        assertEq(vault.totalAssets(), taBefore, "fee fetch does not move totalAssets");

        uint256 before = address(user2).balance;
        user2.doRedeem(shares);
        actual = address(user2).balance - before;
    }
}
