// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched PoolGovernance26461 (patch/fix.diff): deleteOperators zeroes
// operatorRewards and transfers that amount to the pool, the fix Smoothly
// shipped in commit c2c445d. The Exploit and run() are unchanged.
import "../patch/src/test/26461-c-02-operator-can-still-claim-rewards-after-being-removed-fr.sol";

// Patch verification for finding 26461 (deleteOperators leaves operatorRewards).
// The control is the PoC's own test,
// test/26461-c-02-operator-can-still-claim-rewards-after-being-removed-fr_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding26461PatchTest is Test {
    uint256 internal constant N = 1000 ether;
    address internal constant POOL = 0x9999999999999999999999999999999999999999;

    /// Same run, patched governance: removal clears the 1000 ether, so the
    /// exploit's require that the books are still 1000 ether reverts with "left".
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("left"));
        e.run();

        // The token and the governance are created inside run(), so the revert
        // leaves the operator with nothing.
        assertEq(e.claimed(), 0, "no claim stored");
        assertEq(e.rewardsLeftOnBooks(), 0, "books not left at 1000");
        assertEq(address(e.rewards()), address(0), "token deploy rolled back");
        assertEq(e.poolGot(), 0, "control seizure rolled back");

        // The same removal, kept so the balances can be read: the pool receives
        // the 1000 ether and claim pays 0.
        Cash26461 rewards = new Cash26461();
        PoolGovernance26461 gov = new PoolGovernance26461(rewards);
        rewards.mint(address(gov), N);
        gov.addOperator(address(this), N);
        assertEq(gov.operatorRewards(address(this)), N, "accrued");

        gov.deleteOperators(address(this));
        assertFalse(gov.isOperator(address(this)), "removed");
        assertEq(gov.operatorRewards(address(this)), 0, "zeroed");
        assertEq(rewards.balanceOf(POOL), N, "pool received 1000");
        assertEq(rewards.balanceOf(address(gov)), 0, "governance emptied");
        uint256 paid = gov.claim(address(this));
        assertEq(paid, 0, "claim pays 0");
        assertEq(rewards.balanceOf(address(this)), 0, "operator got nothing");

        console2.log("patched claim");
        console2.log(paid);
        console2.log("pool balance");
        console2.log(rewards.balanceOf(POOL));
    }

    /// An operator who is still registered claims their rewards. Removing a
    /// different operator sends only that operator's balance to the pool.
    function test_patched_activeOperatorStillClaims() public {
        Cash26461 rewards = new Cash26461();
        PoolGovernance26461 gov = new PoolGovernance26461(rewards);
        rewards.mint(address(gov), N * 2);

        address honest = address(0xA11CE);
        address removed = address(0xB0B);
        gov.addOperator(honest, N);
        gov.addOperator(removed, N);

        uint256 honestPaid = gov.claim(honest);
        assertEq(honestPaid, N, "honest paid");
        assertEq(rewards.balanceOf(honest), N, "honest balance");
        assertTrue(gov.isOperator(honest), "honest stays an operator");
        assertEq(gov.operatorRewards(honest), 0, "honest books cleared by claim");
        assertEq(rewards.balanceOf(POOL), 0, "claim does not pay the pool");

        gov.deleteOperators(removed);
        assertFalse(gov.isOperator(removed), "removed");
        assertEq(gov.operatorRewards(removed), 0, "removed books");
        assertEq(rewards.balanceOf(POOL), N, "only the removed balance");
        assertEq(gov.claim(removed), 0, "removed claim pays 0");
        assertEq(rewards.balanceOf(removed), 0, "removed got nothing");
        assertEq(rewards.balanceOf(address(gov)), 0, "governance holds nothing");

        // Already claimed: removal transfers nothing more.
        gov.deleteOperators(honest);
        assertFalse(gov.isOperator(honest), "honest removed");
        assertEq(rewards.balanceOf(POOL), N, "no second transfer");

        // The existing seize path still pays the account it is given.
        Cash26461 rewardsC = new Cash26461();
        PoolGovernance26461 govC = new PoolGovernance26461(rewardsC);
        rewardsC.mint(address(govC), N);
        govC.addOperator(address(this), N);
        address sink = address(0x51);
        assertEq(govC.deleteOperatorsAndSeize(address(this), sink), N, "seize");
        assertEq(rewardsC.balanceOf(sink), N, "chosen account");
        assertEq(rewardsC.balanceOf(POOL), 0, "seize pays the chosen account");
        assertEq(govC.claim(address(this)), 0, "after seize");

        console2.log("honest claim");
        console2.log(honestPaid);
        console2.log("seized to pool");
        console2.log(rewards.balanceOf(POOL));
    }
}
