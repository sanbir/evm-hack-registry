// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Exploit.run scales the
// 18-decimal call value to the 6-decimal token with ceil division by SCALE, the
// conversion Across shipped in PR #589. Everything else is byte-for-byte the
// vulnerable file, including GasScaled and the PoC harness checks that still
// expect the unscaled 2e16 pull.
import "../patch/src/test/56752-wrong-scaling-for-amount-of-gas-tokens-openzeppelin-none-acr.sol";

// Patch verification for finding 56752 (custom gas token fee withdrawn at 18-decimal scale).
// The control (the unscaled pull happens on the original code) is the PoC's own test,
// test/56752-wrong-scaling-for-amount-of-gas-tokens-openzeppelin-none-acr_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56752PatchTest is Test {
    address internal constant FUNDER = 0x5555555555555555555555555555555555555555;
    address internal constant INBOX = 0x4444444444444444444444444444444444444444;

    /// Same run, patched adapter: the funder is charged 20000 units, so the
    /// harness check pulled == 2e16 reverts and the overcharge is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("pulled"));
        e.run();

        // The run was rolled back: the funder still holds the 2e16 seed and the inbox is empty.
        assertEq(e.balanceOf(FUNDER), 2e16, "funder intact");
        assertEq(e.balanceOf(INBOX), 0, "inbox got nothing");
        assertEq(e.pulled(), 0, "pulled rolled back");
        assertEq(e.requiredL1CallValue(), 0, "call value rolled back");
    }

    /// Honest relay through the patched scaling: a 2e16 18-decimal fee withdraws
    /// 20000 units of the 6-decimal token. The PoC harness on Exploit.run() still
    /// demands the unscaled 2e16 pull, so this helper repeats those patched lines
    /// without the demonstration checks. GasScaled, left unchanged, still withdraws 20000.
    function test_patched_scaledFeeLeavesFunderRemainder() public {
        HonestScaledRelay honest = new HonestScaledRelay();
        honest.run();

        assertEq(honest.requiredL1CallValue(), 2e16, "18-decimal fee unchanged");
        assertEq(honest.pulled(), 20_000, "scaled withdraw");
        assertEq(honest.balanceOf(INBOX), 20_000, "inbox fair");
        assertEq(honest.balanceOf(FUNDER), 2e16 - 20_000, "funder keeps the rest");

        GasScaled control = new GasScaled();
        control.run();
        assertEq(control.pulled(), 20_000, "control still withdraws 20000");
        assertEq(control.balanceOf(FUNDER), 2e16 - 20_000, "control funder remainder");
    }
}

/// Same fee and withdraw lines as the patched Exploit.run(), without the PoC
/// harness that still asserts the unscaled 2e16 pull.
contract HonestScaledRelay {
    uint256 public constant L2_MAX_SUBMISSION_COST = 0.01 ether;
    uint256 public constant L2_GAS_PRICE = 5e9;
    uint32 public constant RELAY_MESSAGE_L2_GAS_LIMIT = 2_000_000;
    uint256 public constant SCALE = 1e12;

    address public constant FUNDER = 0x5555555555555555555555555555555555555555;
    address public constant INBOX = 0x4444444444444444444444444444444444444444;

    mapping(address => uint256) public balanceOf;
    uint256 public requiredL1CallValue;
    uint256 public pulled;

    constructor() {
        balanceOf[FUNDER] = 2e16;
    }

    function run() external {
        requiredL1CallValue = L2_MAX_SUBMISSION_COST + L2_GAS_PRICE * uint256(RELAY_MESSAGE_L2_GAS_LIMIT);
        pulled = (requiredL1CallValue + SCALE - 1) / SCALE;
        balanceOf[FUNDER] -= pulled;
        balanceOf[INBOX] += pulled;
    }
}
