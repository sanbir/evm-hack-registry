// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): YTMinter.depositKey hashes
// (minter, recipient, msg.sender), so every jetton sender gets its own redeem deposit, the
// fix FIVA shipped in PR #126 (Trail of Bits fix review, TOB-FIVA-3). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/57083-an-attacker-can-prevent-the-redemption-of-yt-and-pt-tokens-f.sol";

// Patch verification for finding 57083 (the redeem deposit key omits the jetton sender).
// The control (Eve closes Alice's deposit on the original code) is the PoC's own test,
// test/57083-an-attacker-can-prevent-the-redemption-of-yt-and-pt-tokens-f_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57083PatchTest is Test {
    uint256 internal constant N = 1_000_000_000;

    function _key(YTMinter minter, address recipient, address sender) internal pure returns (bytes32) {
        return keccak256(abi.encode(address(minter), recipient, sender));
    }

    /// Same run, patched minter: Eve's lookup of "Alice's deposit" is keyed by Eve herself and
    /// finds an empty deposit, so the exploit's check that Alice's PT sits in a deposit Eve can
    /// reach fails and the run reverts. Then the same attack steps are replayed by hand: Eve's
    /// 1 YT opens her own deposit, Alice is not force-settled and her own YT leg pays N SY.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        YTMinter minter = e.minter();
        Wallet alice = e.alice();
        Jetton pt = e.pt();
        Jetton yt = e.yt();
        Jetton sy = e.sy();

        vm.expectRevert(bytes("alice PT sitting in the shared deposit"));
        e.run();
        assertEq(sy.balanceOf(address(alice)), 0, "run rolled back: no SY");
        assertEq(minter.syPaid(), 0, "run rolled back: minter paid nothing");

        // The same attack, step by step, with this test contract as Eve.
        pt.mint(address(alice), N);
        yt.mint(address(alice), N);
        yt.mint(address(this), 1);
        alice.approve(pt, address(minter), N);
        alice.approve(yt, address(minter), N);
        yt.approve(address(minter), 1);

        alice.register(minter, N, 0);
        (uint256 alicePt,,,) = minter.deps(_key(minter, address(alice), address(alice)));
        assertEq(alicePt, N, "Alice's PT sits on her own deposit");
        (uint256 evePtView,,,) = minter.deps(minter.depositKey(address(alice)));
        assertEq(evePtView, 0, "Eve's lookup for recipient Alice is her own empty deposit");

        minter.registerJetton(address(alice), 0, 1);
        assertEq(sy.balanceOf(address(alice)), 0, "no forced settle: Alice is not paid 1 SY");
        assertEq(pt.balanceOf(address(alice)), 0, "no PT pushed back");
        (uint256 aPt, uint256 aYt, bool aOpen, bool aDestroyed) =
            minter.deps(_key(minter, address(alice), address(alice)));
        assertEq(aPt, N, "Alice's deposit still holds N PT");
        assertEq(aYt, 0, "Eve's YT did not land on Alice's deposit");
        assertTrue(aOpen && !aDestroyed, "Alice's deposit is still open");
        (, uint256 eYt,,) = minter.deps(_key(minter, address(alice), address(this)));
        assertEq(eYt, 1, "Eve's 1 YT sits on her own deposit");

        alice.finish(minter, N);
        assertEq(sy.balanceOf(address(alice)), N, "Alice is paid N SY");
        assertEq(pt.balanceOf(address(alice)), 0, "all PT redeemed");
        assertEq(yt.balanceOf(address(alice)), 0, "all YT redeemed");
        assertEq(minter.syPaid(), N, "minter paid N");
        console2.log("patched: SY paid to Alice", sy.balanceOf(address(alice)));
    }

    /// The patched minter still redeems: both legs from the same sender pay min(PT, YT) and
    /// return the excess, in one call, in two registerJetton calls, or via finishRedeem.
    function test_patched_ownRedemptionStillPays() public {
        Jetton pt = new Jetton("PT");
        Jetton yt = new Jetton("YT");
        Jetton sy = new Jetton("SY");
        YTMinter minter = new YTMinter(pt, yt, sy);
        Wallet alice = new Wallet();
        Wallet bob = new Wallet();

        pt.mint(address(alice), N);
        yt.mint(address(alice), N);
        alice.approve(pt, address(minter), N);
        alice.approve(yt, address(minter), N);

        // Two registerJetton legs from Alice: PT first, then YT.
        alice.register(minter, N, 0);
        alice.register(minter, 0, N);
        assertEq(sy.balanceOf(address(alice)), N, "two legs pay N SY");
        assertEq(pt.balanceOf(address(alice)), 0, "PT consumed");
        assertEq(yt.balanceOf(address(alice)), 0, "YT consumed");
        (,,, bool destroyed) = minter.deps(_key(minter, address(alice), address(alice)));
        assertTrue(destroyed, "deposit closed after finalize");

        // Unequal legs: min(PT, YT) is redeemed and the PT excess is returned.
        pt.mint(address(bob), N);
        yt.mint(address(bob), N / 2);
        bob.approve(pt, address(minter), N);
        bob.approve(yt, address(minter), N / 2);
        bob.register(minter, N, 0);
        bob.finish(minter, N / 2);
        assertEq(sy.balanceOf(address(bob)), N / 2, "pays min(PT, YT)");
        assertEq(pt.balanceOf(address(bob)), N / 2, "PT excess returned");
        assertEq(minter.syPaid(), N + N / 2, "minter paid both redemptions");
    }
}
