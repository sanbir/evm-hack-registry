// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Treasury.investInProjects
// requires msg.value == users.amount, and settleProjectOwnerFunds transfers the recorded
// investorInvestedAmountPerProjectInETH instead of users.amount, as Zokyo recommends.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run().
import "../patch/src/test/37615-incorrect-handling-of-investment-amounts-zokyo-none-devve-ma.sol";

// Patch verification for finding 37615 (Devve: recorded investment and ETH sent diverge).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/37615-incorrect-handling-of-investment-amounts-zokyo-none-devve-ma_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding37615PatchTest is Test {
    address internal constant OWNER = 0x2222222222222222222222222222222222222222;

    /// Same attack, patched Treasury: 40 ETH against a 10 ETH claim is rejected, so no
    /// mismatched investment is recorded and nothing is settled.
    function test_patched_exploitBlocked() public {
        vm.deal(address(this), 50 ether);
        Exploit e = new Exploit();
        Treasury treasury = e.treasury();

        vm.expectRevert(bytes("amount"));
        e.run{value: 40 ether}();

        assertEq(address(this).balance, 50 ether, "the 40 ETH came back with the revert");
        assertEq(address(treasury).balance, 0, "nothing stuck in the treasury");
        assertEq(OWNER.balance, 0, "owner was not paid a mismatched amount");
        assertEq(treasury.investorInvestedAmountPerProjectInETH(1, address(e)), 0, "no deposit recorded");
        assertEq(treasury.creditedAmount(1, address(e)), 0, "no credit recorded");
        assertEq(treasury.projectTotalCollectedInETH(1), 0, "project total unchanged");
        assertFalse(treasury.settled(), "not settled");
        console2.log("treasury balance after blocked run", address(treasury).balance);
    }

    /// An honest investor whose ETH matches the whitelist amount is recorded and the owner
    /// is settled the real invested ETH, leaving the treasury empty.
    function test_patched_matchedInvestmentIsSettledInFull() public {
        vm.deal(address(this), 50 ether);
        Treasury treasury = new Treasury();
        Whitelist memory users = Whitelist({
            userAddress: OWNER,
            projectId: 1,
            amount: 40 ether,
            inETH: true,
            platformFee: 0
        });
        treasury.investInProjects{value: 40 ether}(users);
        assertEq(treasury.creditedAmount(1, address(this)), 40 ether, "credited 40");
        assertEq(treasury.investorInvestedAmountPerProjectInETH(1, address(this)), 40 ether, "invested 40");

        treasury.settleProjectOwnerFunds(users);
        assertEq(OWNER.balance, 40 ether, "owner paid the real 40");
        assertEq(address(treasury).balance, 0, "treasury empty");
        assertEq(treasury.projectTotalCollectedInETH(1), 0, "project total settled");
        assertTrue(treasury.settled(), "settled");
    }

    /// Settlement pays the recorded ETH even if the settlement call carries a different
    /// users.amount, and a mismatch in the other direction (under-paying) is rejected too.
    function test_patched_settlementUsesRecordedAmount() public {
        vm.deal(address(this), 50 ether);
        Treasury treasury = new Treasury();
        Whitelist memory users = Whitelist({
            userAddress: OWNER,
            projectId: 1,
            amount: 40 ether,
            inETH: true,
            platformFee: 0
        });

        vm.expectRevert(bytes("amount"));
        treasury.investInProjects{value: 10 ether}(users); // under-paying is rejected as well

        treasury.investInProjects{value: 40 ether}(users);
        users.amount = 10 ether; // a settlement call claiming a different amount
        treasury.settleProjectOwnerFunds(users);
        assertEq(OWNER.balance, 40 ether, "owner paid the recorded 40, not the claimed 10");
        assertEq(address(treasury).balance, 0, "nothing left behind");
    }
}
