// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PledgeManager.pledge() always
// pledges from msg.sender and no longer reads data.signer, the fix Remora shipped in commit
// e3bda7c. Everything else is byte-for-byte the vulnerable file, including the Exploit.
import {
    Exploit,
    MiniToken,
    PledgeManager,
    VictimActor
} from "../patch/src/test/61175-attacker-can-make-pledge-on-behalf-of-users-if-those-users.sol";

// Patch verification for finding 61175 (pledge on behalf of any account with an open approval).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61175-attacker-can-make-pledge-on-behalf-of-users-if-those-users_exp.sol.
//
// Run offline: cd 61175-attacker-can-make-pledge-on-behalf-of-users-if-those-users_exp && forge test --offline -vv
contract Finding61175PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    uint256 internal constant AMOUNT = 1_000e6;

    function _data(address signer, uint256 amount) internal pure returns (PledgeManager.PledgeData memory) {
        return PledgeManager.PledgeData({
            signer: signer,
            stablecoinAmount: amount,
            usePermit: false,
            permitV: 0,
            permitR: bytes32(0),
            permitS: bytes32(0)
        });
    }

    /// Same attack, patched manager. The PoC's run() reverts: pledge() now pulls from the
    /// caller (the Exploit), which has no approval. Then the same steps by hand, to assert
    /// the victim's funds: the victim keeps all 1,000 USDX and nothing is pledged for it.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("ERC20: insufficient allowance"));
        e.run();
        assertEq(address(e.stable()), address(0), "whole run rolled back");
        assertEq(e.attackerProfit(), 0, "no profit recorded");

        // Same preconditions as the PoC: victim holds 1,000 USDX with an open max approval.
        MiniToken stable = new MiniToken("USD Stable", "USDX");
        PledgeManager manager = new PledgeManager(address(stable));
        VictimActor victim = new VictimActor();
        stable.mint(address(victim), AMOUNT);
        victim.approveManager(stable, address(manager));

        // Attacker names the victim as signer: the pull now targets the attacker itself.
        vm.prank(ATTACKER);
        vm.expectRevert(bytes("ERC20: insufficient allowance"));
        manager.pledge(_data(address(victim), AMOUNT));

        assertEq(stable.balanceOf(address(victim)), AMOUNT, "victim keeps 1,000 USDX");
        assertEq(stable.allowance(address(victim), address(manager)), type(uint256).max, "approval untouched");
        assertEq(stable.balanceOf(address(manager)), 0, "nothing pulled into the manager");
        assertEq(manager.pledgedOf(address(victim)), 0, "no pledge booked for the victim");
        assertEq(stable.balanceOf(ATTACKER), 0, "attacker got nothing");
    }

    /// An honest user still pledges their own tokens through their own approval.
    function test_patched_honestPledgeStillWorks() public {
        MiniToken stable = new MiniToken("USD Stable", "USDX");
        PledgeManager manager = new PledgeManager(address(stable));
        address user = makeAddr("user");
        stable.mint(user, 500e6);

        vm.startPrank(user);
        stable.approve(address(manager), type(uint256).max);
        manager.pledge(_data(user, 500e6));
        vm.stopPrank();

        assertEq(manager.pledgedOf(user), 500e6, "pledge booked for the caller");
        assertEq(stable.balanceOf(address(manager)), 500e6, "tokens moved to the manager");
        assertEq(stable.balanceOf(user), 0, "user paid their own tokens");
    }

    /// data.signer no longer chooses whose tokens are spent: a funded user who names the
    /// victim pledges from their own balance, and the victim's open approval stays unused.
    function test_patched_signerFieldIgnored() public {
        MiniToken stable = new MiniToken("USD Stable", "USDX");
        PledgeManager manager = new PledgeManager(address(stable));
        VictimActor victim = new VictimActor();
        stable.mint(address(victim), AMOUNT);
        victim.approveManager(stable, address(manager));

        address user = makeAddr("user");
        stable.mint(user, 200e6);
        vm.startPrank(user);
        stable.approve(address(manager), 200e6);
        manager.pledge(_data(address(victim), 200e6));
        vm.stopPrank();

        assertEq(manager.pledgedOf(user), 200e6, "pledge credited to the caller");
        assertEq(manager.pledgedOf(address(victim)), 0, "nothing credited to the named signer");
        assertEq(stable.balanceOf(user), 0, "caller's tokens pulled");
        assertEq(stable.balanceOf(address(victim)), AMOUNT, "victim's tokens untouched");
    }
}
