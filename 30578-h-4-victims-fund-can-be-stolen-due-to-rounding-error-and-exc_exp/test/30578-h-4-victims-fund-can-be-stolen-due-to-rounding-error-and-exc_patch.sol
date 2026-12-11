// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the first prefundedDeposit
// locks MIN_SHARES (1000) dead shares at 0xdead and the first depositor is minted
// assets - MIN_SHARES, the Uniswap V2 MINIMUM_LIQUIDITY pattern the report recommends.
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/30578-h-4-victims-fund-can-be-stolen-due-to-rounding-error-and-exc.sol";

// Patch verification for finding 30578 (Napier BaseLSTAdapter, rounding + donation).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/30578-h-4-victims-fund-can-be-stolen-due-to-rounding-error-and-exc_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding30578PatchTest is Test {
    address constant DEAD = address(0xdead);

    /// Same Exploit, same run(): the 1-wei first deposit no longer mints a share, so the
    /// whole attack reverts and the victim keeps its 10 WETH.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        BaseLSTAdapter adapter = e.adapter();
        MockToken weth = e.weth();
        MockToken steth = e.steth();
        address victim = address(e.victim());

        vm.expectRevert(BaseLSTAdapter.ZeroShares.selector);
        e.run();

        assertEq(weth.balanceOf(victim), 10 ether, "victim keeps its 10 WETH");
        assertEq(adapter.balanceOf(victim), 0, "victim never deposited");
        assertEq(adapter.totalSupply(), 0, "no shares minted");
        assertEq(weth.balanceOf(address(e)), 1, "attacker still holds its 1 wei");
        assertEq(steth.balanceOf(address(e)), 5 ether, "donation never made");
        assertEq(weth.balanceOf(address(adapter)), 0, "adapter holds nothing");
        console.log("victim WETH after patched run", weth.balanceOf(victim));
    }

    /// The attacker adapts: deposits MIN_SHARES + 1 wei to own 1 share, then donates the
    /// same 5 stETH. The dead shares dilute the attacker: the victim gets 2001 shares,
    /// the attacker gets back ~0.005 ETH for its 5 stETH, and the victim's rounding loss
    /// falls from 2.5 ETH to ~0.0017 ETH (it accrues to the dead shares, not the attacker).
    function test_patched_adaptedDonationAttackLoses() public {
        MockToken weth = new MockToken("Wrapped Ether", "WETH");
        MockToken steth = new MockToken("Lido Staked ETH", "stETH");
        BaseLSTAdapter adapter = new BaseLSTAdapter(weth, steth);
        Victim victim = new Victim();
        weth.mint(address(this), 1001);
        steth.mint(address(this), 5 ether);
        weth.mint(address(victim), 10 ether);

        weth.transfer(address(adapter), 1001);
        adapter.prefundedDeposit();
        assertEq(adapter.balanceOf(DEAD), 1000, "dead shares locked");
        assertEq(adapter.balanceOf(address(this)), 1, "attacker owns 1 share");

        steth.transfer(address(adapter), 5 ether);
        victim.deposit(adapter, weth, 10 ether);
        uint256 victimShares = adapter.balanceOf(address(victim));

        adapter.transfer(address(adapter), 1);
        adapter.prefundedRedeem(address(this));
        uint256 attackerOut = weth.balanceOf(address(this)) + steth.balanceOf(address(this));
        victim.redeem(adapter);
        uint256 victimValue = weth.balanceOf(address(victim)) + steth.balanceOf(address(victim));

        console.log("victim shares", victimShares);
        console.log("attacker out (WETH+stETH)", attackerOut);
        console.log("victim value", victimValue);
        console.log("victim shortfall", 10 ether - victimValue);

        assertEq(victimShares, 2001, "victim minted 2001 shares, not 1");
        assertLt(attackerOut, 0.01 ether, "attacker recovers <0.01 ETH of its 5 ETH + 1001 wei");
        assertLt(10 ether - victimValue, 0.002 ether, "victim rounding loss < 0.002 ETH (was 2.5 ETH)");
    }

    /// Honest users: a first and a second depositor both get shares at the right rate and
    /// redeem their deposits (the first pays the one-time 1000-wei dead-share cost).
    function test_patched_depositAndRedeemStillWork() public {
        MockToken weth = new MockToken("Wrapped Ether", "WETH");
        MockToken steth = new MockToken("Lido Staked ETH", "stETH");
        BaseLSTAdapter adapter = new BaseLSTAdapter(weth, steth);
        Victim alice = new Victim();
        Victim bob = new Victim();
        weth.mint(address(alice), 10 ether);
        weth.mint(address(bob), 5 ether);

        alice.deposit(adapter, weth, 10 ether);
        assertEq(adapter.balanceOf(address(alice)), 10 ether - 1000, "first depositor shares");
        assertEq(adapter.balanceOf(DEAD), 1000, "dead shares");
        assertEq(adapter.previewDeposit(5 ether), 5 ether, "1:1 rate after first deposit");

        bob.deposit(adapter, weth, 5 ether);
        assertEq(adapter.balanceOf(address(bob)), 5 ether, "second depositor shares");
        assertEq(adapter.totalAssets(), 15 ether, "total assets");

        bob.redeem(adapter);
        alice.redeem(adapter);
        assertEq(weth.balanceOf(address(bob)), 5 ether, "bob redeems in full");
        assertEq(weth.balanceOf(address(alice)), 10 ether - 1000, "alice redeems minus 1000 wei");
        assertEq(adapter.totalSupply(), 1000, "only dead shares remain");
        assertEq(weth.balanceOf(address(adapter)), 1000, "1000 wei backs the dead shares");
    }
}
