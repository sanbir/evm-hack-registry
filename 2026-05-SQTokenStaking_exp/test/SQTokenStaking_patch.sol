// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import {Test} from "forge-std/Test.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {SQTokenStakingExploit} from "./SQTokenStaking_exp.sol";

// Patch verification for the SQ Token Staking backdoor (BSC, May 2026).
//
// The fix (patch/fix.diff): Staking's _checkOwner() drops the hardcoded second address
// (0xE746…378e, the attacker's own EOA) and goes back to the stock OpenZeppelin check
// `if (owner() != _msgSender()) revert OwnableUnauthorizedAccount(_msgSender());`.
// patch/runtime/<address>.hex is the patched source (patch/src/Staking.sol) compiled with
// the on-chain contract's exact compiler settings, immutables carried over; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the code the EVM Playground runs in
// "Patched" mode.
//
// Run: _shared/run_poc.sh 2026-05-SQTokenStaking_exp --match-path test/SQTokenStaking_patch.sol -vv

interface IStaking {
    error OwnableUnauthorizedAccount(address account);

    function owner() external view returns (address);
    function transferOwnership(address newOwner) external;
    function bind(address referral) external;
    function setUintArray(uint8 valueType, uint256[] calldata values) external;
    function getUintArray(uint8 valueType) external view returns (uint256[] memory);
    function stakeOwner(address user, uint160 amount, uint40 stakeTime) external;
    function stakeCount(address user) external view returns (uint256);
    function unstake(uint256 index) external returns (uint256);
    function withdrawalTokens(address token, address recipient, uint256 amount) external;
}

// forge-std in this folder predates vm.setEvmVersion; the cheatcode itself exists in forge.
interface IVmEvmVersion {
    function setEvmVersion(string calldata evm) external;
}

contract SQTokenStakingPatchTest is Test {
    address constant ATTACKER = 0xE746c9043Aa0106853c5e4380A9A307Fe385378e;
    address constant EXPLOIT_IMPLEMENTATION = 0x0ECADd99B6A2f5b18a9e05c29074471A5970dd0D;
    address constant REFERRAL = 0x36E11a943ce5227CD31BB5F9eFe03d3De30c1a6B;
    address constant DEAD = 0x000000000000000000000000000000000000dEaD;
    IStaking constant STAKING = IStaking(0x404404A845FFF0201f3a4D419B4839fC419c99F7);
    IERC20 constant SQI = IERC20(0xC7D2FAb3E1f81f3c8FB1669a2f9dff647eaEA3E9);
    IERC20 constant USDT = IERC20(0x55d398326f99059fF775485246999027B3197955);
    string constant PATCHED_RUNTIME = "patch/runtime/0x404404a845fff0201f3a4d419b4839fc419c99f7.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 37272887);
        // foundry.toml pins cancun; current forge only allows vm.attachDelegation (EIP-7702) from prague.
        IVmEvmVersion(address(vm)).setEvmVersion("prague");
        vm.etch(EXPLOIT_IMPLEMENTATION, address(new SQTokenStakingExploit()).code);
        vm.label(ATTACKER, "Attacker");
        vm.label(address(STAKING), "SQ Token Staking");
        vm.label(address(SQI), "SQi");
        vm.label(address(USDT), "USDT");
    }

    function _applyPatch() internal {
        vm.etch(address(STAKING), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The PoC's EIP-7702 setup: the attacker EOA runs the exploit code with msg.sender == tx.origin.
    function _delegateAttacker() internal {
        vm.setNonce(ATTACKER, 7);
        vm.attachDelegation(
            VmSafe.SignedDelegation({
                v: 1,
                r: 0x4914ffc82849065530e73907a8a64a10db847e8f939e22a84500326a4cec11f2,
                s: 0x412037db5dcb2c0bcac631442936105e04f355d1ab5293ea7581e898bdbad72c,
                nonce: 7,
                implementation: EXPLOIT_IMPLEMENTATION
            })
        );
    }

    function _zeroDays() internal pure returns (uint256[] memory d) {
        d = new uint256[](1);
        d[0] = 0;
    }

    /// Control: the original code pays the attacker 346,137.03 USDT (same attack, same block).
    function test_vulnerable_exploitDrainsUsdt() public {
        uint256 usdtBefore = USDT.balanceOf(ATTACKER);
        _delegateAttacker();
        vm.prank(ATTACKER, ATTACKER);
        SQTokenStakingExploit(ATTACKER).attack();
        uint256 profit = USDT.balanceOf(ATTACKER) - usdtBefore;
        emit log_named_decimal_uint("vulnerable: attacker USDT profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: Staking SQi left", SQI.balanceOf(address(STAKING)), 18);
        assertEq(profit, 346_137_034_345_014_454_603_094);
        assertEq(STAKING.owner(), ATTACKER);
    }

    /// The same attack against the patched code reverts on its first owner-only call.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 usdtBefore = USDT.balanceOf(ATTACKER);
        uint256 sqiBefore = SQI.balanceOf(address(STAKING));
        uint256 lockBefore = STAKING.getUintArray(1)[0];

        _delegateAttacker();
        vm.prank(ATTACKER, ATTACKER);
        vm.expectRevert(abi.encodeWithSelector(IStaking.OwnableUnauthorizedAccount.selector, ATTACKER));
        SQTokenStakingExploit(ATTACKER).attack();

        emit log_named_decimal_uint("patched: attacker USDT profit", USDT.balanceOf(ATTACKER) - usdtBefore, 18);
        emit log_named_decimal_uint("patched: Staking SQi kept", SQI.balanceOf(address(STAKING)), 18);
        assertEq(USDT.balanceOf(ATTACKER), usdtBefore, "attacker gains no USDT");
        assertEq(SQI.balanceOf(address(STAKING)), sqiBefore, "Staking keeps its SQi");
        assertEq(STAKING.owner(), DEAD, "ownership not taken");
        assertEq(STAKING.getUintArray(1)[0], lockBefore, "lock period unchanged");
        assertEq(STAKING.stakeCount(ATTACKER), 0, "no fake stake records");
    }

    /// The Playground replays the attack as separate calls from the attacker EOA; each step fails.
    function test_patched_everyOwnerOnlyStepReverts() public {
        _applyPatch();
        uint256 usdtBefore = USDT.balanceOf(ATTACKER);
        uint256 sqiBefore = SQI.balanceOf(address(STAKING));
        bytes memory denied = abi.encodeWithSelector(IStaking.OwnableUnauthorizedAccount.selector, ATTACKER);

        vm.startPrank(ATTACKER, ATTACKER);
        vm.expectRevert(denied);
        STAKING.transferOwnership(ATTACKER);
        STAKING.bind(REFERRAL); // not owner-only: still works
        vm.expectRevert(denied);
        STAKING.setUintArray(1, _zeroDays());
        vm.expectRevert(denied);
        STAKING.stakeOwner(ATTACKER, 90_000 ether, 1_760_134_760);
        vm.expectRevert("Insufficient stake count");
        STAKING.unstake(1);
        vm.expectRevert(denied);
        STAKING.withdrawalTokens(address(SQI), ATTACKER, sqiBefore);
        vm.stopPrank();

        assertEq(USDT.balanceOf(ATTACKER), usdtBefore);
        assertEq(SQI.balanceOf(address(STAKING)), sqiBefore);
    }

    /// The patch keeps the owner role working: the real owner (and only it) can administer.
    function test_patched_realOwnerStillAdministers() public {
        _applyPatch();
        address newOwner = makeAddr("newOwner");

        vm.prank(DEAD);
        STAKING.setUintArray(1, _zeroDays());
        assertEq(STAKING.getUintArray(1)[0], 0, "owner can set the lock period");

        vm.prank(DEAD);
        STAKING.transferOwnership(newOwner);
        assertEq(STAKING.owner(), newOwner);

        uint256 amount = 1_000 ether;
        vm.prank(newOwner);
        STAKING.withdrawalTokens(address(SQI), newOwner, amount);
        assertGt(SQI.balanceOf(newOwner), 0, "owner-only sweep works for the owner");

        // The former backdoor address is now an ordinary account.
        vm.prank(ATTACKER);
        vm.expectRevert(abi.encodeWithSelector(IStaking.OwnableUnauthorizedAccount.selector, ATTACKER));
        STAKING.withdrawalTokens(address(SQI), ATTACKER, amount);
    }
}
