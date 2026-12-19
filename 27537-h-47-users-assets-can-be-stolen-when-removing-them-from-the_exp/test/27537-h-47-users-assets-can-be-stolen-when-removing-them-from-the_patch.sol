// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Magnetar requires both
// markets to be registered on its Cluster before it removes assets or approves
// YieldBox. Both market addresses are constants in Magnetar's constructor body.
// Everything else, including Exploit.run(), is the same attack.
import "../patch/src/test/27537-h-47-users-assets-can-be-stolen-when-removing-them-from-the.sol";

/// A registered BigBang: pulls only `part` shares from Magnetar into the market.
contract HonestBigBang {
    MockYieldBox public yieldBox;
    uint256 public assetId;
    address public magnetar;

    function configure(MockYieldBox yb, uint256 id, address magnetar_) external {
        yieldBox = yb;
        assetId = id;
        magnetar = magnetar_;
    }

    function repay(address, address, bool, uint256 part) external returns (uint256 amount) {
        yieldBox.transfer(magnetar, address(this), assetId, part);
        amount = part;
    }
}

// Patch verification for finding 27537 (unregistered market on Magnetar's
// remove-then-repay path). The control (the attack succeeds on the original
// code) is the PoC's own test,
// test/27537-h-47-users-assets-can-be-stolen-when-removing-them-from-the_exp.sol.
//
// Run offline: forge test --offline -vv
contract MagnetarMarketRegistryPatchTest is Test {
    address internal constant REGISTERED_SINGULARITY = 0x5F3Afa681bcca1Ad2F1bE81e10B9e1Cb754DC3C4;
    address internal constant REGISTERED_BIGBANG = 0xBb00000000000000000000000000000000000001;

    /// Same attack, patched Magnetar: FakeBigBang is not a constructor constant,
    /// so the call reverts before any shares move.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        uint256 shares = exp.VICTIM_SHARES();
        address victim = exp.VICTIM();
        address attacker = exp.ATTACKER();

        assertNotEq(REGISTERED_BIGBANG, 0x7857d4f9b8341B367577910f6c5Efc2Ea4a2f82e, "BigBang constant is not FakeBigBang");
        assertTrue(exp.magnetar().cluster().isWhitelisted(0, REGISTERED_SINGULARITY), "constant SGL registered");
        assertTrue(exp.magnetar().cluster().isWhitelisted(0, REGISTERED_BIGBANG), "constant BB registered");
        assertFalse(exp.magnetar().cluster().isWhitelisted(0, address(exp.fakeBB())), "FakeBigBang not registered");
        assertNotEq(address(exp.sgl()), REGISTERED_SINGULARITY, "forge-created Singularity is not the constant");
        assertFalse(exp.magnetar().cluster().isWhitelisted(0, address(exp.sgl())), "deployment cannot choose the Singularity");

        vm.expectRevert(bytes("BigBang market is not a valid market supported by the protocol"));
        exp.run();

        assertEq(exp.sgl().balanceOf(victim), shares, "victim SGL intact");
        assertEq(exp.yieldBox().balanceOf(exp.ASSET_ID(), address(exp.sgl())), shares, "shares still in Singularity");
        assertEq(exp.yieldBox().balanceOf(exp.ASSET_ID(), attacker), 0, "attacker got nothing");
        assertEq(exp.yieldBox().balanceOf(exp.ASSET_ID(), address(exp.magnetar())), 0, "magnetar holds nothing");
        assertEq(exp.yieldBox().balanceOf(exp.ASSET_ID(), address(exp.fakeBB())), 0, "fake market holds nothing");
    }

    /// The constructor constants still complete remove-then-repay.
    /// A deployment cannot choose the markets. The market receives only the repayment.
    function test_patched_registeredRepayPullsOnlyTheRepayment() public {
        MockYieldBox yb = new MockYieldBox();
        Singularity deployedSgl = new Singularity(yb, 1);
        HonestBigBang deployedBb = new HonestBigBang();
        Magnetar magnetar = new Magnetar(yb);

        address sglAddr = REGISTERED_SINGULARITY;
        address bbAddr = REGISTERED_BIGBANG;
        assertFalse(magnetar.cluster().isWhitelisted(0, address(deployedSgl)), "deployment cannot choose the Singularity");
        assertFalse(magnetar.cluster().isWhitelisted(0, address(deployedBb)), "deployment cannot choose the BigBang");
        assertEq(sglAddr.code.length, 0, "constant SGL is not a deployment");
        assertEq(bbAddr.code.length, 0, "constant BB is not a deployment");

        vm.etch(sglAddr, address(deployedSgl).code);
        vm.store(sglAddr, bytes32(0), vm.load(address(deployedSgl), bytes32(0)));
        vm.store(sglAddr, bytes32(uint256(1)), vm.load(address(deployedSgl), bytes32(uint256(1))));
        vm.etch(bbAddr, address(deployedBb).code);

        Singularity sgl = Singularity(sglAddr);
        HonestBigBang bb = HonestBigBang(bbAddr);
        bb.configure(yb, 1, address(magnetar));

        address user = address(0xB0B);
        sgl.seed(user, 1000 ether);

        vm.expectRevert(bytes("BigBang market is not a valid market supported by the protocol"));
        magnetar.exitPositionAndRemoveCollateral(sgl, address(deployedBb), user, 1000 ether, 1);
        assertEq(sgl.balanceOf(user), 1000 ether, "extra market did not exit");

        vm.expectRevert(bytes("Singularity market is not a valid market supported by the protocol"));
        magnetar.exitPositionAndRemoveCollateral(deployedSgl, address(bb), user, 1000 ether, 1);

        magnetar.exitPositionAndRemoveCollateral(sgl, address(bb), user, 1000 ether, 1);

        assertEq(sgl.balanceOf(user), 0, "user exited Singularity");
        assertEq(yb.balanceOf(1, address(bb)), 1, "market received the 1-share repayment");
        assertEq(yb.balanceOf(1, address(magnetar)), 1000 ether - 1, "rest stays in Magnetar");
        assertEq(yb.balanceOf(1, address(this)), 0, "caller received nothing");
        assertEq(yb.allowance(1, address(magnetar), address(bb)), type(uint256).max, "approval granted to the registered market");
        assertTrue(magnetar.cluster().isWhitelisted(0, sglAddr), "SGL constant registered");
        assertTrue(magnetar.cluster().isWhitelisted(0, bbAddr), "BB constant registered");
    }
}
