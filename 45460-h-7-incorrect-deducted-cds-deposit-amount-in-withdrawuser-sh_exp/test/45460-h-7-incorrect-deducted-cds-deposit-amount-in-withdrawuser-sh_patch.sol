// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CdsPool.withdrawUser deducts
// and pays depositedAmount - (initialLiquidationAmount - liquidationAmount), the deposit
// actually left on the position, as the finding's mitigation asks. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/45460-h-7-incorrect-deducted-cds-deposit-amount-in-withdrawuser-sh.sol";

// Patch verification for finding 45460 (Autonomint CDSLib.withdrawUser deducts
// deposit - leftover liquidation). The control (the owner is overpaid on the original
// code) is the PoC's own test,
// test/45460-h-7-incorrect-deducted-cds-deposit-amount-in-withdrawuser-sh_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45460PatchTest is Test {
    address internal constant OTHER = address(0xBEEF);

    /// Same run, patched pool: withdrawUser pays the 700 that is left, so the exploit's
    /// check that it was paid 900 fails and the whole withdrawal is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token asset = e.asset();
        CdsPool pool = e.pool();
        assertEq(pool.totalCdsDepositedAmount(), 1700 ether, "setup: 700 left + other 1000");

        vm.expectRevert(bytes("withdraw pays 900"));
        e.run();

        // Rolled back: nobody was overpaid, the pool keeps the cash for both deposits.
        assertEq(asset.balanceOf(address(e)), 0, "owner not paid 900");
        assertEq(asset.balanceOf(address(pool)), 1700 ether, "pool cash intact");
        assertEq(pool.totalCdsDepositedAmount(), 1700 ether, "total intact");

        // The same withdrawal, without the exploit's buggy-value checks: it pays 700 and
        // the other depositor's 1000 stays fully backed.
        vm.prank(address(e));
        pool.withdrawUser(address(e));
        assertEq(asset.balanceOf(address(e)), 700 ether, "pays the 700 left");
        assertEq(pool.totalCdsDepositedAmount(), 1000 ether, "total = other deposit");
        assertEq(asset.balanceOf(address(pool)), 1000 ether, "cash covers the other 1000");
        assertEq(pool.depositedAmount(OTHER), 1000 ether, "other record 1000");
        console2.log("patched payout", asset.balanceOf(address(e)));
        console2.log("pool cash left", asset.balanceOf(address(pool)));
    }

    /// Honest withdrawals still work: a position that never opted in is paid in full, an
    /// opted-in position with nothing consumed is paid in full, and the global total
    /// drains to exactly zero with the pool's cash.
    function test_patched_withdrawalsPayLeftDeposit() public {
        Token asset = new Token("CDS");
        CdsPool pool = new CdsPool(asset);
        address a = address(0xA11CE);
        address b = address(0xB0B);
        address c = address(0xCA11);
        pool.open(a, 1000 ether, 0, 0); // no liquidation opt-in
        pool.open(b, 500 ether, 200 ether, 200 ether); // opted in, nothing used yet
        pool.open(c, 1000 ether, 400 ether, 100 ether); // 300 used, 700 left
        asset.mint(address(pool), 2200 ether);
        assertEq(pool.totalCdsDepositedAmount(), 2200 ether, "1000 + 500 + 700");

        pool.withdrawUser(a);
        assertEq(asset.balanceOf(a), 1000 ether, "a paid in full");
        pool.withdrawUser(b);
        assertEq(asset.balanceOf(b), 500 ether, "b paid in full: no liquidation used");
        pool.withdrawUser(c);
        assertEq(asset.balanceOf(c), 700 ether, "c paid what is left");

        assertEq(pool.totalCdsDepositedAmount(), 0, "total drained exactly");
        assertEq(asset.balanceOf(address(pool)), 0, "cash drained exactly");
        assertEq(pool.depositedAmount(c), 0, "record cleared");
    }
}
