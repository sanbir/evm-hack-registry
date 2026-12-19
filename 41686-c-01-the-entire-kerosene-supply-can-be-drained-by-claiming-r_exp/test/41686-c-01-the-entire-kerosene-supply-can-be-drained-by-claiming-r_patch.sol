// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched copy: _calculateRewards divides the product by 1e18. The Exploit and
// its require(preview == SUPPLY) are unchanged, so the same run() reverts.
import "../patch/src/test/41686-c-01-the-entire-kerosene-supply-can-be-drained-by-claiming-r.sol";

// The control (the unscaled product pays the whole supply) is the PoC's own test,
// test/41686-c-01-the-entire-kerosene-supply-can-be-drained-by-claiming-r_exp.sol.
//
// Run offline:
// forge test --offline -vv
contract Finding41686PatchTest is Test {
    /// Same attack, patched staking: the preview is 1e9 wei, so run() reverts
    /// before claimRewards and the holder keeps the supply.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Kerosene token = e.kerosene();
        assertEq(token.balanceOf(address(e.holder())), e.SUPPLY(), "setup: holder funded");
        assertEq(token.balanceOf(address(e)), 0, "setup: exploit empty");

        vm.expectRevert(bytes("preview is not the supply"));
        e.run();

        assertEq(token.balanceOf(address(e.holder())), e.SUPPLY(), "holder keeps the supply");
        assertEq(token.balanceOf(address(e)), 0, "exploit received nothing");
        assertEq(e.profit(), 0, "profit unset");
        assertEq(token.totalSupply(), e.SUPPLY(), "supply unchanged");
    }

    /// A note owner can still claim. The same 1 wei / 1 second / supply-sized XP
    /// inputs pay 1e9 wei, and a second claim in the same second pays nothing.
    function test_patched_claimPaysScaledReward() public {
        uint256 supply = 1_000_000_000 ether;
        Kerosene token = new Kerosene();
        Notes notes = new Notes();
        DyadXP xp = new DyadXP();
        Holder holder = new Holder();
        UniswapV3Staking staking = new UniswapV3Staking(token, xp, notes, address(holder));
        token.mint(address(holder), supply);
        notes.setOwner(1, address(this));
        xp.setXp(1, supply);
        holder.approve(token, address(staking), supply);

        staking.openStake(1, 1, block.timestamp - 1);

        uint256 expected = 1e9;
        assertEq(staking.currentRewards(1), expected, "scaled preview");
        staking.claimRewards(1, address(this));
        assertEq(token.balanceOf(address(this)), expected, "paid 1e9 wei");
        assertEq(token.balanceOf(address(holder)), supply - expected, "holder remainder");
        assertEq(staking.currentRewards(1), 0, "nothing newly owed");

        uint256 holderBefore = token.balanceOf(address(holder));
        staking.claimRewards(1, address(this));
        assertEq(token.balanceOf(address(this)), expected, "second claim pays 0");
        assertEq(token.balanceOf(address(holder)), holderBefore, "holder unchanged");
        assertEq(token.totalSupply(), supply, "supply unchanged");
    }
}
