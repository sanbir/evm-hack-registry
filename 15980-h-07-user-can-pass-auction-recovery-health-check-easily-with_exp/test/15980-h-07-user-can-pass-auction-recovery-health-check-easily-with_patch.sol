// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ParaSpacePool.setAuctionValidityTime()
// starts with require(tx.origin == msg.sender, "CALLER_NOT_EOA"), the check ParaSpace shipped in
// paraspace-core PR #290. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the flash-loan attack it runs.
import "../patch/src/test/15980-h-07-user-can-pass-auction-recovery-health-check-easily-with.sol";

// Patch verification for finding 15980 (ParaSpace H-07, flash-loan bypass of the auction
// recovery health check). The control (the attack succeeds on the original code) is the PoC's
// own test, test/15980-h-07-user-can-pass-auction-recovery-health-check-easily-with_exp.sol.
//
// Run offline: forge test --offline -vv
contract AuctionRecoveryPatchTest is Test {
    address constant ATTACKER_EOA = address(0x1111111111111111111111111111111111111111);

    /// Same attack, patched pool: the auction cancellation inside the flash-loan callback
    /// reverts, so the whole flash loan unwinds and the auction stays active.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        ParaSpacePool pool = exploit.pool();
        MockWETH weth = exploit.token();
        FlashLender lender = exploit.lender();
        assertTrue(pool.auctionActive(address(exploit)), "setup: auction active");
        assertEq(pool.healthFactor(address(exploit)), 100, "setup: health factor 100");

        // Same entry point as the Playground: the attacker EOA calls Exploit.run().
        vm.prank(ATTACKER_EOA, ATTACKER_EOA);
        vm.expectRevert(bytes("CALLER_NOT_EOA"));
        exploit.run();

        // The auction was not cancelled and the position is untouched.
        assertTrue(pool.auctionActive(address(exploit)), "auction still active");
        (,,, uint256 validityTime) = pool.userConfig(address(exploit));
        assertEq(validityTime, 0, "auctionValidityTime never set");
        assertEq(pool.collateralOf(address(exploit)), 100 ether, "collateral unchanged");
        assertEq(pool.debtOf(address(exploit)), 100 ether, "debt unchanged");
        assertEq(pool.healthFactor(address(exploit)), 100, "still below recovery threshold");
        assertEq(weth.balanceOf(address(lender)), 1_000 ether, "lender keeps its 1000 WETH");
    }

    /// The recovery path still works for an honest borrower: an EOA that really tops up its
    /// account above the recovery threshold can cancel its auction, and one that has not
    /// recovered still cannot.
    function test_patched_eoaRecoveryStillCancelsAuction() public {
        MockWETH weth = new MockWETH();
        ParaSpacePool pool = new ParaSpacePool(weth);
        address borrower = makeAddr("borrower");
        pool.seedPosition(borrower, 100 ether, 100 ether);
        weth.mint(borrower, 100 ether);

        // Not recovered yet (health factor 100): the health check still applies.
        vm.prank(borrower, borrower);
        vm.expectRevert(bytes("ERC721 health factor not above threshold"));
        pool.setAuctionValidityTime();

        // Real top-up of 100 WETH: health factor 200 > 150.
        vm.startPrank(borrower, borrower);
        weth.approve(address(pool), 100 ether);
        pool.supply(100 ether);
        vm.warp(1_700_000_000);
        pool.setAuctionValidityTime();
        vm.stopPrank();

        assertEq(pool.healthFactor(borrower), 200, "recovered health factor");
        assertFalse(pool.auctionActive(borrower), "auction cancelled");
        (,,, uint256 validityTime) = pool.userConfig(borrower);
        assertEq(validityTime, 1_700_000_000, "auctionValidityTime set");
        assertEq(pool.collateralOf(borrower), 200 ether, "collateral stays in the pool");
    }

    /// The check is on the caller, not on the health factor: a contract account is refused even
    /// when it has genuinely recovered (the trade-off of ParaSpace's fix).
    function test_patched_contractCallerRejected() public {
        MockWETH weth = new MockWETH();
        ParaSpacePool pool = new ParaSpacePool(weth);
        pool.seedPosition(address(this), 100 ether, 200 ether); // health factor 200
        vm.expectRevert(bytes("CALLER_NOT_EOA"));
        pool.setAuctionValidityTime();
        assertTrue(pool.auctionActive(address(this)), "auction still active");
    }
}
