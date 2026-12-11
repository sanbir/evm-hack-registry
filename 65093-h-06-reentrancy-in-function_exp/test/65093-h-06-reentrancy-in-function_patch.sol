// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SubnetActor.leave() checks
// `bootstrapped` again after the genesis refund and only refunds the collateral if the
// subnet is still not bootstrapped; otherwise it takes the bootstrapped (queued) path.
// This is the fix IPC shipped in consensus-shipyard/ipc#1339. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/65093-h-06-reentrancy-in-function.sol";

// Patch verification for finding 65093 (Recall H-06, reentrancy in leave()).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/65093-h-06-reentrancy-in-function_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding65093PatchTest is Test {
    receive() external payable {}

    /// Same attack, patched SubnetActor: the re-entrant stake() still bootstraps the
    /// subnet, but leave() now sees it and does not refund the collateral, so the
    /// pending deposit stays funded and confirmDeposit (the bottom-up path) succeeds.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SubnetActor actor = e.actor();

        // 1. The exploit's own run(): its final check that the checkpoint halted fails.
        vm.expectRevert(bytes("checkpoint must halt"));
        e.run{value: 100 ether}();
        assertFalse(actor.bootstrapped(), "run rolled back");

        // 2. The same steps run() performs, one by one, to inspect the patched state.
        Gateway gateway = e.gateway();
        MaliciousValidator mal = e.mal();
        HelperValidator helper = e.helper();

        helper.join{value: 40 ether}();
        mal.joinAndPrefund{value: 2 wei}();
        uint256 need = 50 ether - actor.totalConfirmedCollateral();
        assertEq(need, 10 ether - 1, "remaining to threshold");
        (bool ok,) = address(mal).call{value: need + 1 wei}("");
        assertTrue(ok, "fund mal");
        mal.setParams(1 wei, need);

        mal.doLeave();

        // The re-entrant stake() still bootstrapped the subnet mid-leave...
        assertTrue(actor.bootstrapped(), "bootstrapped during leave");
        assertEq(gateway.stake(), 50 ether, "bootstrap moved 50 ETH to the gateway");
        // ...but leave() took the bootstrapped path: no post-bootstrap refund, so the
        // 1 wei restake that created the pending deposit is still in the SubnetActor.
        assertEq(actor.pendingDepositAmount(), 1 wei, "pending deposit");
        assertEq(address(actor).balance, 1 wei, "pending deposit still funded");
        assertEq(address(mal).balance, 1 wei, "mal got only its 1 wei genesis back");

        // The bottom-up confirmation now goes through.
        actor.confirmDeposit();
        assertFalse(actor.checkpointHalted(), "checkpoint not halted");
        assertEq(actor.pendingDepositAmount(), 0, "deposit confirmed");
        assertEq(gateway.stake(), 50 ether + 1 wei, "deposit moved to the gateway");
        assertEq(address(actor).balance, 0, "actor balance spent on addStake");
    }

    /// Pre-bootstrap leave still refunds the genesis balance and the collateral.
    function test_patched_leaveBeforeBootstrapRefunds() public {
        Gateway gateway = new Gateway();
        SubnetActor actor = new SubnetActor(address(gateway));

        actor.preFund{value: 1 ether}();
        actor.join{value: 10 ether}();
        assertEq(address(actor).balance, 11 ether, "funds held pre-bootstrap");

        uint256 before = address(this).balance;
        actor.leave();

        assertFalse(actor.bootstrapped(), "still not bootstrapped");
        assertEq(address(this).balance - before, 11 ether, "genesis + collateral refunded");
        assertEq(actor.collateral(address(this)), 0, "collateral cleared");
        assertEq(actor.genesisBalance(address(this)), 0, "genesis cleared");
        assertEq(actor.totalConfirmedCollateral(), 0, "confirmed collateral cleared");
        assertEq(address(actor).balance, 0, "nothing left behind");
    }

    /// Bootstrap, post-bootstrap stake + confirmDeposit, and a bootstrapped leave work.
    function test_patched_bootstrapStakeAndConfirmStillWork() public {
        Gateway gateway = new Gateway();
        SubnetActor actor = new SubnetActor(address(gateway));
        HelperValidator helper = new HelperValidator(actor);

        helper.join{value: 40 ether}();
        actor.join{value: 10 ether}();
        assertTrue(actor.bootstrapped(), "bootstrapped at 50 ETH");
        assertEq(gateway.stake(), 50 ether, "stake registered in gateway");

        actor.stake{value: 5 ether}();
        assertEq(actor.pendingDepositAmount(), 5 ether, "deposit pending");
        actor.confirmDeposit();
        assertEq(gateway.stake(), 55 ether, "deposit confirmed into gateway");
        assertFalse(actor.checkpointHalted(), "no halt");

        // Bootstrapped leave queues the withdrawal; no immediate refund.
        uint256 before = address(this).balance;
        actor.leave();
        assertEq(actor.collateral(address(this)), 0, "collateral queued for withdrawal");
        assertEq(address(this).balance, before, "no immediate refund after bootstrap");
    }
}
