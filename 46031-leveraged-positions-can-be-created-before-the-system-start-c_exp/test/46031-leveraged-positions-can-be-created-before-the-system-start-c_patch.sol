// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Eggs.leverage() starts with
// require(start, "Trading must be initialized"), the check buy() already has and the fix
// Eggs Finance shipped in commit 6a08529. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/46031-leveraged-positions-can-be-created-before-the-system-start-c.sol";

// Patch verification for finding 46031 (leverage can be opened before setStart).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/46031-leveraged-positions-can-be-created-before-the-system-start-c_exp.sol.
//
// Run offline: forge test --offline -vv
contract LeverageBeforeStartPatchTest is Test {
    uint256 constant FLOOR_EGGS_FOR_200 = 166666666666666666667; // 200 SONIC into the untouched 1000/1000 pool
    uint256 constant VICTIM_EGGS_AFTER_ATTACK = 119047619047619047619; // what the vulnerable run left the buyer

    /// Same attack, patched Eggs: leverage reverts before setStart, so the run is rolled back
    /// and nobody takes the floor.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Eggs market = exploit.market();
        Sonic sonic = exploit.sonic();
        Egg egg = exploit.egg();

        vm.expectRevert(bytes("Trading must be initialized"));
        exploit.run();

        // Nothing happened: no floor EGG, no debt, no profit, no victim.
        assertEq(exploit.attackerEggs(), 0, "no floor EGG bought");
        assertEq(exploit.profit(), 0, "no profit");
        assertEq(market.borrowed(address(exploit)), 0, "no debt booked");
        assertEq(egg.balanceOf(address(exploit)), 0, "attacker holds no EGG");
        assertEq(sonic.balanceOf(address(exploit.lender())), 0, "lender untouched");
        assertFalse(market.start(), "still not started");

        // The same steps on a seeded patched market: leverage is refused before setStart,
        // the pool stays at the floor, and the first buyer's 200 SONIC gets the full floor
        // amount instead of the 119.047619047619047619 EGG the vulnerable run left them.
        (Sonic s, Egg e, Eggs m) = _seededMarket();
        s.mint(address(this), 100 ether);
        s.approve(address(m), type(uint256).max);

        vm.expectRevert(bytes("Trading must be initialized"));
        m.buy(1 ether);
        vm.expectRevert(bytes("Trading must be initialized"));
        m.leverage(100 ether);

        assertEq(m.reserveSonic(), 1000 ether, "reserve SONIC untouched");
        assertEq(m.reserveEgg(), 1000 ether, "reserve EGG untouched");
        assertEq(m.borrowReserve(), 100 ether, "loan reserve untouched");
        assertEq(m.borrowed(address(this)), 0, "no debt");
        assertEq(s.balanceOf(address(this)), 100 ether, "collateral not taken");
        assertEq(e.balanceOf(address(this)), 0, "no EGG");

        m.setStart();
        Buyer buyer = new Buyer();
        s.mint(address(buyer), 200 ether);
        uint256 got = buyer.buy(m, s, 200 ether);
        assertEq(got, FLOOR_EGGS_FOR_200, "first buyer gets the floor amount");
        assertGt(got, VICTIM_EGGS_AFTER_ATTACK, "more than the vulnerable run gave");
        assertEq(e.balanceOf(address(buyer)), FLOOR_EGGS_FOR_200, "buyer holds the EGG");
    }

    /// leverage still works once trading has started: collateral is pulled, the loan is
    /// booked against the reserve, the swap prices like buy, and the position unwinds.
    function test_patched_leverageWorksAfterStart() public {
        (Sonic s, Egg e, Eggs m) = _seededMarket();
        s.mint(address(this), 100 ether);
        s.approve(address(m), type(uint256).max);
        e.approve(address(m), type(uint256).max);

        m.setStart();
        uint256 eggOut = m.leverage(100 ether);

        assertEq(eggOut, FLOOR_EGGS_FOR_200, "200 SONIC (100 + 100 borrowed) at the start price");
        assertEq(e.balanceOf(address(this)), eggOut, "EGG delivered");
        assertEq(s.balanceOf(address(this)), 0, "collateral pulled");
        assertEq(m.borrowed(address(this)), 100 ether, "loan booked");
        assertEq(m.borrowReserve(), 0, "loan reserve used");
        assertEq(m.reserveSonic(), 1200 ether, "pool SONIC");

        // Selling straight back returns the 200 SONIC that went in (the toy pool's floor
        // division leaves 1 wei over), and the loan is repaid out of it.
        uint256 sonicOut = m.sell(eggOut);
        assertEq(sonicOut, 200 ether + 1, "round trip");
        m.repay();
        assertEq(m.borrowed(address(this)), 0, "repaid");
        assertEq(s.balanceOf(address(this)), 100 ether + 1, "collateral back");
        assertEq(s.balanceOf(m.lender()), 100 ether, "lender paid back");
    }

    function _seededMarket() internal returns (Sonic s, Egg e, Eggs m) {
        s = new Sonic();
        e = new Egg();
        m = new Eggs(s, e, address(new Lender()));
        s.mint(address(this), 1100 ether);
        e.mint(address(this), 1000 ether);
        s.approve(address(m), type(uint256).max);
        e.approve(address(m), type(uint256).max);
        m.seed(1000 ether, 1000 ether);
        m.fundLoans(100 ether);
    }
}
