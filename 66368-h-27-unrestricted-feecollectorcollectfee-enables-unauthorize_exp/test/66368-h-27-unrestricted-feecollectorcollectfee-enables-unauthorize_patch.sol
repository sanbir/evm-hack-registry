// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FeeCollector.collectFee
// reverts with TargetNotCaller unless target == msg.sender, so the collector only ever
// spends the caller's own allowance. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/66368-h-27-unrestricted-feecollectorcollectfee-enables-unauthorize.sol";

/// A minimal lending-pool stand-in that charges the insurance fee the way the audit
/// recommends: it pulls the fee from the borrower itself (as _collectLendingFee does),
/// then pays it to the collector from its own balance.
contract FeePayingPool {
    MockUSDC public immutable token;
    FeeCollector public immutable collector;

    constructor(MockUSDC token_, FeeCollector collector_) {
        token = token_;
        collector = collector_;
    }

    function borrowWithInsurance(uint256 insuranceFee) external {
        token.transferFrom(msg.sender, address(this), insuranceFee);
        token.approve(address(collector), insuranceFee);
        collector.collectFee(address(token), address(this), insuranceFee, keccak256("INSURANCE_FEE"));
    }
}

contract Borrower {
    function approve(MockUSDC token, address spender, uint256 amount) external {
        token.approve(spender, amount);
    }

    function borrow(FeePayingPool pool, uint256 fee) external {
        pool.borrowWithInsurance(fee);
    }
}

// Patch verification for finding 66368 (Pashov H-27, unrestricted FeeCollector.collectFee).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/66368-h-27-unrestricted-feecollectorcollectfee-enables-unauthorize_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66368PatchTest is Test {
    /// Same attack, patched collector: collectFee with the victim as target reverts, so the
    /// victim keeps the 1000 USDC and the allowance they granted.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockUSDC token = e.token();
        FeeCollector collector = e.collector();
        address victim = address(e.victim());

        vm.expectRevert(FeeCollector.TargetNotCaller.selector);
        e.run();

        // run() reverted as a whole: nothing moved.
        assertEq(token.balanceOf(victim), 0, "victim was never funded (run rolled back)");
        assertEq(token.balanceOf(address(collector)), 0, "collector took nothing");
        assertEq(collector.collected(address(token)), 0, "no fee booked");

        // Replay the attack's state up to the pull and check the victim keeps everything.
        bytes32 insurance = keccak256("INSURANCE_FEE");
        collector.support(address(token), insurance);
        token.mint(victim, 1000 ether);
        Victim(victim).approveInsurance(token, address(collector), 1000 ether);

        vm.prank(address(0xBAD));
        vm.expectRevert(FeeCollector.TargetNotCaller.selector);
        collector.collectFee(address(token), victim, 1000 ether, insurance);

        assertEq(token.balanceOf(victim), 1000 ether, "victim keeps 1000 USDC");
        assertEq(token.balanceOf(address(collector)), 0, "collector holds nothing");
        assertEq(token.allowance(victim, address(collector)), 1000 ether, "allowance untouched");
    }

    /// The honest fee flow still works: the pool pulls the borrower's fee and pays it to the
    /// collector from its own balance; the borrower never approves the collector.
    function test_patched_poolPaysInsuranceFee() public {
        MockUSDC token = new MockUSDC();
        FeeCollector collector = new FeeCollector();
        bytes32 insurance = keccak256("INSURANCE_FEE");
        collector.support(address(token), insurance);
        FeePayingPool pool = new FeePayingPool(token, collector);

        Borrower borrower = new Borrower();
        token.mint(address(borrower), 1000 ether);
        borrower.approve(token, address(pool), 50 ether);
        borrower.borrow(pool, 50 ether);

        assertEq(token.balanceOf(address(borrower)), 950 ether, "borrower paid the 50 fee");
        assertEq(token.balanceOf(address(collector)), 50 ether, "collector received the fee");
        assertEq(collector.collected(address(token)), 50 ether, "fee booked");
        assertEq(token.allowance(address(borrower), address(collector)), 0, "no standing allowance to the collector");
        assertEq(token.balanceOf(address(pool)), 0, "pool passed the fee through");
    }

    /// A payer can still pay its own fee directly; the existing checks are unchanged.
    function test_patched_selfPaymentAndChecksStillWork() public {
        MockUSDC token = new MockUSDC();
        FeeCollector collector = new FeeCollector();
        bytes32 insurance = keccak256("INSURANCE_FEE");
        collector.support(address(token), insurance);

        token.mint(address(this), 10 ether);
        token.approve(address(collector), 10 ether);
        assertTrue(collector.collectFee(address(token), address(this), 10 ether, insurance), "self payment");
        assertEq(collector.collected(address(token)), 10 ether, "fee booked");

        vm.expectRevert(FeeCollector.InvalidFeeAmount.selector);
        collector.collectFee(address(token), address(this), 0, insurance);
        vm.expectRevert(FeeCollector.FeeTypeDoesNotExist.selector);
        collector.collectFee(address(token), address(this), 1, keccak256("NOPE"));
    }
}
