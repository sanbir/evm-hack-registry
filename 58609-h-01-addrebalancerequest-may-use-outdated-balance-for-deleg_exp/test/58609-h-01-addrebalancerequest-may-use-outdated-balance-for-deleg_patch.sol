// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ValidatorManager remembers
// whether a rebalance request covers the validator's whole balance, and
// closeRebalanceRequest() re-reads the up-to-date balance at close: a full-balance
// request withdraws all of it, any request is capped at it. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/58609-h-01-addrebalancerequest-may-use-outdated-balance-for-deleg.sol";

// Patch verification for Kinetiq finding 58609 (H-01: rebalance request uses an
// outdated validator balance). The control (the stale close leaves 10e18 stuck on the
// original code) is the PoC's own test,
// test/58609-h-01-addrebalancerequest-may-use-outdated-balance-for-deleg_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58609PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant VALIDATOR = address(0xBEEF);

    /// Same run, patched manager: the full-deactivation close now retrieves the 10e18 of
    /// rewards too, so the PoC's own `require(retrieved == DELEGATED)` (the bug's
    /// signature) fails and nothing is recorded as stuck.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        StuckMarker marker = e.marker();

        vm.expectRevert(bytes("close did not use the stale stored amount"));
        e.run();

        assertEq(marker.balanceOf(SINK), 0, "nothing recorded as stuck");
        assertEq(e.stuck(), 0, "no stranded funds");
    }

    /// The exploit's sequence step by step on the patched manager: request the full
    /// 100e18, rewards bring the validator to 110e18, close retrieves all 110e18.
    function test_patched_fullCloseRetrievesAccruedRewards() public {
        (HYPE hype, StakingL1 l1, ValidatorManager vm_) = _setup(100 ether);

        vm_.addRebalanceRequest(VALIDATOR, 100 ether);
        l1.accrueReward(VALIDATOR, 10 ether);
        vm_.reportBalance(VALIDATOR, 110 ether);

        vm_.closeRebalanceRequest(VALIDATOR, address(this));

        assertEq(hype.balanceOf(address(this)), 110 ether, "all 110e18 retrieved");
        assertEq(l1.stakeOf(VALIDATOR), 0, "nothing left stuck on L1");
        assertEq(vm_.trackedBalance(VALIDATOR), 0, "tracked balance emptied");
        (, uint256 pending) = vm_.validatorRebalanceRequests(VALIDATOR);
        assertEq(pending, 0, "request cleared");

        // The validator can get a new request afterwards (the pending set was cleared).
        l1.accrueReward(VALIDATOR, 5 ether);
        vm_.reportBalance(VALIDATOR, 5 ether);
        vm_.addRebalanceRequest(VALIDATOR, 5 ether);
        vm_.closeRebalanceRequest(VALIDATOR, address(this));
        assertEq(hype.balanceOf(address(this)), 115 ether, "second close works");
    }

    /// A partial rebalance still withdraws exactly the requested amount; rewards stay
    /// delegated, as intended for a partial request.
    function test_patched_partialRequestWithdrawsRequestedAmount() public {
        (HYPE hype, StakingL1 l1, ValidatorManager vm_) = _setup(100 ether);

        vm_.addRebalanceRequest(VALIDATOR, 40 ether);
        l1.accrueReward(VALIDATOR, 10 ether);
        vm_.reportBalance(VALIDATOR, 110 ether);

        vm_.closeRebalanceRequest(VALIDATOR, address(this));

        assertEq(hype.balanceOf(address(this)), 40 ether, "exactly the requested 40e18");
        assertEq(l1.stakeOf(VALIDATOR), 70 ether, "rest stays delegated");
        assertEq(vm_.trackedBalance(VALIDATOR), 70 ether, "tracked balance in sync");
    }

    /// The symmetric case from the finding: the balance drops below the stored amount
    /// before close (slashing). The original close undelegates the stale 80e18 and
    /// reverts, freezing the request; the patched close withdraws what is there.
    function test_patched_slashedBalanceDoesNotFreezeRequest() public {
        (HYPE hype, StakingL1 l1, ValidatorManager vm_) = _setup(100 ether);

        vm_.addRebalanceRequest(VALIDATOR, 80 ether);
        // slash the live L1 stake to 70e18 (StakingL1.stakeOf is slot 1) and report it
        vm.store(address(l1), keccak256(abi.encode(VALIDATOR, uint256(1))), bytes32(uint256(70 ether)));
        assertEq(l1.stakeOf(VALIDATOR), 70 ether, "setup: slashed");
        vm_.reportBalance(VALIDATOR, 70 ether);

        vm_.closeRebalanceRequest(VALIDATOR, address(this));

        assertEq(hype.balanceOf(address(this)), 70 ether, "the 70e18 that is left is withdrawn");
        assertEq(l1.stakeOf(VALIDATOR), 0, "validator emptied");
        assertEq(vm_.trackedBalance(VALIDATOR), 0, "tracked balance in sync");
    }

    function _setup(uint256 delegated) internal returns (HYPE hype, StakingL1 l1, ValidatorManager vm_) {
        Exploit e = new Exploit();
        hype = e.hype();
        l1 = e.l1();
        vm_ = e.vuln();
        hype.mint(address(this), delegated);
        hype.approve(address(l1), type(uint256).max);
        l1.delegate(VALIDATOR, delegated);
        vm_.registerValidator(VALIDATOR, delegated);
        // the test contract plays the manager; start with an empty HYPE balance
        hype.transfer(address(0xdead), hype.balanceOf(address(this)));
    }
}
