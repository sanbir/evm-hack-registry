// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the Zealous pair accepts no
// liquidity until its bonding curve has graduated the token, and graduateToken() marks the
// token graduated before it adds liquidity (Hexens MNBD1-5 remediation). Everything else is
// the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/62420-mnbd1-5-early-pair-creation-breaks-fair-launch-of-new-moon-t.sol";

// Patch verification for finding 62420 (Moonbound MNBD1-5, early pair creation).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62420-mnbd1-5-early-pair-creation-breaks-fair-launch-of-new-moon-t_exp.sol.
//
// Run: cd 62420-mnbd1-5-early-pair-creation-breaks-fair-launch-of-new-moon-t_exp && forge test --offline -vv
contract Finding62420PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;

    struct Deployed {
        Kas kas;
        Moon moon;
        ZealousPair pair;
        ZealousRouter router;
        BondingCurvePool curve;
    }

    function _deploy() internal returns (Deployed memory d) {
        d.kas = new Kas();
        d.moon = new Moon();
        d.pair = new ZealousPair(d.moon, d.kas);
        d.router = new ZealousRouter(d.pair, d.moon, d.kas);
        d.curve = new BondingCurvePool(d.router, d.pair, d.moon, d.kas);
        d.moon.mint(address(d.curve), 250 ether);
        d.kas.mint(address(d.curve), 100 ether);
    }

    /// Same attack, patched code: seeding the pair before graduation reverts, so the whole
    /// run (deployment, seeding, graduation, swap) is rolled back and nobody is paid KAS.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        vm.expectRevert(bytes("NOT_GRADUATED"));
        exploit.run();

        // The run reverted as a whole: no KAS token, pair or curve is left, so the attacker is paid nothing.
        assertEq(address(exploit.kas()), address(0), "run rolled back");
        assertEq(address(exploit.curve()), address(0), "curve not left behind");
    }

    /// The step the fix closes, in isolation: with the curve funded and not yet graduated,
    /// the attacker's 1 wei moon / 1 KAS seed is refused, by the router and by pair.mint.
    function test_patched_preGraduationSeedRefused() public {
        Deployed memory d = _deploy();
        d.moon.mint(address(this), 1 ether);
        d.kas.mint(address(this), 1 ether);
        d.moon.approve(address(d.router), type(uint256).max);
        d.kas.approve(address(d.router), type(uint256).max);

        vm.expectRevert(bytes("NOT_GRADUATED"));
        d.router.addLiquidityKAS(address(d.moon), 1, 0, 0, address(this), block.timestamp + 15 minutes);

        // Transferring straight to the pair and calling mint is refused too.
        d.moon.transfer(address(d.pair), 1);
        d.kas.transfer(address(d.pair), 1 ether);
        vm.expectRevert(bytes("NOT_GRADUATED"));
        d.pair.mint(address(this));
        (uint112 rm, uint112 rk) = d.pair.getReserves();
        assertEq(rm, 0, "no moon reserve");
        assertEq(rk, 0, "no KAS reserve");

        // The pair can only be claimed once, by the curve that was deployed with it.
        assertEq(address(d.pair.launchpad()), address(d.curve), "curve owns the pair");
        vm.expectRevert(bytes("LAUNCHPAD_SET"));
        d.pair.setLaunchpad();
    }

    /// Honest graduation still works: the curve adds its full 250 moon and 100 KAS, the
    /// same 10000 wei moon swap pays dust (3987 wei), and the pair is open for others after.
    function test_patched_graduationAndTradingStillWork() public {
        Deployed memory d = _deploy();
        assertFalse(d.curve.graduated(), "not graduated yet");

        d.curve.graduateToken();
        assertTrue(d.curve.graduated(), "graduated");
        assertEq(d.curve.moonDeposited(), 250 ether, "full moon allocation added");
        assertEq(d.curve.kasDeposited(), 100 ether, "all KAS added");
        (uint112 rm, uint112 rk) = d.pair.getReserves();
        assertEq(rm, 250 ether, "moon reserve");
        assertEq(rk, 100 ether, "KAS reserve");

        // The attack's swap size buys dust at the fair price.
        d.moon.mint(address(this), 10_000);
        d.moon.approve(address(d.router), type(uint256).max);
        uint256 out = d.router.swapExactMoonForKas(10_000, address(this));
        assertEq(out, 3987, "10000 wei moon buys 3987 wei KAS");
        assertEq(d.kas.balanceOf(address(d.pair)), 100 ether - 3987, "pool keeps its KAS");

        // After graduation anyone can add liquidity at the pool's price.
        d.moon.mint(address(this), 25 ether);
        d.kas.mint(address(this), 10 ether);
        d.kas.approve(address(d.router), type(uint256).max);
        (uint256 addedMoon, uint256 addedKas) = (d.moon.balanceOf(address(this)), d.kas.balanceOf(address(this)));
        d.router.addLiquidityKAS(address(d.moon), 25 ether, 0, 0, address(this), block.timestamp + 15 minutes);
        addedMoon -= d.moon.balanceOf(address(this));
        addedKas -= d.kas.balanceOf(address(this));
        assertEq(addedMoon, 25 ether, "moon added after graduation");
        assertGt(addedKas, 9.99 ether, "KAS added at the pool price");
        assertLe(addedKas, 10 ether, "no more KAS than offered");
    }
}
