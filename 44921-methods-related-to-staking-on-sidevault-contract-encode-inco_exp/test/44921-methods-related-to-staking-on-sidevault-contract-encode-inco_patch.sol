// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SideVault.stakingAccountDeposit
// encodes stakingAccountDeposit(address,(address,uint8,bool),uint256), the function the
// staking vault implements, and approves the staking vault to pull the stake. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/44921-methods-related-to-staking-on-sidevault-contract-encode-inco.sol";

// Patch verification for finding 44921 (Tradable SideVault encodes marginAccountDeposit
// for the staking vault). The control (the stake is stranded on the original code) is the
// PoC's own test, test/44921-methods-related-to-staking-on-sidevault-contract-encode-inco_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44921PatchTest is Test {
    /// Same run, patched side vault: the relay succeeds, so the run's check that the
    /// relay failed reverts with "relayed" and nothing is stranded.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        StakeToken token = e.token();
        StakingVault staking = e.staking();
        SideVault side = e.side();

        vm.expectRevert(bytes("relayed"));
        e.run();

        // The run was rolled back: no stake is stranded in the side vault.
        assertEq(token.balanceOf(address(side)), 0, "side vault holds nothing");
        assertEq(token.balanceOf(address(e)), 100 ether, "staker keeps its 100");
        assertEq(staking.staked(address(e)), 0, "nothing staked by the reverted run");

        // The same stake, made directly, is now forwarded and credited in full.
        vm.startPrank(address(e));
        token.approve(address(side), 100 ether);
        bool ok = side.stakingAccountDeposit(100 ether);
        vm.stopPrank();
        assertTrue(ok, "relay succeeded");
        assertEq(token.balanceOf(address(side)), 0, "side vault forwarded the 100");
        assertEq(token.balanceOf(address(staking)), 100 ether, "staking vault holds 100");
        assertEq(staking.staked(address(e)), 100 ether, "staker credited 100");
    }

    /// Honest stakers: two users stake through the patched side vault; each is credited
    /// exactly their amount and the side vault keeps nothing.
    function test_patched_stakeIsCreditedOnStakingVault() public {
        StakeToken token = new StakeToken();
        StakingVault staking = new StakingVault(token);
        Messenger messenger = new Messenger();
        SideVault side = new SideVault(token, address(staking), messenger);
        staking.setSide(address(side));

        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        token.mint(alice, 100 ether);
        token.mint(bob, 40 ether);

        vm.startPrank(alice);
        token.approve(address(side), 100 ether);
        assertTrue(side.stakingAccountDeposit(100 ether), "alice relay");
        vm.stopPrank();

        vm.startPrank(bob);
        token.approve(address(side), 40 ether);
        assertTrue(side.stakingAccountDeposit(40 ether), "bob relay");
        vm.stopPrank();

        assertEq(staking.staked(alice), 100 ether, "alice credited 100");
        assertEq(staking.staked(bob), 40 ether, "bob credited 40");
        assertEq(token.balanceOf(address(staking)), 140 ether, "staking vault holds 140");
        assertEq(token.balanceOf(address(side)), 0, "side vault keeps nothing");
        assertEq(token.allowance(address(side), address(staking)), 0, "no leftover allowance");
    }
}
