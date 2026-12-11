// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): mintBBLendXChainSGL()
// reverts with Magnetar_UserMismatch unless the compose payload's lendData.user is the
// caller, the check Tapioca shipped in tapioca-periph commit 3d38855. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/32312-h-01-magnetarmintxchainmodulesolmintbblendxchainsgl-can-be-u.sol";

// Patch verification for finding 32312 (Tapioca H-01, compose data.user not bound).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/32312-h-01-magnetarmintxchainmodulesolmintbblendxchainsgl-can-be-u_exp.sol.
//
// Run offline: forge test --offline -vv
contract MintXChainUserMismatchPatchTest is Test {
    /// Same attack, patched mint module: the compose payload names the victim, not the
    /// caller, so the call reverts before USDO delivers it and the victim keeps everything.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        MockERC20 token = exp.token();
        MagnetarAssetXChainModule magnetar = exp.magnetar();
        address victim = exp.VICTIM();
        uint256 amount = exp.AMOUNT();

        vm.expectRevert(bytes("Magnetar_UserMismatch"));
        exp.run();

        // The victim's tokens, allowance and (absent) position are untouched.
        assertEq(token.balanceOf(victim), amount, "victim keeps tokens");
        assertEq(token.allowance(victim, address(magnetar)), amount, "victim allowance unused");
        assertEq(magnetar.lentOf(victim), 0, "no forced position");
        assertEq(token.balanceOf(address(magnetar)), 0, "nothing pulled into Magnetar");
    }

    /// The flow still works for an honest user who lends their own tokens: the compose
    /// payload names the caller, USDO delivers it and Magnetar books the position.
    function test_patched_userCanLendOwnTokens() public {
        Exploit exp = new Exploit();
        MockERC20 token = exp.token();
        MagnetarAssetXChainModule magnetar = exp.magnetar();
        MagnetarMintXChainModule mintModule = exp.mintModule();

        token.mint(address(this), 40 ether);
        token.approve(address(magnetar), 40 ether);

        mintModule.mintBBLendXChainSGL(
            address(this), DepositAndSendForLockingData({user: address(this), lendAmount: 40 ether})
        );

        assertEq(token.balanceOf(address(this)), 0, "user's tokens lent");
        assertEq(magnetar.lentOf(address(this)), 40 ether, "position booked for the caller");
        assertEq(token.balanceOf(address(magnetar)), 40 ether, "tokens at Magnetar");
        // The pre-approved victim is untouched by someone else's honest lend.
        assertEq(token.balanceOf(exp.VICTIM()), exp.AMOUNT(), "victim untouched");
    }
}
