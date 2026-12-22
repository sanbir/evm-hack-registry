// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Redemption.iWithdraw sends the
// _amt-sized split piece _A to the caller and keeps the remainder _B as the pool NFT, as in
// STBL commit 3300d4c. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import {Exploit, ValueToken, YLD, Redemption} from
    "../patch/src/test/66728-full-redemption-pool-drain-via-inverted-split-piece-assignme.sol";

// Patch verification for finding 66728 (inverted split-piece assignment in iWithdraw).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/66728-full-redemption-pool-drain-via-inverted-split-piece-assignme_exp.sol.
//
// Run: forge test --offline -vv
contract Finding66728PatchTest is Test {
    address constant LP1 = address(0xB0B);
    address constant LP2 = address(0xCA1);

    /// Same attack, patched Redemption: withdraw(1) pays back exactly 1, so the Exploit's
    /// own check that it took the 2000-unit remainder fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Redemption r = e.redemption();
        ValueToken value = e.value();
        YLD yld = e.yld();
        uint256 poolNft = r.NFTID();

        vm.expectRevert(bytes("attacker took remainder"));
        e.run();

        // Nothing moved: the pool keeps its 2000-unit NFT and 2000 value, the attacker its 1.
        assertEq(r.NFTID(), poolNft, "pool NFT unchanged");
        assertEq(yld.getNFTData(r.NFTID()), 2000, "pool NFT value");
        assertEq(value.balanceOf(address(r)), 2000, "pool value");
        assertEq(value.balanceOf(address(e)), 1, "attacker balance");
        assertEq(r.iFetchShare(LP1), 1000, "lp1 share");
        assertEq(r.iFetchShare(LP2), 1000, "lp2 share");
    }

    /// Run the attacker's steps without the Exploit's final assertions: the 1-unit withdraw
    /// returns exactly 1 and the other LPs keep their full shares.
    function test_patched_withdrawReturnsOnlyTheRequestedSlice() public {
        ValueToken value = new ValueToken();
        YLD yld = new YLD();
        Redemption r = new Redemption(yld, value, LP1, LP2, 2000);
        value.mint(address(r), 2000);
        value.mint(address(this), 1);

        uint256 id = yld.mint(address(this), 1);
        value.approve(address(r), 1);
        r.deposit(id);
        assertEq(yld.getNFTData(r.NFTID()), 2001, "pool after deposit");

        r.withdraw(1);
        assertEq(value.balanceOf(address(this)), 1, "caller gets only its 1 unit");
        assertEq(yld.getNFTData(r.NFTID()), 2000, "pool keeps the remainder");
        assertEq(value.balanceOf(address(r)), 2000, "pool value stays");
        assertEq(r.stableValueNet(address(this)), 0, "caller stake spent");
        assertGt(r.iFetchShare(LP1), 0, "lp1 can still withdraw");
        assertGt(r.iFetchShare(LP2), 0, "lp2 can still withdraw");
    }

    /// An honest LP can withdraw a large part of its share and receives exactly that much.
    function test_patched_lpWithdrawsItsShare() public {
        ValueToken value = new ValueToken();
        YLD yld = new YLD();
        Redemption r = new Redemption(yld, value, LP1, LP2, 2000);
        value.mint(address(r), 2000);

        uint256 share = r.iFetchShare(LP1);
        assertEq(share, 1000, "lp1 share");
        uint256 before = yld.nftCtr();

        vm.prank(LP1);
        r.withdraw(600);

        uint256 pieceA = before + 1;
        assertEq(yld.ownerOf(pieceA), LP1, "lp1 owns the requested piece");
        assertEq(yld.getNFTData(pieceA), 600, "piece is 600");
        assertEq(value.balanceOf(LP1), 600, "lp1 paid 600");
        assertEq(yld.getNFTData(r.NFTID()), 1400, "pool keeps 1400");
        assertEq(value.balanceOf(address(r)), 1400, "pool value 1400");
    }
}
