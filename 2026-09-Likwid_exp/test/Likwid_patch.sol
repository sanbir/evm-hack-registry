// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.16;

import "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {LikwidExploit, ILikwidMarginPosition} from "./Likwid_exp.sol";

// Patch verification for the Likwid (Sep 2026) split-borrow drain.
//
// The fix (patch/fix.diff), from Likwid's response commit 533c05f9 ("remove borrow mode"):
// LikwidMarginPosition._margin() reverts with InvalidLeverage when leverage == 0, and the
// collateral-only borrow path (_executeAddCollateralAndBorrow) is removed. Every position is
// opened through _executeAddLeverage, a real swap that moves pairReserves.
//
// The patched runtime in patch/runtime/<address>.hex is the patched source compiled with the
// on-chain contract's exact compiler settings (immutables carried over), built by
// crypto-training's scripts/build-poc-patch.mjs: the same bytes the EVM Playground runs.
//
// Run offline: _shared/run_poc.sh 2026-09-Likwid_exp -vv

interface IMarginPositionView {
    function ownerOf(uint256 tokenId) external view returns (address);
}

contract LikwidPatchTest is Test {
    ILikwidMarginPosition constant MP = ILikwidMarginPosition(0x6bec0c1dc4898484b7F094566ddf8bC82ED7Abe8);
    address constant VAULT = 0x065d449ec9D139740343990B7E1CF05fA830e4Ba;
    IERC20 constant TOKEN = IERC20(0x0f12d5048a6bed7ECc572fa7805D03Af7B5FB9d2);
    address constant ATTACKER_CONTRACT = 0xC63FB27F52ed8d06673c60c3075B2D3bD26Cf4AA; // pre-held TOKEN

    string constant PATCHED_RUNTIME = "patch/runtime/0x6bec0c1dc4898484b7f094566ddf8bc82ed7abe8.hex";
    bytes4 constant INVALID_LEVERAGE = bytes4(keccak256("InvalidLeverage()"));

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 122_525_330);
        vm.label(address(MP), "LikwidMarginPosition");
        vm.label(VAULT, "LikwidVault");
        vm.label(address(TOKEN), "TOKEN");
    }

    function _applyPatch() internal {
        vm.etch(address(MP), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Same setup as test/Likwid_exp.sol: the exploit is funded with the attacker's real pre-held TOKEN.
    function _deployExploit() internal returns (LikwidExploit exploit, uint256 preheld) {
        exploit = new LikwidExploit();
        preheld = TOKEN.balanceOf(ATTACKER_CONTRACT);
        vm.prank(ATTACKER_CONTRACT);
        TOKEN.transfer(address(exploit), preheld);
    }

    /// Control: the original code pays ~74.31 BNB out of LikwidVault for pre-held TOKEN.
    function test_vulnerable_vaultDrained() public {
        (LikwidExploit exploit,) = _deployExploit();
        uint256 vaultBefore = VAULT.balance;
        uint256 before = address(this).balance;

        exploit.run();

        uint256 gained = address(this).balance - before;
        emit log_named_decimal_uint("vulnerable: BNB gained by attacker", gained, 18);
        emit log_named_decimal_uint("vulnerable: BNB lost by LikwidVault", vaultBefore - VAULT.balance, 18);
        assertApproxEqAbs(gained, 74.310377810e18, 0.01e18, "vulnerable run should drain ~74.31 BNB");
        assertEq(vaultBefore - VAULT.balance, gained, "the BNB comes out of LikwidVault");
    }

    /// The same attack against the patched code: the first leverage == 0 addMargin reverts.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (LikwidExploit exploit, uint256 preheld) = _deployExploit();
        uint256 vaultBnbBefore = VAULT.balance;
        uint256 vaultTokenBefore = TOKEN.balanceOf(VAULT);
        uint256 before = address(this).balance;

        vm.expectRevert(INVALID_LEVERAGE);
        exploit.run();

        emit log_named_decimal_uint("patched: LikwidVault BNB (unchanged)", VAULT.balance, 18);
        assertEq(VAULT.balance, vaultBnbBefore, "vault BNB must be untouched");
        assertEq(TOKEN.balanceOf(VAULT), vaultTokenBefore, "no collateral was posted");
        assertEq(address(this).balance, before, "attacker gains nothing");
        assertEq(address(exploit).balance, 0, "exploit holds no BNB");
        assertEq(TOKEN.balanceOf(address(exploit)), preheld, "exploit keeps its TOKEN");
    }

    function _open(address user, uint256 margin) internal returns (uint256 tokenId, uint256 borrowAmount) {
        ILikwidMarginPosition.PoolKey memory key = ILikwidMarginPosition.PoolKey({
            currency0: address(0), currency1: address(TOKEN), fee: 3000, marginFee: 2500
        });
        vm.prank(user);
        (tokenId, borrowAmount,) = MP.addMargin(
            key,
            ILikwidMarginPosition.CreateParams({
                marginForOne: true,
                leverage: 2,
                marginAmount: margin,
                borrowAmount: 0,
                borrowAmountMax: 0,
                recipient: user,
                deadline: block.timestamp + 1000
            })
        );
    }

    /// An honest leveraged position (leverage 2, TOKEN margin) still opens on the patched code,
    /// and it trades against the pair: an identical second position is quoted differently.
    function test_patched_leveragedMarginStillWorks() public {
        _applyPatch();
        address user = makeAddr("user");
        uint256 margin = 100_000e18;
        vm.prank(ATTACKER_CONTRACT);
        TOKEN.transfer(user, 2 * margin);
        vm.prank(user);
        TOKEN.approve(address(MP), type(uint256).max);

        uint256 vaultTokenBefore = TOKEN.balanceOf(VAULT);
        (uint256 id1, uint256 borrow1) = _open(user, margin);
        (uint256 id2, uint256 borrow2) = _open(user, margin);

        emit log_named_decimal_uint("patched: position 1 BNB debt", borrow1, 18);
        emit log_named_decimal_uint("patched: position 2 BNB debt", borrow2, 18);
        assertEq(IMarginPositionView(address(MP)).ownerOf(id1), user, "position 1 minted to user");
        assertEq(IMarginPositionView(address(MP)).ownerOf(id2), user, "position 2 minted to user");
        assertGt(borrow1, 0, "leveraged position takes BNB debt");
        assertTrue(borrow2 != borrow1, "the swap moved pairReserves, so the next quote differs");
        assertEq(TOKEN.balanceOf(user), 0, "margin pulled from the user");
        assertEq(TOKEN.balanceOf(VAULT), vaultTokenBefore + 2 * margin, "margin settled into the vault");
    }

    /// leverage == 0 is refused for honest users too (the protocol removed borrow mode).
    function test_patched_borrowModeRejected() public {
        _applyPatch();
        address user = makeAddr("user");
        vm.prank(ATTACKER_CONTRACT);
        TOKEN.transfer(user, 100_000e18);
        vm.prank(user);
        TOKEN.approve(address(MP), type(uint256).max);
        ILikwidMarginPosition.PoolKey memory key = ILikwidMarginPosition.PoolKey({
            currency0: address(0), currency1: address(TOKEN), fee: 3000, marginFee: 2500
        });
        vm.prank(user);
        vm.expectRevert(INVALID_LEVERAGE);
        MP.addMargin(
            key,
            ILikwidMarginPosition.CreateParams({
                marginForOne: true,
                leverage: 0,
                marginAmount: 100_000e18,
                borrowAmount: 1,
                borrowAmountMax: 0,
                recipient: user,
                deadline: block.timestamp + 1000
            })
        );
    }

    receive() external payable {}
}
