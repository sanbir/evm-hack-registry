// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LiquidationDistributor.distribute()
// reverts with InvalidCallerError unless msg.sender is the owner-set liquidator, the fix Gondi
// shipped for C4 2024-04 H-03 (florida-contracts PR #364). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/35205-h-03-function-distribute-lacks-access-control-allowing-anyon.sol";

// Patch verification for finding 35205 (Gondi H-03, permissionless distribute()).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/35205-h-03-function-distribute-lacks-access-control-allowing-anyon_exp.sol.
//
// Run offline: forge test --offline -vv
contract DistributeAccessControlPatchTest is Test {
    uint256 constant VICTIM_DEPOSIT = 1000e18;
    uint256 constant ATTACKER_DUST = 1e18;

    /// Same attack, patched distributor: the fake-loan distribute() call reverts, so no junk
    /// reaches the Pool, totalAssets is not inflated and the victim's USDC stays put.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        MockERC20 usdc = exp.usdc();
        MockERC20 junk = exp.junk();
        Pool pool = exp.pool();
        LiquidationDistributor distributor = exp.distributor();
        assertEq(distributor.getLiquidator(), address(0), "setup: no liquidator registered for the attacker");

        vm.expectRevert(LiquidationDistributor.InvalidCallerError.selector);
        exp.run();

        // Pool accounting and real balances are untouched.
        assertEq(pool.totalAssets(), VICTIM_DEPOSIT + ATTACKER_DUST, "totalAssets not inflated");
        assertEq(usdc.balanceOf(address(pool)), VICTIM_DEPOSIT + ATTACKER_DUST, "pool keeps all real USDC");
        assertEq(junk.balanceOf(address(pool)), 0, "no junk reached the pool");
        assertEq(pool.balanceOf(address(exp)), ATTACKER_DUST, "attacker still holds only dust shares");
        assertEq(usdc.balanceOf(address(exp)), 0, "attacker extracted no USDC");
        assertEq(exp.stolen(), 0, "nothing stolen");

        // Even redeemed now, the dust shares are worth exactly the dust deposit.
        vm.prank(address(exp));
        uint256 out = pool.withdraw(ATTACKER_DUST, address(exp));
        assertEq(out, ATTACKER_DUST, "dust redeems at par");
        assertEq(usdc.balanceOf(address(pool)), VICTIM_DEPOSIT, "victim's 1000 USDC intact");
    }

    /// The real liquidation flow still works: the liquidator set by the owner distributes
    /// proceeds in the Pool's asset, the Pool books them, and depositors redeem them.
    function test_patched_liquidatorCanDistribute() public {
        MockERC20 usdc = new MockERC20("USD Coin", "USDC");
        LoanManagerRegistry registry = new LoanManagerRegistry();
        Pool pool = new Pool(usdc, registry);
        LiquidationDistributor distributor = new LiquidationDistributor(registry);
        registry.set(address(pool), true);

        address liquidator = makeAddr("liquidator");
        address depositor = makeAddr("depositor");
        distributor.setLiquidator(liquidator);
        assertEq(distributor.getLiquidator(), liquidator, "liquidator set by owner");

        usdc.mint(depositor, VICTIM_DEPOSIT);
        vm.startPrank(depositor);
        usdc.approve(address(pool), VICTIM_DEPOSIT);
        pool.deposit(VICTIM_DEPOSIT, depositor);
        vm.stopPrank();

        // Auction proceeds of 500 USDC for a loan funded by the Pool.
        LiquidationDistributor.Tranche[] memory tranches = new LiquidationDistributor.Tranche[](1);
        tranches[0] = LiquidationDistributor.Tranche({
            lender: address(pool),
            loanId: 7,
            principalAmount: 400e18,
            aprBps: 1000,
            accruedInterest: 0,
            startTime: block.timestamp
        });
        LiquidationDistributor.Loan memory loan =
            LiquidationDistributor.Loan({principalAddress: address(usdc), tranche: tranches});

        usdc.mint(liquidator, 500e18);
        vm.startPrank(liquidator);
        usdc.approve(address(distributor), 500e18);
        distributor.distribute(liquidator, loan, 500e18);
        vm.stopPrank();

        assertEq(pool.totalAssets(), 1500e18, "pool books the proceeds");
        assertEq(usdc.balanceOf(address(pool)), 1500e18, "proceeds really arrived");

        vm.prank(depositor);
        assertEq(pool.withdraw(VICTIM_DEPOSIT, depositor), 1500e18, "depositor redeems principal + proceeds");
        assertEq(usdc.balanceOf(depositor), 1500e18, "depositor paid in real USDC");
    }

    /// Only the owner can set the liquidator, and never to address(0).
    function test_patched_onlyOwnerSetsLiquidator() public {
        LiquidationDistributor distributor = new LiquidationDistributor(new LoanManagerRegistry());
        address stranger = makeAddr("stranger");

        vm.prank(stranger);
        vm.expectRevert(bytes("UNAUTHORIZED"));
        distributor.setLiquidator(stranger);

        vm.expectRevert(LiquidationDistributor.LiquidatorCannotBeUpdatedError.selector);
        distributor.setLiquidator(address(0));

        assertEq(distributor.getLiquidator(), address(0), "still unset");
    }
}
