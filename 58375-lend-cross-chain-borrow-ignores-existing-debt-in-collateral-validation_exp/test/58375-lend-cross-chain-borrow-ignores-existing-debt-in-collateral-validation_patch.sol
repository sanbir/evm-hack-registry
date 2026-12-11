// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CrossChainRouter.borrowCrossChain
// keeps the `totalBorrowed` return value and ships `collateral - totalBorrowed` (the remaining
// borrowing capacity, floored at 0) instead of the raw collateral, as the Sherlock H-6
// mitigation asks. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import "../patch/src/test/58375-lend-cross-chain-borrow-ignores-existing-debt-in-collateral-validation.sol";

// Patch verification for finding 58375 (LEND H-6: cross-chain borrow ignores existing debt).
// The control (the over-borrow succeeds on the original code) is the PoC's own test,
// test/58375-lend-cross-chain-borrow-ignores-existing-debt-in-collateral-validation_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58375PatchTest is Test {
    uint32 internal constant DST_EID = 2;

    /// Same attack, patched router: the payload carries 800 - 600 = 200 of capacity, the
    /// destination check 200 >= 700 fails and nothing leaves the destination pool.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken usdt = e.usdt();
        CoreRouter dstCore = e.dstCore();
        LendStorage dstStorage = e.dstStorage();
        assertEq(usdt.balanceOf(address(dstCore)), 2000e18, "setup: destination pool holds 2000 USDT");

        vm.deal(address(e), 1 ether);
        vm.expectRevert(bytes("Insufficient collateral"));
        e.run{value: 1 ether}();

        // Nothing was borrowed on the destination chain.
        assertEq(usdt.balanceOf(address(dstCore)), 2000e18, "destination pool intact");
        assertEq(usdt.balanceOf(address(e)), 0, "attacker got no USDT");
        assertEq(e.crossChainReceived(), 0, "no cross-chain borrow paid");
        address lUsdtDst = address(e.lUSDT_dst());
        assertEq(dstStorage.borrowBalance(address(e), lUsdtDst), 0, "no destination debt booked");

        // The same position built outside a reverting run: 1000 USDC supplied, 600 USDT
        // borrowed on chain A. The 700 cross-chain borrow is still refused.
        CrossChainRouter src = e.srcRouter();
        address user = _supplyAndBorrow(e, address(0xA11CE), 1000e18, 600e18);
        vm.prank(user);
        vm.expectRevert(bytes("Insufficient collateral"));
        src.borrowCrossChain(700e18, address(usdt), DST_EID);
        assertEq(usdt.balanceOf(address(dstCore)), 2000e18, "destination pool keeps 2000");
        assertEq(usdt.balanceOf(user), 600e18, "user holds only the honest 600 borrow");
        emit log_named_uint("destination pool after blocked attack", usdt.balanceOf(address(dstCore)));
    }

    /// The patched router still serves honest borrowers: a cross-chain borrow up to the
    /// remaining capacity (800 - 600 = 200) is paid, one more wei is refused, and a user
    /// with no debt can still use the full 800.
    function test_patched_borrowWithinRemainingCapacity() public {
        Exploit e = new Exploit();
        MiniToken usdt = e.usdt();
        CoreRouter dstCore = e.dstCore();
        CrossChainRouter src = e.srcRouter();

        address user = _supplyAndBorrow(e, address(0xBEEF), 1000e18, 600e18);
        vm.prank(user);
        src.borrowCrossChain(200e18, address(usdt), DST_EID);
        assertEq(usdt.balanceOf(user), 800e18, "600 on chain A + 200 on chain B");
        assertEq(usdt.balanceOf(address(dstCore)), 1800e18, "destination paid exactly 200");
        assertEq(e.dstStorage().borrowBalance(user, address(e.lUSDT_dst())), 200e18, "destination debt booked");

        // Capacity is used up: one more wei is refused.
        vm.prank(user);
        vm.expectRevert(bytes("Insufficient collateral"));
        src.borrowCrossChain(1, address(usdt), DST_EID);
        assertEq(usdt.balanceOf(address(dstCore)), 1800e18, "pool unchanged by the refused borrow");

        // A user with no existing debt still gets the full 80% of their collateral.
        address fresh = _supplyAndBorrow(e, address(0xCAFE), 1000e18, 0);
        vm.prank(fresh);
        src.borrowCrossChain(800e18, address(usdt), DST_EID);
        assertEq(usdt.balanceOf(fresh), 800e18, "debt-free user borrows the full 800 cross-chain");
        assertEq(usdt.balanceOf(address(dstCore)), 1000e18, "destination paid 200 + 800");
        emit log_named_uint("honest cross-chain borrow within capacity", 200e18);
    }

    function _supplyAndBorrow(Exploit e, address user, uint256 supplyAmt, uint256 borrowAmt)
        internal
        returns (address)
    {
        CrossChainRouter src = e.srcRouter();
        vm.deal(address(src), 1 ether); // borrowCrossChain requires a non-zero router balance
        e.usdc().mint(user, supplyAmt);
        vm.startPrank(user);
        e.usdc().approve(address(src), type(uint256).max);
        src.supply(address(e.usdc()), supplyAmt);
        if (borrowAmt > 0) src.borrow(address(e.usdt()), borrowAmt);
        vm.stopPrank();
        return user;
    }
}
