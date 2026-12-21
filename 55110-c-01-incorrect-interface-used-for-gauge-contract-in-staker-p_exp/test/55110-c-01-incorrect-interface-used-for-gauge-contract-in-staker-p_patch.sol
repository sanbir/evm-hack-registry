// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy (patch/fix.diff): IGauge.getReward takes (account, recipient)
// and _fetchRewards calls gauge.getReward(address(this), address(this)), the
// Pashov C-01 recommendation. Everything else is the vulnerable file, including
// Exploit.run and its require that withdraw must fail.
import {
    Collateral,
    Exploit,
    IGauge,
    RewardVault,
    Staker
} from "../patch/src/test/55110-c-01-incorrect-interface-used-for-gauge-contract-in-staker-p.sol";

// Patch verification for finding 55110 (Staker calls the one-argument getReward).
// The control (withdraw reverts and 5 stays on the original code) is the PoC's own
// test, test/55110-c-01-incorrect-interface-used-for-gauge-contract-in-staker-p_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55110PatchTest is Test {
    /// Same run, patched staker: getReward(account, recipient) succeeds, so the
    /// exploit's check that withdraw reverted fails and the funding is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("withdraw should revert"));
        e.run();

        assertEq(e.stuck(), 0, "reverted run recorded nothing");
        assertEq(e.paid(), 0, "reverted run paid nothing");
        assertFalse(e.withdrew(), "flag stays false");
        assertEq(e.token().balanceOf(address(e.staker())), 0, "staker empty after rollback");
        assertEq(e.token().balanceOf(address(e.vault())), 0, "vault empty after rollback");

        // The same funding, without the "withdraw must fail" check: the stake leaves.
        Collateral token = e.token();
        Staker staker = e.staker();
        token.mint(address(staker), 5 ether);
        token.mint(address(e.vault()), 5 ether);
        staker.deposit(5 ether);
        staker.withdraw(address(this));

        assertEq(token.balanceOf(address(this)), 5 ether, "stake returned");
        assertEq(token.balanceOf(address(staker)), 5 ether, "reward credited to the staker");
        assertEq(staker.locked(), 0, "unlocked");
        assertEq(token.balanceOf(address(e.vault())), 0, "vault paid");
        console2.log("patched withdraw user");
        console2.log(token.balanceOf(address(this)));
        console2.log("patched withdraw staker");
        console2.log(token.balanceOf(address(staker)));
    }

    /// Deposits add into locked. withdraw pays that recorded amount to the caller
    /// and leaves the reward balance on the staker.
    function test_patched_withdrawPaysRecordedStake() public {
        Collateral token = new Collateral();
        RewardVault vault = new RewardVault(token);
        Staker staker = new Staker(token, IGauge(address(vault)));
        token.mint(address(staker), 7 ether);
        token.mint(address(vault), 5 ether);

        staker.deposit(3 ether);
        staker.deposit(4 ether);
        assertEq(staker.locked(), 7 ether, "deposits add");

        staker.withdraw(address(this));
        assertEq(token.balanceOf(address(this)), 7 ether, "recorded stake paid");
        assertEq(token.balanceOf(address(staker)), 5 ether, "reward stays on the staker");
        assertEq(staker.locked(), 0, "cleared");
        assertEq(token.balanceOf(address(vault)), 0, "reward moved");
        console2.log("recorded stake paid");
        console2.log(token.balanceOf(address(this)));
    }
}
