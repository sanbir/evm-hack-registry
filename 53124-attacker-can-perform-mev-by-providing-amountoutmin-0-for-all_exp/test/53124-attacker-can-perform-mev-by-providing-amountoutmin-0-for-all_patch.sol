// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FlashSwapRouter.swapRaforDs
// requires msg.sender == user, so only the permit owner can submit the swap. Cork
// shipped the same rule in commits 60ae32a (RA) and 6d55cca (DS). Apart from comments
// that described the old caller rule, the file is unchanged, including the Exploit.
import "../patch/src/test/53124-attacker-can-perform-mev-by-providing-amountoutmin-0-for-all.sol";

// Patch verification for finding 53124 (permit swap accepts a caller-chosen amountOutMin).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53124-attacker-can-perform-mev-by-providing-amountoutmin-0-for-all_exp.sol.
//
// Run offline: forge test --offline -vv
contract PermitMevPatchTest is Test {
    /// Same attack, patched router: the attacker is not the permit owner, so
    /// swapRaforDs reverts and the victim keeps the 10 RA.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockRA ra = e.ra();
        MockDS ds = e.ds();
        MockAMM amm = e.amm();
        Victim victim = e.victim();
        Attacker attacker = e.attacker();

        assertEq(ra.balanceOf(address(victim)), 10 ether, "setup: victim RA");
        assertEq(ra.balanceOf(address(attacker)), 50 ether, "setup: attacker RA");
        assertEq(amm.reserveRa(), 100 ether, "setup: pool RA");
        assertEq(amm.reserveDs(), 100 ether, "setup: pool DS");

        vm.expectRevert(bytes("not permit owner"));
        e.run();

        // Harm does not happen: victim still holds the input, received no DS,
        // and the attacker extracted nothing. The dump is rolled back with the revert.
        assertEq(ra.balanceOf(address(victim)), 10 ether, "victim RA intact");
        assertEq(ds.balanceOf(address(victim)), 0, "victim got no DS");
        assertEq(ra.balanceOf(address(attacker)), 50 ether, "attacker RA intact");
        assertEq(ds.balanceOf(address(attacker)), 0, "attacker extracted no DS");
        assertEq(amm.reserveRa(), 100 ether, "pool RA unchanged");
        assertEq(amm.reserveDs(), 100 ether, "pool DS unchanged");
        assertEq(e.actualAmountOut(), 0, "swap never recorded");
    }

    /// The permit owner can still swap: register the permit, submit as that owner,
    /// and receive the fair DS quote. A min above the quote still reverts.
    function test_patched_ownerPermitSwapStillWorks() public {
        Exploit e = new Exploit();
        MockRA ra = e.ra();
        MockDS ds = e.ds();
        MockAMM amm = e.amm();
        FlashSwapRouter router = e.router();
        Victim victim = e.victim();

        uint256 deadline = block.timestamp + 1 hours;
        victim.register(ra, address(router), 10 ether, deadline);

        uint256 fair = amm.getAmountOut(10 ether);
        assertGt(fair, 0, "fair quote");

        vm.prank(address(victim));
        uint256 out = router.swapRaforDs(10 ether, fair, address(victim), hex"00", deadline);

        assertEq(out, fair, "owner receives the fair quote");
        assertEq(ra.balanceOf(address(victim)), 0, "owner RA spent");
        assertEq(ds.balanceOf(address(victim)), fair, "owner DS received");
        assertEq(amm.reserveRa(), 110 ether, "pool RA after swap");
        assertEq(amm.reserveDs(), 100 ether - fair, "pool DS after swap");

        // Slippage protection still applies when the owner sets a min.
        Exploit e2 = new Exploit();
        MockRA ra2 = e2.ra();
        MockAMM amm2 = e2.amm();
        FlashSwapRouter router2 = e2.router();
        Victim victim2 = e2.victim();
        uint256 deadline2 = block.timestamp + 1 hours;
        victim2.register(ra2, address(router2), 10 ether, deadline2);
        uint256 fair2 = amm2.getAmountOut(10 ether);
        vm.prank(address(victim2));
        vm.expectRevert(bytes("InsufficientOutputAmount"));
        router2.swapRaforDs(10 ether, fair2 + 1, address(victim2), hex"00", deadline2);
        assertEq(ra2.balanceOf(address(victim2)), 10 ether, "failed min leaves RA");
    }
}
