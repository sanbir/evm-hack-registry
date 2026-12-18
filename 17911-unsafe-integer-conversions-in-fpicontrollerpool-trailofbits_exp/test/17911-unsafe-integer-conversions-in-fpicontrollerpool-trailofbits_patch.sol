// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FPIControllerPool.giveFRAXToAMO
// requires frax_amount <= 2^255 - 1 before the int256 cast, the check Frax added in
// frax-solidity commit d59e7b6. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import {Exploit, FPIControllerPool, MiniERC20} from "../patch/src/test/17911-unsafe-integer-conversions-in-fpicontrollerpool-trailofbits.sol";

// Patch verification for finding 17911 (unsafe uint256 -> int256 cast in giveFRAXToAMO).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/17911-unsafe-integer-conversions-in-fpicontrollerpool-trailofbits_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding17911PatchTest is Test {
    /// Same attack, patched pool: the full-width amount is rejected before the cast, so
    /// no negative debt is booked and no FPI is minted.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FPIControllerPool pool = e.pool();
        MiniERC20 frax = e.frax();
        MiniERC20 fpi = e.fpi();

        vm.expectRevert(bytes("int256 overflow"));
        e.run();

        // The whole run is rolled back: no FPI exists, no debt is booked, no FRAX moved.
        assertEq(fpi.totalSupply(), 0, "no FPI minted");
        assertEq(fpi.balanceOf(address(e)), 0, "attacker holds no FPI");
        assertEq(e.minted(), 0, "exploit recorded no mint");
        assertEq(pool.frax_borrowed_sum(), 0, "borrowed sum untouched");
        assertEq(pool.frax_borrowed_balances(address(e)), 0, "AMO debt untouched");
        assertEq(pool.truncatedCast(), 0, "no truncated cast stored");
        assertEq(frax.balanceOf(address(e)), 0, "AMO received no FRAX");

        console2.log("patched run reverted; FPI total supply");
        console2.log(fpi.totalSupply());
    }

    /// An honest loan still works: 1,000 FRAX goes to the AMO, the debt is booked as
    /// +1000e18 and mintFPI mints only the remaining 9,999,000 FPI of capacity.
    function test_patched_honestLoanAndMintStillWork() public {
        Exploit e = new Exploit();
        FPIControllerPool pool = e.pool();
        MiniERC20 frax = e.frax();
        MiniERC20 fpi = e.fpi();
        address amo = address(0xA110);

        frax.mint(address(pool), 5000 ether);
        pool.addAMO(amo);
        pool.giveFRAXToAMO(amo, 1000 ether);

        assertEq(frax.balanceOf(amo), 1000 ether, "AMO got 1000 FRAX");
        assertEq(frax.balanceOf(address(pool)), 4000 ether, "pool keeps the rest");
        assertEq(pool.frax_borrowed_sum(), int256(1000 ether), "debt booked positive");
        assertEq(pool.frax_borrowed_balances(amo), int256(1000 ether), "AMO debt");

        uint256 minted = pool.mintFPI();
        assertEq(minted, 10_000_000 ether - 1000 ether, "mint is cap minus real debt");
        assertEq(fpi.balanceOf(address(this)), minted, "FPI received");

        console2.log("honest loan: FPI minted");
        console2.log(minted);
    }

    /// The new bound is exactly 2^255 - 1: the largest castable amount passes the
    /// overflow check (and is then stopped by the borrow cap), one more is rejected.
    function test_patched_boundaryAtInt256Max() public {
        Exploit e = new Exploit();
        FPIControllerPool pool = e.pool();
        address amo = address(0xA110);
        pool.addAMO(amo);

        uint256 maxCastable = uint256(type(int256).max);
        vm.expectRevert(bytes("Borrow cap"));
        pool.giveFRAXToAMO(amo, maxCastable);

        vm.expectRevert(bytes("int256 overflow"));
        pool.giveFRAXToAMO(amo, maxCastable + 1);

        assertEq(pool.frax_borrowed_sum(), 0, "nothing booked");
    }
}
