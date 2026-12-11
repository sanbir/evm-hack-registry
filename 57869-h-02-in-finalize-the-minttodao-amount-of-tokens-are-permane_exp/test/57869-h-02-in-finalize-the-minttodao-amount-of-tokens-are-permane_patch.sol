// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DaosLive.finalize mints the
// _mintToDao allocation to daoManager instead of address(this). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/57869-h-02-in-finalize-the-minttodao-amount-of-tokens-are-permane.sol";

// Patch verification for finding 57869 (Shieldify DaosLive H-02).
// The control (the allocation gets stuck on the original code) is the PoC's own test,
// test/57869-h-02-in-finalize-the-minttodao-amount-of-tokens-are-permane_exp.sol.
//
// Run offline: forge test --offline -vv
contract DaosLiveMintToDaoPatchTest is Test {
    address constant MANAGER = 0x000000000000000000000000000000000000bEEF;

    /// Same run, patched DaosLive: finalize mints the 1,000 to the manager, so the run's
    /// check that the tokens landed on the contract fails and nothing is left stuck.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        DaosToken token = e.token();
        DaosLive dao = e.dao();
        assertEq(token.balanceOf(address(dao)), 0, "setup: contract holds nothing");

        vm.expectRevert(bytes("mint missed the contract"));
        e.run();

        // The run is rolled back: no tokens sit on DaosLive.
        assertEq(token.balanceOf(address(dao)), 0, "nothing stuck on DaosLive");
        assertEq(e.stuck(), 0, "no stuck amount recorded");

        // The same finalize, observed without the run's buggy-value check: the allocation
        // goes to the manager and the contract balance stays 0.
        vm.prank(address(e));
        dao.finalize("Live", "DAO", 1000e18, 0);
        assertEq(token.balanceOf(MANAGER), 1000e18, "manager receives the 1,000");
        assertEq(token.balanceOf(address(dao)), 0, "DaosLive still holds 0");
        assertEq(token.totalSupply(), 1000e18, "only the allocation was minted");
    }

    /// finalize still works for the owner: name and snipe amount are stored, a zero
    /// allocation mints nothing, a non-zero one goes to the manager, non-owners are refused.
    function test_patched_finalizeMintsAllocationToManager() public {
        DaosToken token = new DaosToken();
        DaosLive dao = new DaosLive(address(token), MANAGER);

        vm.prank(address(0xBAD));
        vm.expectRevert(bytes("only owner"));
        dao.finalize("Live", "DAO", 1000e18, 0);

        dao.finalize("Zero", "DAO", 0, 7);
        assertEq(dao.finalizedName(), "Zero", "name stored");
        assertEq(dao.snipeAmount(), 7, "snipe amount stored");
        assertEq(token.totalSupply(), 0, "zero allocation mints nothing");

        dao.finalize("Live", "DAO", 250e18, 0);
        assertEq(token.balanceOf(MANAGER), 250e18, "manager holds the allocation");
        assertEq(token.balanceOf(address(dao)), 0, "contract holds nothing");
        assertEq(token.totalSupply(), 250e18, "supply equals the allocation");
    }
}
