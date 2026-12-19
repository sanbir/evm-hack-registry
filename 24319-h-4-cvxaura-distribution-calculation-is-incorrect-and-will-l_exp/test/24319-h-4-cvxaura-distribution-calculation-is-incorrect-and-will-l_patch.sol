// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): withdraw pays each LP
// their share of the AURA the claim actually minted, the cache Blueberry shipped
// in PR #92. Everything else is the vulnerable file, including Exploit.run.
// WAuraPoolsFixed stays in the original test and is not part of this copy.
import "../patch/src/test/24319-h-4-cvxaura-distribution-calculation-is-incorrect-and-will-l.sol";

// Patch verification for finding 24319 (WAuraPools prices AURA at the post-claim cliff).
// The control (the underpayment happens on the original code) is the PoC's own test,
// test/24319-h-4-cvxaura-distribution-calculation-is-incorrect-and-will-l_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding24319PatchTest is Test {
    /// Same run, patched wrapper: each LP is paid 1950 of the 3900 minted, so the
    /// run's check that both were paid 975 reverts and the 1950 does not stay stuck.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Aura aura = e.aura();
        WAuraPools wrapper = e.wrapper();

        vm.expectRevert(bytes("A paid at cliff 390"));
        e.run();

        // The run was rolled back: nothing minted, nothing paid, nothing stuck.
        assertEq(aura.balanceOf(address(wrapper)), 0, "nothing stuck");
        assertEq(aura.balanceOf(e.userA()), 0, "A unchanged");
        assertEq(aura.balanceOf(e.userB()), 0, "B unchanged");
        assertEq(wrapper.paidA(), 0, "A payment rolled back");
        assertEq(wrapper.paidB(), 0, "B payment rolled back");
        assertEq(wrapper.totalMinted(), 0, "mint rolled back");
        assertEq(aura.totalSupply(), 0, "supply unchanged");
    }

    /// Honest withdrawals pay the share of AURA the minter actually sent.
    /// The live cliff quote is still used only before that mint.
    function test_patched_withdrawPaysShareOfMintedAura() public {
        Aura aura = new Aura();
        AuraPools pools = new AuraPools();
        WAuraPools wrapper = new WAuraPools(aura, pools);
        address a = address(0xA11CE);
        address b = address(0xB0B);

        // Unminted path: cliff 0 still quotes 3.9 AURA per BAL.
        assertEq(wrapper._getAuraPendingReward(500), 1950, "pre-mint cliff 0 quote");

        wrapper.setUsers(a, b, 500, 500);
        uint256 paidA = wrapper.withdraw(a);
        uint256 paidB = wrapper.withdraw(b);
        assertEq(paidA, 1950, "A fair share");
        assertEq(paidB, 1950, "B fair share");
        assertEq(wrapper.paidA(), 1950, "A recorded");
        assertEq(wrapper.paidB(), 1950, "B recorded");
        assertEq(wrapper.totalMinted(), 3900, "minted at cliff 0");
        assertEq(aura.balanceOf(address(wrapper)), 0, "nothing stuck");
        assertEq(aura.balanceOf(a), 1950, "A balance");
        assertEq(aura.balanceOf(b), 1950, "B balance");
        assertEq(aura.totalSupply(), 3900, "supply is the mint");

        // Unequal LP: 100 and 900 of 1000 BAL, same 3900 AURA mint.
        Aura aura2 = new Aura();
        WAuraPools w2 = new WAuraPools(aura2, pools);
        w2.setUsers(a, b, 100, 900);
        assertEq(w2.withdraw(a), 390, "100/1000 of 3900");
        assertEq(w2.withdraw(b), 3510, "900/1000 of 3900");
        assertEq(aura2.balanceOf(address(w2)), 0, "unequal nothing stuck");
        assertEq(w2.totalMinted(), 3900, "same mint");

        console2.log("patched paidA");
        console2.log(paidA);
        console2.log("patched paidB");
        console2.log(paidB);
    }
}
