// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): borrowCrossChain() records
// the borrow it sends as a pending cross-chain borrow in LendStorage, and the liquidity
// check counts pending borrows next to recorded ones, so the collateral backing a borrow
// in flight stays locked. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/58390-lend-borrower-can-redeem-collateral-immediately-after-borrowing.sol";

// Patch verification for finding 58390 (LEND H-21: redeem right after borrowCrossChain).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58390-lend-borrower-can-redeem-collateral-immediately-after-borrowing_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58390PatchTest is Test {
    uint32 internal constant EID_A = 1;
    uint32 internal constant EID_B = 2;

    /// Same attack, patched code: the full redeem right after borrowCrossChain() now
    /// fails the liquidity check, so run() reverts and nothing leaves the Chain B pool.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.deal(address(e), 1 ether); // same native balance as the PoC's own test
        MiniToken tokenA = e.tokenA();
        MiniToken tokenB = e.tokenB();
        address poolB = address(e.lTokenB());

        vm.expectRevert(bytes("Insufficient liquidity"));
        e.run();

        // The Chain B pool keeps all of the honest depositors' 1000e18.
        assertEq(tokenB.balanceOf(poolB), 1000e18, "destination pool intact");
        assertEq(tokenB.balanceOf(address(e)), 0, "attacker received no borrowed funds");
        assertEq(e.borrowedReceived(), 0, "no cross-chain borrow paid out");
        assertEq(e.profit(), 0, "no unbacked profit");
        // The whole run was rolled back: the attacker only holds its own 100e18 collateral.
        assertEq(tokenA.balanceOf(address(e)), 100e18, "attacker keeps only its own collateral");
    }

    /// Honest flows still work on the patched code: a supplier with no borrow redeems
    /// everything; a borrower with a pending 30e18 cross-chain borrow can redeem the
    /// collateral that is NOT needed to back it (60e18), not one unit more, and the
    /// borrow still pays out on the destination chain.
    function test_patched_redeemFreeCollateralAndBorrowStillWork() public {
        (MiniToken tokenA, MiniToken tokenB, LToken lTokenA, LToken lTokenB, LendStorage storageA,
            CoreRouter coreA, CrossChainRouter xChainA, CrossChainRouter xChainB) = _deploy();

        // 1) Plain supply -> redeem round trip (no cross-chain borrow) is unaffected.
        address alice = makeAddr("alice");
        tokenA.mint(alice, 50e18);
        vm.startPrank(alice);
        tokenA.approve(address(coreA), type(uint256).max);
        coreA.supply(50e18, address(tokenA));
        coreA.redeem(50e18, payable(address(lTokenA)));
        vm.stopPrank();
        assertEq(tokenA.balanceOf(alice), 50e18, "supplier redeemed everything");

        // 2) Borrower supplies 100e18 and sends a 30e18 cross-chain borrow.
        address bob = makeAddr("bob");
        tokenA.mint(bob, 100e18);
        vm.deal(bob, 1 ether);
        vm.startPrank(bob);
        tokenA.approve(address(coreA), type(uint256).max);
        coreA.supply(100e18, address(tokenA));
        xChainA.borrowCrossChain{value: 1}(30e18, address(tokenA), EID_B);
        assertEq(storageA.pendingCrossChainBorrow(bob, address(lTokenA)), 30e18, "borrow recorded as pending");

        // Redeeming past the locked part fails: 39e18 left * 0.75 = 29.25e18 < 30e18.
        vm.expectRevert(bytes("Insufficient liquidity"));
        coreA.redeem(61e18, payable(address(lTokenA)));
        // The free part redeems: 40e18 left * 0.75 = 30e18 still backs the pending borrow.
        coreA.redeem(60e18, payable(address(lTokenA)));
        vm.stopPrank();
        assertEq(tokenA.balanceOf(bob), 60e18, "free collateral redeemed");
        assertEq(storageA.totalInvestment(bob, address(lTokenA)), 40e18, "backing collateral stays supplied");

        // 3) The message lands on Chain B and the borrow pays out as before.
        xChainB.deliverBorrowCrossChain(xChainA.lastMessage(), EID_A);
        assertEq(tokenB.balanceOf(bob), 30e18, "cross-chain borrow paid out");
        assertEq(tokenB.balanceOf(address(lTokenB)), 970e18, "pool lent 30e18");
    }

    function _deploy()
        internal
        returns (
            MiniToken tokenA,
            MiniToken tokenB,
            LToken lTokenA,
            LToken lTokenB,
            LendStorage storageA,
            CoreRouter coreA,
            CrossChainRouter xChainA,
            CrossChainRouter xChainB
        )
    {
        tokenA = new MiniToken("Collateral A", "COLA");
        tokenB = new MiniToken("Borrow B", "USD");
        lTokenA = new LToken(tokenA);
        lTokenB = new LToken(tokenB);
        Lendtroller troller = new Lendtroller();
        storageA = new LendStorage();
        LendStorage storageB = new LendStorage();
        coreA = new CoreRouter(address(storageA));
        CoreRouter coreB = new CoreRouter(address(storageB));
        xChainA = new CrossChainRouter(address(storageA), payable(address(coreA)), address(troller), EID_A);
        xChainB = new CrossChainRouter(address(storageB), payable(address(coreB)), address(troller), EID_B);

        storageA.registerMarket(address(tokenA), address(lTokenA));
        storageA.registerDest(address(tokenA), EID_B, address(lTokenB));
        storageB.registerMarket(address(tokenB), address(lTokenB));
        coreA.setCrossChainRouter(address(xChainA));
        coreB.setCrossChainRouter(address(xChainB));

        tokenB.mint(address(lTokenB), 1000e18);
    }
}
