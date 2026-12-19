// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Locke records
// isIncentiveToken[token] in createIncentive and arbitraryCall rejects those
// callees forever, the permanent flag Locke shipped as Incentive.flag.
// Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the attack it runs.
import "../patch/src/test/42395-h-04-improper-implementation-of-arbitrarycall-allows-protoco.sol";

/// @dev Harmless arbitraryCall target: records that governance reached it.
contract Airdrop {
    bool public claimed;

    function claim() external {
        claimed = true;
    }
}

// Patch verification for finding 42395 (arbitraryCall drains leftover incentive-
// token allowances after claim). The control (the attack succeeds on the original
// code) is the PoC's own test,
// test/42395-h-04-improper-implementation-of-arbitrarycall-allows-protoco_exp.sol.
//
// Run offline: forge test --offline -vv
contract StreamingArbitraryCallPatchTest is Test {
    /// Same attack, patched Locke: arbitraryCall reverts because USDC is still
    /// marked as an incentive token, so Alice's residual balance is untouched.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 usdc = e.usdc();
        Alice alice = e.alice();

        assertEq(usdc.balanceOf(address(alice)), e.ALICE_REMAINING(), "setup: Alice residual");
        assertTrue(e.stream().isIncentiveToken(address(usdc)), "setup: USDC marked incentive");
        assertEq(e.stream().incentives(address(usdc)), 0, "setup: incentive amount claimed");

        vm.expectRevert(bytes("inc"));
        e.run();

        assertEq(usdc.balanceOf(address(alice)), e.ALICE_REMAINING(), "Alice keeps residual");
        assertEq(usdc.balanceOf(e.ATTACKER()), 0, "attacker got nothing");
        assertEq(
            usdc.allowance(address(alice), address(e.stream())),
            type(uint256).max - e.INCENTIVE(),
            "allowance unused beyond the claimed incentive"
        );
    }

    /// Honest flow still works: create and claim an incentive, then governance
    /// can arbitraryCall a contract that was never an incentive token.
    function test_patched_incentiveAndAirdropCallStillWork() public {
        MockERC20 dep = new MockERC20("DEP", "DEP");
        MockERC20 rew = new MockERC20("RWD", "RWD");
        MockERC20 usdc = new MockERC20("USDC", "USDC");
        Locke stream = new Locke(address(this), address(this), address(dep), address(rew));
        Airdrop drop = new Airdrop();

        usdc.mint(address(this), 1000e6);
        usdc.approve(address(stream), type(uint256).max);
        stream.createIncentive(address(usdc), 1000e6);
        assertEq(stream.incentives(address(usdc)), 1000e6, "incentive recorded");
        assertTrue(stream.isIncentiveToken(address(usdc)), "flag set");
        assertEq(usdc.balanceOf(address(stream)), 1000e6, "stream holds incentive");

        stream.claimIncentive(address(usdc), address(this));
        assertEq(stream.incentives(address(usdc)), 0, "amount cleared");
        assertTrue(stream.isIncentiveToken(address(usdc)), "flag stays after claim");
        assertEq(usdc.balanceOf(address(this)), 1000e6, "creator received incentive");

        stream.arbitraryCall(address(drop), abi.encodeWithSignature("claim()"));
        assertTrue(drop.claimed(), "gov claimed airdrop on a non-incentive callee");

        vm.expectRevert(bytes("inc"));
        stream.arbitraryCall(
            address(usdc),
            abi.encodeWithSignature("transferFrom(address,address,uint256)", address(this), address(0xBEEF), 1)
        );
    }
}
