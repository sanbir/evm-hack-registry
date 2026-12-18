// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {RevampExploit, IRevamp, VULNERABLE_CONTRACT, FORK_BLOCK} from "./Revamp_exp.sol";

// Patch verification for the Revamp (BSC, Mar 2026) reward-cap drain.
//
// The fix (patch/fix.diff): withdraw() pays only accrued reward. Every contribution is
// already shared out to earlier contributors through accRewardPerShare, so it can no longer
// also be withdrawn as principal (`require(fromPrincipal == 0, "Principal funds rewards")`).
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-03-Revamp_exp --match-path test/Revamp_patch.sol -vv

interface IRevampFull is IRevamp {
    function claim() external;
    function claimFee() external view returns (uint256);
}

/// Minimal ERC-20 an honest project lists on Revamp for the functionality test.
contract HonestToken {
    string public constant name = "Honest";
    string public constant symbol = "HON";
    uint8 public constant decimals = 18;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract RevampPatchTest is Test {
    IRevampFull constant REVAMP = IRevampFull(VULNERABLE_CONTRACT);
    string constant PATCHED_RUNTIME = "patch/runtime/0x46280c1a2e17cfc151f50a885363408368bb163a.hex";
    // The fork state already has code at this test contract's first CREATE address (the
    // recorded run's exploit), so contracts are deployed with CREATE2.
    bytes32 constant SALT = bytes32(uint256(0x5245564d));

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", FORK_BLOCK);
        vm.label(VULNERABLE_CONTRACT, "Revamp");
    }

    function _applyPatch() internal {
        vm.etch(VULNERABLE_CONTRACT, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    receive() external payable {}

    /// Control: the unpatched contract is drained (same attack, same fork block).
    function test_vulnerable_exploitDrainsRevamp() public {
        uint256 revampBefore = VULNERABLE_CONTRACT.balance;
        uint256 before = address(this).balance;
        RevampExploit exploit = new RevampExploit{salt: SALT}(payable(address(this)));
        exploit.attack();
        uint256 profit = address(this).balance - before;
        emit log_named_decimal_uint("vulnerable: Revamp balance before", revampBefore, 18);
        emit log_named_decimal_uint("vulnerable: Revamp balance after", VULNERABLE_CONTRACT.balance, 18);
        emit log_named_decimal_uint("vulnerable: attacker profit", profit, 18);
        assertGt(profit, 2.9 ether, "vulnerable Revamp should be drained");
    }

    /// The patched contract: the same attack reverts and Revamp keeps its BNB.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 revampBefore = VULNERABLE_CONTRACT.balance;
        uint256 totalBefore = REVAMP.totalNativeContributed();
        uint256 before = address(this).balance;

        RevampExploit exploit = new RevampExploit{salt: SALT}(payable(address(this)));
        vm.expectRevert(bytes("Principal funds rewards"));
        exploit.attack();

        emit log_named_decimal_uint("patched: Revamp balance before", revampBefore, 18);
        emit log_named_decimal_uint("patched: Revamp balance after", VULNERABLE_CONTRACT.balance, 18);
        assertEq(VULNERABLE_CONTRACT.balance, revampBefore, "Revamp keeps its BNB");
        assertEq(REVAMP.totalNativeContributed(), totalBefore, "no contribution booked");
        assertEq(address(this).balance, before, "attacker gains nothing");
    }

    /// The patch keeps the scheme working: a later contribution pays the earlier contributor,
    /// who claims the reward; contributed principal stays in the pool.
    function test_patched_laterContributionPaysEarlierContributor() public {
        _applyPatch();
        address lister = makeAddr("lister");
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        HonestToken token = new HonestToken{salt: SALT}();
        token.mint(alice, 10 ether);
        token.mint(bob, 10 ether);
        vm.deal(lister, 1 ether);
        vm.deal(alice, 10 ether);
        vm.deal(bob, 10 ether);

        vm.startPrank(lister);
        REVAMP.listNewAsset{value: REVAMP.listingFee()}(address(token), 18, "");
        vm.stopPrank();

        vm.startPrank(alice);
        token.approve(address(REVAMP), type(uint256).max);
        REVAMP.revamp{value: 1 ether}(address(token), 1 ether, address(0));
        vm.stopPrank();
        (uint256 aliceContributed,,) = REVAMP.users(alice);
        assertGt(aliceContributed, 0, "alice's contribution booked");
        assertEq(REVAMP.pendingReward(alice), 0, "no reward before a later contribution");

        vm.startPrank(bob);
        token.approve(address(REVAMP), type(uint256).max);
        REVAMP.revamp{value: 5 ether}(address(token), 1 ether, address(0));
        vm.stopPrank();

        uint256 pending = REVAMP.pendingReward(alice);
        emit log_named_decimal_uint("alice pending reward after bob's contribution", pending, 18);
        assertGt(pending, REVAMP.claimFee(), "bob's contribution accrues reward to alice");

        uint256 aliceBefore = alice.balance;
        vm.prank(alice);
        REVAMP.claim();
        assertEq(alice.balance, aliceBefore + pending - REVAMP.claimFee(), "alice receives her reward");
        assertEq(REVAMP.pendingReward(alice), 0, "reward fully claimed");

        // Principal is no longer withdrawable: it already paid earlier contributors.
        vm.prank(bob);
        vm.expectRevert(bytes("Principal funds rewards"));
        REVAMP.withdraw(1 ether);
    }
}
