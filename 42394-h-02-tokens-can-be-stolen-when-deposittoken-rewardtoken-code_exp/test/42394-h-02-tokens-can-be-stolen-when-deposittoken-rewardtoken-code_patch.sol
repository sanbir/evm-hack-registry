// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Locke.recoverTokens
// subtracts the reward inventory when depositToken == rewardToken, the same-token
// excess formula recommended in Code4rena H-02. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/42394-h-02-tokens-can-be-stolen-when-deposittoken-rewardtoken-code.sol";

// Patch verification for finding 42394 (recoverTokens steals rewards when
// depositToken == rewardToken). The control (the attack succeeds on the original
// code) is the PoC's own test,
// test/42394-h-02-tokens-can-be-stolen-when-deposittoken-rewardtoken-code_exp.sol.
//
// Run offline: forge test --offline -vv
contract StreamingSameTokenRecoverPatchTest is Test {
    /// Same attack, patched Locke: recoverTokens pays 0, so the exploit's check
    /// that it stole the 500 reward tokens reverts and the stream keeps them.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 token = e.token();
        Locke stream = e.stream();

        vm.expectRevert(bytes("should steal full reward inventory"));
        e.run();

        // Constructor seed is intact: 1000 deposits + 500 rewards still in the stream.
        assertEq(token.balanceOf(address(stream)), 1500, "stream keeps deposits and rewards");
        assertEq(token.balanceOf(address(e)), 0, "creator stole nothing");
        assertEq(stream.depositTokenAmount(), 1000, "deposit accounting");
        assertEq(stream.rewardTokenAmount(), 500, "reward accounting");
    }

    /// recoverTokens still pays the creator tokens that sit above the reserved
    /// deposit and reward inventory, and leaves those reserved amounts in the stream.
    function test_patched_recoverPaysOnlyStrayExcess() public {
        MockERC20 token = new MockERC20();
        Locke stream = new Locke(address(this), address(token));
        stream.seed(1000, 500);
        token.mint(address(stream), 50);

        stream.recoverTokens(address(token), address(this));

        assertEq(token.balanceOf(address(this)), 50, "creator recovered only the stray 50");
        assertEq(token.balanceOf(address(stream)), 1500, "deposits and rewards stay");
        assertEq(stream.rewardTokenAmount(), 500, "reward inventory unchanged");
        assertEq(stream.depositTokenAmount(), 1000, "deposit inventory unchanged");
    }
}
