// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LPStaking.emergencyWithdraw
// zeros user.amount and user.rewardDebt before transferring the cached LP, the order
// Stargate shipped. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/56308-reentrancy-attack-in-emergencywithdraw-function-zokyo-none-s.sol";

// Patch verification for finding 56308 (LPStaking.emergencyWithdraw pays before clearing).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/56308-reentrancy-attack-in-emergencywithdraw-function-zokyo-none-s_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56308PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;

    /// Same attack, patched staking: the re-entry pays 0, so run()'s
    /// require(received == 200) reverts and the extra 100 LP is never taken.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("double withdraw"));
        e.run();

        // run() rolled back, so replay the same deposits and re-entrant withdraw
        // against a fresh patched LPStaking and inspect the victim's funds.
        LPToken lp = new LPToken();
        LPStaking staking = new LPStaking(lp);
        Victim victim = new Victim();
        AttackReenterer attacker = new AttackReenterer();

        lp.mint(address(victim), 1_000 ether);
        victim.fund(staking, lp, 1_000 ether);
        lp.mint(address(attacker), 100 ether);
        attacker.poke(staking, lp, 100 ether);

        assertEq(lp.balanceOf(address(attacker)), 100 ether, "attacker kept only own stake");
        assertEq(lp.balanceOf(address(staking)), 1_000 ether, "victim 1000 LP still in staking");
        assertEq(attacker.rounds(), 1, "reentry still happened");
        (uint256 victimAmount,) = staking.userInfo(0, address(victim));
        (uint256 attackerAmount,) = staking.userInfo(0, address(attacker));
        assertEq(victimAmount, 1_000 ether, "victim amount intact");
        assertEq(attackerAmount, 0, "attacker amount cleared");
        assertEq(lp.balanceOf(ATTACKER), 0, "profit receiver got nothing");
    }

    /// An honest staker can still deposit and emergencyWithdraw the recorded amount.
    function test_patched_honestEmergencyWithdrawPaysOnce() public {
        LPToken lp = new LPToken();
        LPStaking staking = new LPStaking(lp);

        lp.mint(address(this), 250 ether);
        lp.approve(address(staking), 250 ether);
        staking.deposit(0, 250 ether);

        (uint256 recorded,) = staking.userInfo(0, address(this));
        assertEq(recorded, 250 ether, "deposit recorded");
        assertEq(lp.balanceOf(address(staking)), 250 ether, "staking holds the deposit");

        staking.emergencyWithdraw(0);

        (uint256 afterAmt, uint256 afterDebt) = staking.userInfo(0, address(this));
        assertEq(afterAmt, 0, "amount cleared");
        assertEq(afterDebt, 0, "rewardDebt cleared");
        assertEq(lp.balanceOf(address(this)), 250 ether, "honest user got the stake back");
        assertEq(lp.balanceOf(address(staking)), 0, "staking emptied");
        assertEq(staking.emergencyCalls(), 1, "one withdraw");
        assertEq(staking.lastUserAmount(), 250 ether, "paid the cached amount");
    }
}

contract AttackReenterer {
    uint256 public rounds;
    LPToken public lp;
    LPStaking public staking;

    function poke(LPStaking s, LPToken token, uint256 amount) external {
        lp = token;
        staking = s;
        token.approve(address(s), amount);
        s.deposit(0, amount);
        s.emergencyWithdraw(0);
    }

    function onLP(address, uint256) external {
        if (address(lp) == address(0) || msg.sender != address(lp)) return;
        if (rounds >= 1) return;
        rounds += 1;
        staking.emergencyWithdraw(0);
    }
}
