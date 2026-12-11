// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MagnetarOptionModule.removeAssetFromSGL
// converts the withdrawal amount into a totalAsset.base-denominated fraction with
// _getFractionForAmount and passes that fraction to Singularity.removeAsset, as Tapioca did in
// tapioca-periph commit a22fdf0. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/32318-h-07-incorrect-math-means-dataremoveandrepaydataremoveassetf.sol";

// Patch verification for finding 32318 (Tapioca [H-07]).
// The control (the Magnetar withdrawal reverts on the original code once interest has accrued)
// is the PoC's own test, test/32318-h-07-incorrect-math-means-dataremoveandrepaydataremoveassetf_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding32318PatchTest is Test {
    /// Same run, patched Magnetar: the withdrawal no longer reverts, so the exploit's check that
    /// it did (`require(!ok, ...)`) fails and the run is rolled back. Then the same withdrawal,
    /// made directly against the same state, succeeds and pays exactly the requested 1000e18.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        Singularity sgl = exp.sgl();
        MagnetarOptionModule magnetar = exp.magnetar();
        MockYieldBox yb = exp.yieldBox();
        uint256 assetId = exp.ASSET_ID();

        vm.expectRevert(bytes("harm: removeAssetFromSGL should revert once interest has accrued"));
        exp.run();

        // The run was rolled back: the depositor's position is untouched.
        assertEq(sgl.balanceOf(address(exp)), 2000 ether, "fraction balance unchanged");
        (uint256 elastic, uint256 base) = sgl.totalAsset();
        assertEq(elastic, 2000 ether, "idle shares unchanged");
        assertEq(base, 2000 ether, "fraction supply unchanged");
        (uint256 borrowElastic,) = sgl.totalBorrow();
        assertEq(borrowElastic, 3000 ether, "interest has accrued");

        // The harm is gone: the exact withdrawal the exploit makes (1000e18 through Magnetar,
        // interest accrued) succeeds and pays the 1000e18 asked for.
        uint256 ybBefore = yb.balanceOf(assetId, address(exp));
        vm.prank(address(exp));
        uint256 shareOut = magnetar.removeAssetFromSGL(sgl, yb, assetId, address(exp), address(exp), 1000 ether);
        assertEq(shareOut, 1000 ether, "pays the requested amount");
        assertEq(yb.balanceOf(assetId, address(exp)) - ybBefore, 1000 ether, "shares received");
        // fraction = 1000 * base 2000 / allShare (2000 idle + 3000 lent) = 400
        assertEq(sgl.balanceOf(address(exp)), 2000 ether - 400 ether, "burns the matching fraction");
        (elastic, base) = sgl.totalAsset();
        assertEq(elastic, 1000 ether, "idle shares 2000 -> 1000");
        assertEq(base, 1600 ether, "fraction supply 2000 -> 1600");
        console2.log("patched removeAssetFromSGL share out", shareOut);
        console2.log("fraction burned", 2000 ether - sgl.balanceOf(address(exp)));
    }

    /// The patched helper keeps working before interest accrues (fraction == shares there),
    /// and keeps working as interest grows: repeated withdrawals pay what was asked for and
    /// the fraction left is still worth the rest of the deposit.
    function test_patched_withdrawalsPayRequestedAmount() public {
        MockYieldBox yb = new MockYieldBox();
        Singularity sgl = new Singularity(yb, 1);
        MagnetarOptionModule magnetar = new MagnetarOptionModule();

        yb.mintTo(1, address(this), 1000 ether);
        sgl.addAsset(address(this), address(this), 1000 ether);

        // No interest: same result as the original code (1 fraction == 1 share).
        uint256 out1 = magnetar.removeAssetFromSGL(sgl, yb, 1, address(this), address(this), 200 ether);
        assertEq(out1, 200 ether, "no interest: pays 200");
        assertEq(sgl.balanceOf(address(this)), 800 ether, "no interest: burns 200 fraction");

        // Interest accrues: the pool is now worth 800 idle + 800 lent for 800 fraction.
        sgl.accrueInterest(800 ether);
        uint256 out2 = magnetar.removeAssetFromSGL(sgl, yb, 1, address(this), address(this), 400 ether);
        assertEq(out2, 400 ether, "with interest: pays 400");
        assertEq(sgl.balanceOf(address(this)), 600 ether, "with interest: burns 200 fraction (2 shares each)");
        assertEq(yb.balanceOf(1, address(this)), 600 ether, "user holds 200 + 400");

        // More interest: a withdrawal of all the remaining idle shares still goes through.
        sgl.accrueInterest(400 ether);
        (uint256 elastic,) = sgl.totalAsset();
        uint256 out3 = magnetar.removeAssetFromSGL(sgl, yb, 1, address(this), address(this), elastic);
        assertEq(out3, elastic, "pays the full idle balance");
        (uint256 elasticAfter,) = sgl.totalAsset();
        assertEq(elasticAfter, 0, "idle balance drained by the honest withdrawal, no underflow");
    }
}
