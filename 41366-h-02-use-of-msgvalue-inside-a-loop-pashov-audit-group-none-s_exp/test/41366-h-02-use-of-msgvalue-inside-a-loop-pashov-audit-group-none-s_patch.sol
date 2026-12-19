// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched GachaMachine: batchCommitToMint spends spins * 1 ether from msg.value
// and forwards that amount once. GachaMachineFixed and Exploit are unchanged.
import {
    Exploit,
    FeeSink,
    GachaMachine
} from "../patch/src/test/41366-h-02-use-of-msgvalue-inside-a-loop-pashov-audit-group-none-s.sol";

// The control (one payment, two credits, escrow swept) is the PoC's own test,
// test/41366-h-02-use-of-msgvalue-inside-a-loop-pashov-audit-group-none-s_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41366PatchTest is Test {
    address internal constant VICTIM = 0x2222222222222222222222222222222222222222;

    /// Same Exploit.run(): 1 ETH escrow, then a 1 ETH batch of two spins.
    /// The patched machine credits one spin, so the run's check for two credits reverts
    /// and the fee sink is left with nothing.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("two credits"));
        e.run{value: 2 ether}();

        assertEq(e.machine().credits(address(e)), 0, "no tickets");
        assertEq(address(e.fee()).balance, 0, "fee took nothing");
        assertEq(e.machine().accounted(), 0, "nothing accounted");
        assertEq(e.machine().escrowOf(VICTIM), 0, "booking rolled back");
        assertEq(address(e.machine()).balance, 0, "machine empty");
        console2.log("reverted fee_wei", address(e.fee()).balance);
        console2.log("reverted credits", e.machine().credits(address(e)));
        console2.log("reverted escrow_wei", e.machine().escrowOf(VICTIM));
    }

    /// An underpaid batch buys only the rows the attached ETH covers. A fully paid
    /// batch buys every row. A direct commitToMint still forwards that call's value once.
    /// None of the three touches the next user's escrow. A non-controller still reverts.
    function test_patched_paidRowsKeepEscrow() public {
        FeeSink fee = new FeeSink();
        GachaMachine machine = new GachaMachine(address(fee));
        machine.setController(address(this));
        machine.escrowFor{value: 1 ether}(VICTIM);

        GachaMachine.MintData[] memory two = new GachaMachine.MintData[](2);
        two[0] = GachaMachine.MintData({collectionId: 1, spins: 1, minter: address(this)});
        two[1] = GachaMachine.MintData({collectionId: 1, spins: 1, minter: address(this)});

        vm.deal(address(0xBEEF), 1 ether);
        vm.expectRevert(GachaMachine.NotApproved.selector);
        vm.prank(address(0xBEEF));
        machine.batchCommitToMint{value: 1 ether}(two);

        machine.batchCommitToMint{value: 1 ether}(two);
        assertEq(machine.credits(address(this)), 1, "one credit for 1 ETH");
        assertEq(address(fee).balance, 1 ether, "fee received the payment once");
        assertEq(machine.accounted(), 1 ether, "msg.value counted once");
        assertEq(address(machine).balance, 1 ether, "victim escrow remains");
        assertEq(machine.escrowOf(VICTIM), 1 ether, "victim booking intact");

        machine.batchCommitToMint{value: 2 ether}(two);
        assertEq(machine.credits(address(this)), 3, "two more credits");
        assertEq(address(fee).balance, 3 ether, "fee received both rows");
        assertEq(machine.accounted(), 3 ether, "both rows accounted");
        assertEq(address(machine).balance, 1 ether, "escrow still there");
        assertEq(machine.escrowOf(VICTIM), 1 ether, "booking still intact");

        uint256 nonce = machine.commitToMint{value: 1 ether}(1, 1, address(this), "");
        assertEq(nonce, 4, "direct commit issues the next ticket");
        assertEq(machine.credits(address(this)), 4, "direct credit");
        assertEq(address(fee).balance, 4 ether, "direct fee");
        assertEq(machine.accounted(), 4 ether, "direct payment accounted");
        assertEq(address(machine).balance, 1 ether, "direct call left the escrow");

        console2.log("underpay credits", uint256(1));
        console2.log("after full batch credits", uint256(3));
        console2.log("after direct credits", machine.credits(address(this)));
        console2.log("escrow_wei", machine.escrowOf(VICTIM));
        console2.log("machine_balance_wei", address(machine).balance);
        console2.log("fee_wei", address(fee).balance);
    }
}
