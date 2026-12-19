// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): UniswapV3Staking
// implements onERC721Received and returns msg.sig, the function Pashov H-05
// recommends. Everything else is byte-for-byte the vulnerable file, including
// UniswapV3StakingFixed and the Exploit that still requires stake to revert.
import "../patch/src/test/41692-h-05-users-cannot-stake-in-univ3staking-pashov-audit-group-n.sol";

// Patch verification for finding 41692 (UniswapV3Staking.stake cannot receive the LP NFT).
// The control (stake reverts on the original code) is the PoC's own test,
// test/41692-h-05-users-cannot-stake-in-univ3staking-pashov-audit-group-n_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41692PatchTest is Test {
    bytes4 internal constant RECEIVER = bytes4(keccak256("onERC721Received(address,address,uint256,bytes)"));

    /// Same run, patched staking contract: stake accepts token 7, so the exploit's
    /// require that the transfer failed reverts and the LP mint rolls back. The same
    /// note and NFT can then be staked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("stake did not revert"));
        e.run();

        (uint256 recorded,,, bool isStaked) = e.staking().stakes(1);
        assertEq(e.pm().ownerOf(7), address(e), "NFT still with the user after rollback");
        assertEq(recorded, 0, "stake write rolled back with run()");
        assertFalse(isStaked, "not staked after rollback");
        assertEq(e.lp().balanceOf(address(e)), 0, "LP mint rolled back");

        vm.startPrank(address(e));
        e.pm().approve(address(e.staking()), 7);
        e.staking().stake(1, 7);
        vm.stopPrank();

        uint256 tokenId;
        (recorded,, tokenId, isStaked) = e.staking().stakes(1);
        assertEq(e.pm().ownerOf(7), address(e.staking()), "NFT custodied");
        assertEq(recorded, 1_000_000, "liquidity recorded");
        assertEq(tokenId, 7, "token id");
        assertTrue(isStaked, "staked");
        emit log_named_uint("staked_liquidity", recorded);
        emit log_named_address("nft_holder", e.pm().ownerOf(7));
    }

    /// An honest note owner can stake once. The receiver selector matches the
    /// position manager's check, a second stake of the same note reverts, and a
    /// non-owner cannot stake it.
    function test_patched_stakeRecordsThePosition() public {
        Note note = new Note();
        PositionManager pm = new PositionManager();
        UniswapV3Staking staking = new UniswapV3Staking(note, pm);
        note.mint(address(this), 1);
        pm.mint(address(this), 7);
        pm.approve(address(staking), 7);

        assertEq(staking.onERC721Received(address(this), address(this), 7, ""), RECEIVER, "selector");

        staking.stake(1, 7);

        (uint256 recorded, uint256 lastRewardTime, uint256 tokenId, bool isStaked) = staking.stakes(1);
        assertEq(pm.ownerOf(7), address(staking), "NFT custodied");
        assertEq(recorded, 1_000_000, "liquidity recorded");
        assertEq(lastRewardTime, block.timestamp, "reward time");
        assertEq(tokenId, 7, "token id");
        assertTrue(isStaked, "staked");
        assertEq(pm.LIQUIDITY(), 1_000_000, "position liquidity");

        vm.expectRevert(bytes("Note already used for staking"));
        staking.stake(1, 7);

        vm.expectRevert(bytes("You are not the Note owner"));
        vm.prank(address(0xBEEF));
        staking.stake(1, 7);

        emit log_named_uint("recorded_liquidity", recorded);
        emit log_named_address("nft_holder", pm.ownerOf(7));
    }
}
