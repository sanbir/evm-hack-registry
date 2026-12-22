// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Redemption._iDeposit mints
// `stableValueNet * totalSupply / poolValue` shares once the pool NFT exists, the fix STBL
// shipped in commit 32f6d32. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import {Exploit, USST, YLD, Redemption, Actor} from
    "../patch/src/test/66729-stbl-redemption-coreideposit-mints-lp-shares-11-instead-of-a.sol";

// Patch verification for finding 66729 (iDeposit mints LP shares 1:1 in an off-peg pool).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/66729-stbl-redemption-coreideposit-mints-lp-shares-11-instead-of-a_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66729PatchTest is Test {
    USST usst;
    YLD yld;
    Redemption redemption;
    Actor alice;
    Actor bob;
    Actor charlie;

    function _deploy() internal {
        usst = new USST();
        yld = new YLD();
        redemption = new Redemption(usst, yld);
        alice = new Actor();
        bob = new Actor();
        charlie = new Actor();
    }

    function _deposit(Actor who, uint256 value) internal {
        uint256 id = yld.issue(address(who), value);
        who.call(address(redemption), abi.encodeWithSignature("deposit(uint256)", id));
        usst.mint(address(redemption), value);
    }

    function _withdraw(Actor who) internal returns (uint256) {
        who.call(address(redemption), abi.encodeWithSignature("withdraw()"));
        return usst.balanceOf(address(who));
    }

    /// Same Exploit, patched Redemption: Charlie's claim is no longer 2,250, so the PoC's own
    /// `require(charlieClaim == 2250 ether, "charlie")` reverts and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("charlie"));
        e.run();
        // Nothing moved: Alice was not paid Charlie's 750.
        assertEq(e.usst().balanceOf(address(e.alice())), 0, "alice paid nothing");
        assertEq(e.aliceGain(), 0, "no gain recorded");
    }

    /// The same sequence, step by step, on the patched Redemption: Charlie is minted 5,000
    /// shares, his claim is his full 3,000, and Alice's claim stays 3,000 (no 750 transfer).
    function test_patched_offPegDepositMintsAtPoolRate() public {
        _deploy();
        _deposit(alice, 5000 ether);
        usst.mint(address(bob), 2000 ether);
        bob.approve(usst, address(redemption), 2000 ether);
        bob.call(address(redemption), abi.encodeWithSignature("redeem(uint256)", 2000 ether));
        uint256 alicePre = redemption.iFetchShare(address(alice));
        assertEq(alicePre, 3000 ether, "alice claim at 0.60");

        _deposit(charlie, 3000 ether);
        (uint256 charlieShares) = redemption.userData(address(charlie));
        assertEq(charlieShares, 5000 ether, "charlie minted at 3000 * 5000 / 3000");
        assertEq(redemption.totalSupply(), 10000 ether, "supply");
        assertEq(redemption.iFetchShare(address(charlie)), 3000 ether, "charlie claim = deposit");
        assertEq(redemption.iFetchShare(address(alice)), alicePre, "alice gains nothing");

        assertEq(_withdraw(alice), 3000 ether, "alice withdraws her 3000");
        assertEq(_withdraw(charlie), 3000 ether, "charlie withdraws his full 3000");
    }

    /// Honest flow at par: a second deposit before any redeem still mints 1:1 and both LPs
    /// withdraw exactly what they put in.
    function test_patched_parDepositsAndWithdrawalsStillWork() public {
        _deploy();
        _deposit(alice, 5000 ether);
        _deposit(charlie, 3000 ether);
        (uint256 charlieShares) = redemption.userData(address(charlie));
        assertEq(charlieShares, 3000 ether, "1:1 at par");
        assertEq(redemption.totalSupply(), 8000 ether, "supply");
        assertEq(_withdraw(charlie), 3000 ether, "charlie out");
        assertEq(_withdraw(alice), 5000 ether, "alice out");
        assertEq(redemption.totalSupply(), 0, "pool empty");
    }
}
