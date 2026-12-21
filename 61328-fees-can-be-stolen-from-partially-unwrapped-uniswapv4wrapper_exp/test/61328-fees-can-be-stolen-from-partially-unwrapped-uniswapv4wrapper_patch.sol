// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): UniswapV4Wrapper._unwrap
// decrements tokensOwed by the proportional fees paid, matching VII Finance's
// current UniswapV4Wrapper (commit 88c9eec). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/61328-fees-can-be-stolen-from-partially-unwrapped-uniswapv4wrapper.sol";

// Patch verification for finding 61328 (stale tokensOwed after partial unwrap).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61328-fees-can-be-stolen-from-partially-unwrapped-uniswapv4wrapper_exp.sol.
//
// Run offline: forge test --offline -vv
contract Vii61328PatchTest is Test {
    /// Same attack, patched wrapper: the re-unwrap pays only principal, so the
    /// PoC's theft check reverts and the victim's residual fees stay put.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("must extract more than principal"));
        e.run();

        // Replay the same sequence without the PoC's buggy-value requires so the
        // post-attack balances can be asserted (run() rolls back on revert).
        Exploit replay = new Exploit();
        UniswapV4Wrapper wrapper = replay.wrapper();
        MockERC20 token0 = replay.token0();
        VictimHelper victim = replay.victim();
        address attacker = address(replay);
        uint256 vId = replay.V_ID();
        uint256 aId = replay.A_ID();
        uint256 supply = replay.SUPPLY();
        uint256 liq = replay.LIQ();
        uint256 fees = replay.FEES();

        wrapper.seedWrap(vId, address(victim), supply, liq);
        wrapper.seedWrap(aId, attacker, supply, liq);
        wrapper.accrueFees(vId, fees, fees);
        wrapper.accrueFees(aId, fees, fees);

        victim.partialUnwrap(vId, supply / 10);
        (uint256 victimOwed,) = wrapper.tokensOwed(vId);
        assertEq(victimOwed, 90, "victim tokensOwed decremented by the 10 fees paid");

        wrapper.unwrap(attacker, aId, attacker, supply, bytes(""));
        (uint256 attackerOwed,) = wrapper.tokensOwed(aId);
        assertEq(attackerOwed, 0, "full-via-partial unwrap clears the attacker's fee claim");

        wrapper.unwrap(attacker, aId, attacker);
        wrapper.rewrap(aId, attacker, supply, liq);
        (attackerOwed,) = wrapper.tokensOwed(aId);
        assertEq(attackerOwed, 0, "re-wrap does not revive a fee claim");

        uint256 before0 = token0.balanceOf(attacker);
        wrapper.unwrap(attacker, aId, attacker, (supply * 9) / 10, bytes(""));
        uint256 stolen0 = token0.balanceOf(attacker) - before0;
        assertEq(stolen0, 900, "re-unwrap pays principal only");
        assertEq(token0.balanceOf(address(wrapper)), 90, "wrapper still holds the victim residual fees");

        victim.partialUnwrap(vId, (supply * 9) / 10);
        assertEq(token0.balanceOf(address(victim)), 100 + 10 + 900 + 90, "victim recovers remaining principal and fees");
        assertEq(token0.balanceOf(address(wrapper)), 0, "wrapper fee inventory settled");
    }

    /// Honest partial unwraps still pay the proportional fee share and leave the
    /// residual claim for the remaining ERC-6909 balance.
    function test_patched_partialUnwrapPaysAndDecrementsFees() public {
        MockERC20 t0 = new MockERC20();
        MockERC20 t1 = new MockERC20();
        UniswapV4Wrapper wrapper = new UniswapV4Wrapper(t0, t1);

        wrapper.seedWrap(1, address(this), 1000, 1000);
        wrapper.accrueFees(1, 100, 100);

        wrapper.unwrap(address(this), 1, address(this), 100, bytes(""));
        assertEq(t0.balanceOf(address(this)), 110, "10% unwrap pays 100 principal + 10 fees");
        assertEq(t1.balanceOf(address(this)), 110, "currency1 paid in lockstep");
        (uint256 owed0, uint256 owed1) = wrapper.tokensOwed(1);
        assertEq(owed0, 90, "fees0Owed residual");
        assertEq(owed1, 90, "fees1Owed residual");
        assertEq(t0.balanceOf(address(wrapper)), 90, "wrapper holds residual fees");

        wrapper.unwrap(address(this), 1, address(this), 900, bytes(""));
        assertEq(t0.balanceOf(address(this)), 1100, "remaining unwrap pays leftover principal and fees");
        (owed0, owed1) = wrapper.tokensOwed(1);
        assertEq(owed0, 0, "fees0Owed cleared");
        assertEq(owed1, 0, "fees1Owed cleared");
        assertEq(wrapper.totalSupply(1), 0, "supply burned");
        assertEq(t0.balanceOf(address(wrapper)), 0, "wrapper empty of currency0");
    }
}
