// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CryptoLegacyVesting.claim
// accounts in rebase-invariant shares and pays with transferShares. Everything else
// is byte-for-byte the vulnerable file, including CryptoLegacyVestingFixed and Exploit.
import "../patch/src/test/61287-rebaseable-tokens-cause-unfair-vesting-and-claim-failures-.sol";

// Patch verification for finding 61287 (rebasing token mixed with a stored claimed total).
// The control (equal shares pay 1125 vs 875 on the original code) is the PoC's own test,
// test/61287-rebaseable-tokens-cause-unfair-vesting-and-claim-failures-_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61287PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched vesting: equal shares finish equal and the marker records 0.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.run();

        assertEq(e.aFinal(), 1000e18, "A should finish with a fair 1000 tokens");
        assertEq(e.bFinal(), 1000e18, "B should finish with a fair 1000 tokens");
        assertEq(e.disparity(), 0, "equal shares must not produce a disparity");
        assertEq(e.marker().balanceOf(SINK), 0, "marker must record no unfair gap");
        assertEq(e.token().balanceOf(address(e.vest())), 0, "the vesting pool is fully claimed");
    }

    /// Honest claims still work: without a rebase each 50% beneficiary receives 500,
    /// and a later rebase of unclaimed remainder stays proportional.
    function test_patched_equalSharesClaimFairly() public {
        address A = address(0xA11CE);
        address B = address(0xB0B);

        RebaseToken token = new RebaseToken();
        CryptoLegacyVesting vest = new CryptoLegacyVesting(IRebaseToken(address(token)));

        token.mint(address(vest), 1000e18);
        vest.setShare(A, 5000);
        vest.setShare(B, 5000);
        vest.setVesting(A, 10000);
        vest.setVesting(B, 10000);

        vm.prank(A);
        vest.claim(address(token));
        vm.prank(B);
        vest.claim(address(token));

        assertEq(token.balanceOf(A), 500e18, "A receives half of a 1000-token pool");
        assertEq(token.balanceOf(B), 500e18, "B receives half of a 1000-token pool");
        assertEq(token.balanceOf(address(vest)), 0, "pool emptied");
        assertEq(vest.claimedAmount(A), 500e18, "A claimed 500e18 shares at factor 1e18");
        assertEq(vest.totalClaimedAmount(), 1000e18, "both shares recorded");
    }

    /// The PoC's rebase timing stays fair on the patched claim path: A claims half
    /// while 50% vested, the token doubles, then both finish fully vested.
    function test_patched_rebaseKeepsEqualSharesEqual() public {
        address A = address(0xA11CE);
        address B = address(0xB0B);

        RebaseToken token = new RebaseToken();
        CryptoLegacyVesting vest = new CryptoLegacyVesting(IRebaseToken(address(token)));

        token.mint(address(vest), 1000e18);
        vest.setShare(A, 5000);
        vest.setShare(B, 5000);
        vest.setVesting(A, 5000);

        vm.prank(A);
        vest.claim(address(token));
        assertEq(token.balanceOf(A), 250e18, "A claims 250 before the rebase");

        token.rebase(2e18);
        vest.setVesting(A, 10000);
        vest.setVesting(B, 10000);

        vm.prank(B);
        vest.claim(address(token));
        vm.prank(A);
        vest.claim(address(token));

        assertEq(token.balanceOf(A), 1000e18, "A ends with 1000 after the rebase");
        assertEq(token.balanceOf(B), 1000e18, "B ends with 1000 after the rebase");
        assertEq(token.balanceOf(address(vest)), 0, "nothing left in the pool");
    }
}
