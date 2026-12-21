// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): stake() still
// averages the two unlock times, then floors the result at the existing
// unlock and the new unlock, the fix Sapien shipped in commit c926eed.
// Everything else is byte-for-byte the vulnerable file, including Exploit.
import "../patch/src/test/62026-lockup-period-for-unstaking-can-be-decreased-by-staking-agai.sol";

// Patch verification for finding 62026 (a shorter top-up pulls the unlock forward).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62026-lockup-period-for-unstaking-can-be-decreased-by-staking-agai_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62026PatchTest is Test {
    /// Same attack, patched vault: the 30-day top-up cannot move the unlock
    /// earlier, so Exploit.run()'s own assertion reverts and nothing stays staked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SapienVault vault = e.vault();
        Token token = e.token();

        vm.expectRevert(bytes("unlock moved earlier"));
        e.run();

        (uint256 amount, uint256 unlock) = vault.positions(address(e));
        assertEq(amount, 0, "run reverted, nothing staked");
        assertEq(unlock, 0, "no unlock stored");
        assertEq(token.balanceOf(address(vault)), 0, "vault holds no tokens");
        assertEq(token.balanceOf(address(e)), 0, "exploit holds no tokens");
        console2.log("patched vault balance", token.balanceOf(address(vault)));
    }

    /// Honest stakes still work: a first lock, an equal-duration top-up, a
    /// shorter top-up that leaves the unlock in place, and a longer top-up
    /// that extends it.
    function test_patched_stakeAndTopUpStillWork() public {
        Token token = new Token();
        SapienVault vault = new SapienVault(token, false);
        token.mint(address(this), 20_000 ether);
        token.approve(address(vault), 20_000 ether);

        vault.stake(1000 ether, 365 days);
        (uint256 amount1, uint256 unlock1) = vault.positions(address(this));
        assertEq(amount1, 1000 ether, "first amount");
        assertEq(unlock1, block.timestamp + 365 days, "first unlock");

        vault.stake(1000 ether, 365 days);
        (uint256 amount2, uint256 unlock2) = vault.positions(address(this));
        assertEq(amount2, 2000 ether, "equal top-up amount");
        assertEq(unlock2, unlock1, "equal top-up keeps unlock");

        vault.stake(10_000 ether, 30 days);
        (uint256 amount3, uint256 unlock3) = vault.positions(address(this));
        assertEq(amount3, 12_000 ether, "shorter top-up accepted");
        assertEq(unlock3, unlock1, "shorter top-up cannot shorten unlock");

        vault.stake(1000 ether, 400 days);
        (uint256 amount4, uint256 unlock4) = vault.positions(address(this));
        assertEq(amount4, 13_000 ether, "longer top-up amount");
        assertEq(unlock4, block.timestamp + 400 days, "longer top-up extends unlock");
        assertEq(token.balanceOf(address(vault)), 13_000 ether, "vault holds the stakes");
        console2.log("honest unlock kept", unlock3);
        console2.log("honest amount", amount4);
    }
}
