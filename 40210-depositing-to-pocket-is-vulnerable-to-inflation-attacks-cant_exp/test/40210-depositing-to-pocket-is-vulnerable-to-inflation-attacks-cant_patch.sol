// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Pocket.deposit mints
// 1e6 shares per wei on the first deposit (Cryptex commit 18949206, DECIMAL_OFFSET)
// and refuses a deposit that would mint 0 shares (Cryptex commit e5b73f33,
// ZeroSharesMinted). Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import {Exploit, Collateral, Pocket, Alice} from
    "../patch/src/test/40210-depositing-to-pocket-is-vulnerable-to-inflation-attacks-cant.sol";

// Patch verification for finding 40210 (donation rounds the next Pocket deposit to 0).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/40210-depositing-to-pocket-is-vulnerable-to-inflation-attacks-cant_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding40210PatchTest is Test {
    /// Same attack, patched Pocket: Alice's 1e18 deposit mints 999999 shares instead
    /// of 0, so the exploit's own check that she got 0 shares reverts and the whole
    /// run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Collateral token = e.token();
        Pocket pocket = e.pocket();
        address alice = address(e.alice());

        vm.expectRevert(bytes("alice shares"));
        e.run();

        // Nothing moved: Alice keeps her 1e18, Bob keeps his 1e18 + 1, the pocket is empty.
        assertEq(token.balanceOf(alice), 1e18, "alice keeps her deposit");
        assertEq(token.balanceOf(address(e)), 1e18 + 1, "bob gained nothing");
        assertEq(token.balanceOf(address(pocket)), 0, "pocket untouched");
        assertEq(pocket.totalSupply(), 0, "no shares");
    }

    /// The same four steps without the exploit's checks: Alice now holds a claim on
    /// her deposit, and Bob's withdraw returns his 1 wei + 1e18 donation plus at most
    /// a rounding remainder (5e11 wei), not Alice's 1e18.
    function test_patched_donationNoLongerZeroesTheVictim() public {
        Collateral token = new Collateral();
        Pocket pocket = new Pocket(token, false);
        Alice alice = new Alice();
        token.mint(address(this), 1e18 + 1);
        token.mint(address(alice), 1e18);
        token.approve(address(pocket), type(uint256).max);

        uint256 bobShares = pocket.deposit(1);
        assertEq(bobShares, 1e6, "1 wei mints 1e6 shares");
        token.transfer(address(pocket), 1e18);
        uint256 aliceShares = alice.deposit(pocket, token, 1e18);
        assertEq(aliceShares, 999_999, "alice mints 999999 shares, not 0");

        uint256 bobOut = pocket.withdraw(bobShares);
        uint256 bobGain = bobOut - (1e18 + 1);
        assertLt(bobGain, 1e12, "bob's gain is a rounding remainder");
        assertGt(token.balanceOf(address(pocket)), 0.9999e18, "alice's claim stays in the pocket");

        uint256 aliceOut = alice_withdraw(pocket, alice, aliceShares);
        assertEq(token.balanceOf(address(pocket)), 0, "pocket emptied");
        assertEq(aliceOut + bobOut, 2e18 + 1, "every wei accounted for");
        console2.log("alice shares", aliceShares);
        console2.log("bob out", bobOut);
        console2.log("bob gain (wei)", bobGain);
        console2.log("alice out", aliceOut);
    }

    /// A donation large enough to round Alice to 0 shares even with the offset
    /// (>= 1e6 x her deposit) now makes her deposit revert instead of taking her tokens.
    function test_patched_zeroShareDepositReverts() public {
        Collateral token = new Collateral();
        Pocket pocket = new Pocket(token, false);
        Alice alice = new Alice();
        token.mint(address(this), 1e24 + 1);
        token.mint(address(alice), 1e18);
        token.approve(address(pocket), type(uint256).max);

        pocket.deposit(1);
        token.transfer(address(pocket), 1e24);
        vm.expectRevert(bytes("zero shares"));
        alice.deposit(pocket, token, 1e18);
        assertEq(token.balanceOf(address(alice)), 1e18, "alice keeps her tokens");
    }

    /// Honest deposits and withdrawals still work and stay proportional.
    function test_patched_depositWithdrawStillWork() public {
        Collateral token = new Collateral();
        Pocket pocket = new Pocket(token, false);
        token.mint(address(this), 300e18);
        token.approve(address(pocket), type(uint256).max);

        uint256 s1 = pocket.deposit(100e18);
        assertEq(s1, 100e18 * 1e6, "first deposit: 1e6 shares per wei");
        uint256 s2 = pocket.deposit(200e18);
        assertEq(s2, 2 * s1, "second deposit at the same price");
        assertEq(pocket.totalSupply(), 3 * s1, "supply");

        assertEq(pocket.withdraw(s1), 100e18, "withdraw first deposit");
        assertEq(pocket.withdraw(s2), 200e18, "withdraw second deposit");
        assertEq(token.balanceOf(address(this)), 300e18, "all collateral back");
        assertEq(pocket.totalSupply(), 0, "no shares left");
    }

    function alice_withdraw(Pocket pocket, Alice alice, uint256 shares) internal returns (uint256 out) {
        // Alice is a contract without a withdraw helper; act as her for the call.
        vm.prank(address(alice));
        out = pocket.withdraw(shares);
    }
}
