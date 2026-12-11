// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Magnetar.depositYBLendSGL
// grants Singularity a pearlmit (permitC) approval for the lent amount and lets pearlmit
// move Magnetar's tokens, as Tapioca's fix does across the Magnetar modules. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/32315-h-04-incorrect-approval-mechanism-breaks-all-magnetar-functi.sol";

// Patch verification for finding 32315 (Magnetar grants YieldBox approval, but the
// market only pulls through pearlmit). The control (the deposit fails on the original
// code) is the PoC's own test,
// test/32315-h-04-incorrect-approval-mechanism-breaks-all-magnetar-functi_exp.sol.
//
// Run offline: forge test --offline -vv
contract IncorrectApprovalPatchTest is Test {
    /// Same run, patched Magnetar: the deposit through the plain depositYBLendSGL path
    /// succeeds, so the run's assertion that it must fail reverts. Replaying the same call
    /// on the same state shows the lend going through.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 asset = e.asset();
        Singularity sgl = e.sgl();
        Magnetar magnetar = e.magnetar();
        uint256 amount = e.AMOUNT();

        vm.expectRevert(bytes("harm: Magnetar deposit must fail without pearlmit approval"));
        e.run();

        // The same depositYBLendSGL call the run makes, on the same state: it now lends.
        bool ok = magnetar.depositYBLendSGL(sgl, address(e), amount);
        assertTrue(ok, "deposit succeeds");
        assertEq(sgl.balanceOf(address(e)), amount, "SGL credits the user");
        assertEq(asset.balanceOf(address(magnetar)), 0, "nothing stuck on Magnetar");
        assertEq(asset.balanceOf(address(sgl)), amount, "SGL holds the lent assets");
        console2.log("patched SGL credit");
        console2.log(sgl.balanceOf(address(e)));
    }

    /// The patched lend path works for partial amounts, grants exactly what it lends
    /// (the approvals are used up), and still reports failure when Magnetar lacks funds.
    function test_patched_lendGrantsOnlyTheLentAmount() public {
        MockERC20 asset = new MockERC20();
        MockYieldBox yb = new MockYieldBox();
        Pearlmit pearlmit = new Pearlmit();
        Singularity sgl = new Singularity(pearlmit, asset);
        Magnetar magnetar = new Magnetar(yb, pearlmit);
        address user = address(0xBEEF);
        asset.mint(address(magnetar), 10 ether);

        assertTrue(magnetar.depositYBLendSGL(sgl, user, 4 ether), "first lend");
        assertTrue(magnetar.depositYBLendSGL(sgl, user, 6 ether), "second lend");
        assertEq(sgl.balanceOf(user), 10 ether, "user credited 4 + 6");
        assertEq(asset.balanceOf(address(sgl)), 10 ether, "SGL holds 10");
        assertEq(asset.balanceOf(address(magnetar)), 0, "Magnetar emptied");

        // The grants were for the lent amounts only and are now used up.
        assertEq(pearlmit.allowance(address(magnetar), address(sgl), address(asset)), 0, "permitC grant used");
        assertEq(asset.allowance(address(magnetar), address(pearlmit)), 0, "ERC20 allowance used");

        // Nobody can pull more out of Magnetar through SGL after the lend.
        asset.mint(address(magnetar), 1 ether);
        vm.expectRevert(bytes("Pearlmit: not approved"));
        sgl.addAsset(address(magnetar), address(this), 1 ether);

        // Lending more than Magnetar holds still fails (and credits nothing), and the
        // grants made for the failed lend are revoked, not left open.
        assertFalse(magnetar.depositYBLendSGL(sgl, user, 5 ether), "insufficient balance");
        assertEq(sgl.balanceOf(user), 10 ether, "no extra credit");
        assertEq(asset.balanceOf(address(magnetar)), 1 ether, "Magnetar keeps its 1");
        assertEq(pearlmit.allowance(address(magnetar), address(sgl), address(asset)), 0, "failed grant revoked");
        assertEq(asset.allowance(address(magnetar), address(pearlmit)), 0, "failed allowance revoked");
        vm.expectRevert(bytes("Pearlmit: not approved"));
        sgl.addAsset(address(magnetar), address(this), 1 ether);
    }
}
