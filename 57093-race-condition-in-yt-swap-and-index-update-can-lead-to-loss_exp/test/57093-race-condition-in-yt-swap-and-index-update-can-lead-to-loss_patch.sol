// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Pool.swapSyForYt() now calls
// minter.mintAt(syOut, poolIndex, ...), so the minter mints with the index the pool used to
// book ytOut (FIVA's fix for TOB-FIVA-13, PR #155 / #170). Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import {Exploit, Mini, YTMinter, Pool} from "../patch/src/test/57093-race-condition-in-yt-swap-and-index-update-can-lead-to-loss.sol";

// Patch verification for finding 57093 (pool index vs minter index race in the SY -> YT swap).
// The control (the bug on the original code) is the PoC's own test,
// test/57093-race-condition-in-yt-swap-and-index-update-can-lead-to-loss_exp.sol
// (test_exploit_sticks_100_pt).
//
// Run offline: forge test --offline -vv
contract Finding57093PatchTest is Test {
    /// Same run, patched Pool: the minter index is 1.2 and the pool index is still 1.1, as before,
    /// but the minter mints at the pool's 1.1. The pool's PT balance equals totalSupplyPt.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.run();

        assertEq(e.poolIndexSeen(), 11e17, "pool index still 1.1");
        assertEq(e.minterIndexSeen(), 12e17, "minter index already 1.2 (same race window)");
        assertEq(e.quoted(), 1_100 ether, "pool booked 1100");
        assertEq(e.minted(), 1_100 ether, "minter minted the pool's 1100, not 1200");
        assertEq(e.booked(), 1_100 ether, "totalSupplyPt is 1100");
        assertEq(e.stuck(), 0, "no PT outside the book");
        assertEq(e.userYt(), 1_100 ether, "user YT matches the booked PT");

        Pool pool = e.pool();
        Mini pt = e.pt();
        assertEq(pt.balanceOf(address(pool)), pool.totalSupplyPt(), "pool PT balance == totalSupplyPt");
        assertEq(pt.balanceOf(address(pool)), 1_100 ether, "pool holds 1100 PT");
        assertEq(pool.ptLocked(), 0, "the mint notification unlocked everything that was booked");

        emit log_named_decimal_uint("minted PT", e.minted(), 18);
        emit log_named_decimal_uint("booked PT", e.booked(), 18);
        emit log_named_decimal_uint("stuck PT", e.stuck(), 18);
    }

    function _deploy(uint256 minterIndex) internal returns (Mini sy, Mini pt, Mini yt, YTMinter minter, Pool pool) {
        sy = new Mini("SY", "SY");
        pt = new Mini("PT", "PT");
        yt = new Mini("YT", "YT");
        minter = new YTMinter(pt, yt);
        pool = new Pool(sy, pt, yt, minter);
        minter.setPool(address(pool));
        minter.setIndex(minterIndex);
    }

    /// Honest swaps still work: with both indexes in sync the user gets syIn * 1.1 YT, the pool
    /// gets the same PT, and the SY lands in the pool. Two swaps in a row keep the book exact.
    function test_patched_swapMintsBookedAmount() public {
        (Mini sy, Mini pt, Mini yt,, Pool pool) = _deploy(11e17);
        sy.mint(address(this), 1_500 ether);
        sy.approve(address(pool), 1_500 ether);

        assertEq(pool.swapSyForYt(1_000 ether), 1_100 ether, "first swap quotes 1100");
        assertEq(pool.lastMinted(), 1_100 ether, "first swap mints 1100");
        assertEq(pool.swapSyForYt(500 ether), 550 ether, "second swap quotes 550");
        assertEq(pool.lastMinted(), 550 ether, "second swap mints 550");

        assertEq(yt.balanceOf(address(this)), 1_650 ether, "user YT");
        assertEq(pt.balanceOf(address(pool)), 1_650 ether, "pool PT");
        assertEq(pool.totalSupplyPt(), 1_650 ether, "book");
        assertEq(pool.ptLocked(), 0, "nothing left locked");
        assertEq(pool.totalSupplySy(), 1_500 ether, "SY booked");
        assertEq(sy.balanceOf(address(pool)), 1_500 ether, "SY held by the pool");
    }

    /// The other direction of the race: the minter index lags the pool's (1.0 vs 1.1). The
    /// original code would mint 1000 against 1100 booked; the patched pool mints 1100.
    function test_patched_minterIndexLowerStillMatchesBook() public {
        (Mini sy, Mini pt, Mini yt,, Pool pool) = _deploy(1e18);
        sy.mint(address(this), 1_000 ether);
        sy.approve(address(pool), 1_000 ether);

        assertEq(pool.swapSyForYt(1_000 ether), 1_100 ether, "quoted at the pool index");
        assertEq(pool.lastMinted(), 1_100 ether, "minted at the pool index");
        assertEq(pt.balanceOf(address(pool)), pool.totalSupplyPt(), "pool PT == book");
        assertEq(yt.balanceOf(address(this)), 1_100 ether, "user YT == book");
        assertEq(pool.ptLocked(), 0, "nothing left locked");
    }
}
