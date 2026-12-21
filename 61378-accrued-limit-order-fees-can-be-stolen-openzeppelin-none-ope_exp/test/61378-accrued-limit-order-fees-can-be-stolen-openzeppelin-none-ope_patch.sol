// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LimitOrder credits a
// fee-per-liquidity index, checkpoints it on place, re-checkpoints an add so
// fees already owed stay payable, and pays only growth since that checkpoint,
// as LimitOrderHook did after OpenZeppelin/uniswap-hooks#138.
// Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the attack it runs. LimitOrderFixed is unchanged.
import "../patch/src/test/61378-accrued-limit-order-fees-can-be-stolen-openzeppelin-none-ope.sol";

// Patch verification for finding 61378 (accrued limit-order fees split by current share).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61378-accrued-limit-order-fees-can-be-stolen-openzeppelin-none-ope_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61378PatchTest is Test {
    /// Same attack, patched LimitOrder: the late 90 liquidity is checkpointed at the
    /// already-grown fee index, withdraws 0, and run()'s check that it took 90 reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LimitOrder book = e.book();
        Token feeToken = e.feeToken();
        address honest = e.honest();

        vm.expectRevert(bytes("attacker did not take 90"));
        e.run();

        // The run was rolled back: the book still holds the 100 FEE, the attacker has 0.
        assertEq(feeToken.balanceOf(address(book)), 100 ether, "book kept the accrued fees");
        assertEq(feeToken.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(feeToken.balanceOf(honest), 0, "honest payout rolled back with the run");
        assertEq(e.attackerGot(), 0, "attackerGot unset");

        // Same sequence without the exploit's buggy-value check: late LP 0, earlier LP 100.
        book.place(address(e), 90 ether);
        book.crossTick();
        uint256 attackerGot = book.withdraw(address(e));
        uint256 honestGot = book.withdraw(honest);
        console2.log("patched attackerGot", attackerGot);
        console2.log("patched honestGot", honestGot);
        assertEq(attackerGot, 0, "late liquidity earned old fees");
        assertEq(honestGot, 100 ether, "earlier LP missed the accrued fees");
        assertEq(feeToken.balanceOf(address(e)), 0, "attacker fee balance");
        assertEq(feeToken.balanceOf(honest), 100 ether, "honest fee balance");
        assertEq(feeToken.balanceOf(address(book)), 0, "book emptied");
    }

    /// Honest flow: one LP places, fees accrue, the order fills, that LP withdraws all 100 FEE.
    /// Two LPs who both joined before the fees still split them 10 / 90.
    function test_patched_honestWithdrawAndSharedFeesStillWork() public {
        Token feeToken = new Token("Fee", "FEE", 18);
        LimitOrder book = new LimitOrder(feeToken);
        address honest = address(0xA11CE);

        book.place(honest, 10 ether);
        feeToken.mint(address(book), 100 ether);
        book.syncFees(100 ether);
        book.crossTick();
        uint256 soloGot = book.withdraw(honest);
        console2.log("solo honestGot", soloGot);
        assertEq(soloGot, 100 ether, "solo LP paid the fees it earned");
        assertEq(feeToken.balanceOf(honest), 100 ether, "solo LP balance");

        Token feeToken2 = new Token("Fee", "FEE", 18);
        LimitOrder book2 = new LimitOrder(feeToken2);
        address a = address(0xA11CE);
        address b = address(0xB0B);
        book2.place(a, 10 ether);
        book2.place(b, 90 ether);
        feeToken2.mint(address(book2), 100 ether);
        book2.syncFees(100 ether);
        book2.crossTick();
        uint256 aGot = book2.withdraw(a);
        uint256 bGot = book2.withdraw(b);
        console2.log("shared aGot", aGot);
        console2.log("shared bGot", bGot);
        assertEq(aGot, 10 ether, "first LP share of fees earned while both were in");
        assertEq(bGot, 90 ether, "second LP share of fees earned while both were in");
        assertEq(feeToken2.balanceOf(a), 10 ether);
        assertEq(feeToken2.balanceOf(b), 90 ether);
    }

    /// An LP who places, accrues fees, then places again still withdraws the fees
    /// earned on the first deposit. A later place(lp, 1) does not zero that claim.
    function test_patched_additivePlaceKeepsAccruedFees() public {
        Token feeToken = new Token("Fee", "FEE", 18);
        LimitOrder book = new LimitOrder(feeToken);
        address honest = address(0xA11CE);

        book.place(honest, 10 ether);
        feeToken.mint(address(book), 100 ether);
        book.syncFees(100 ether);
        book.place(honest, 10 ether);
        book.crossTick();
        uint256 addedGot = book.withdraw(honest);
        console2.log("additive honestGot", addedGot);
        assertEq(addedGot, 100 ether, "second place forfeited the first deposit's fees");
        assertEq(feeToken.balanceOf(honest), 100 ether, "additive LP balance");

        Token feeToken2 = new Token("Fee", "FEE", 18);
        LimitOrder book2 = new LimitOrder(feeToken2);
        book2.place(honest, 10 ether);
        feeToken2.mint(address(book2), 100 ether);
        book2.syncFees(100 ether);
        book2.place(honest, 1);
        book2.crossTick();
        uint256 dustAddGot = book2.withdraw(honest);
        console2.log("place-1 honestGot", dustAddGot);
        assertGt(dustAddGot, 0, "place(lp, 1) zeroed the earlier claim");
        assertEq(dustAddGot, 100 ether - 1, "place(lp, 1) payout after index truncation");
        assertEq(feeToken2.balanceOf(honest), 100 ether - 1, "place-1 LP balance");
        assertEq(feeToken2.balanceOf(address(book2)), 1, "1 wei residual stays in the book");
    }
}
