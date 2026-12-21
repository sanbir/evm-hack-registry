// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Loader.load assigns the
// shift-and-mask to the return variable, matching Matter Labs' fix of
// mloadPotentiallyPaddedValue (era-contracts commit 9c5d76b). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/56732-inner-variable-shadowing-causes-incorrect-return-in-mloadpot.sol";

// Patch verification for finding 56732 (inner variable shadowing in mloadPotentiallyPaddedValue).
// The control (the unmasked word is returned on the original code) is the PoC's own test,
// test/56732-inner-variable-shadowing-causes-incorrect-return-in-mloadpot_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56732PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched loader: load returns the masked word, so the exploit's
    /// check that it got the unmasked word fails and nothing is marked as leaked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("full word returned"));
        e.run();

        // The run was rolled back: the loader and marker never persisted, so the
        // sink was never credited with the leaked low byte.
        assertEq(address(e.loader()), address(0), "loader deploy rolled back");
        assertEq(address(e.marker()), address(0), "marker deploy rolled back");

        // The same call the exploit makes now returns the masked word.
        Loader loader = new Loader();
        uint256 out = loader.load(0xFFFFFFFF, 8);
        assertEq(out, 0xFFFFFF00, "masked word returned");
        assertEq(loader.leaked(), 0, "low byte cleared");
        assertEq(loader.returned(), 0xFFFFFF00, "returned is the mask");
    }

    /// The patched loader still masks a padded word, and leaves a full-width read unchanged.
    function test_patched_loadMasksPaddedWord() public {
        Loader loader = new Loader();

        uint256 masked = loader.load(0xFFFFFFFF, 8);
        assertEq(masked, 0xFFFFFF00, "low byte cleared");
        assertEq(loader.returned(), 0xFFFFFF00, "returned is the mask");
        assertEq(loader.masked(), 0xFFFFFF00, "mask stored");
        assertEq(loader.leaked(), 0, "no leaked byte");
        assertEq(loader.loaded(), 0xFFFFFFFF, "original word stored");
        assertEq(loader.seen(), 0xFFFFFFFF, "seen");

        uint256 full = loader.load(0xFFFFFFFF, 0);
        assertEq(full, 0xFFFFFFFF, "shift 0 returns the word");
        assertEq(loader.returned(), 0xFFFFFFFF, "unmasked when shift is 0");
        assertEq(loader.shiftStored(), 0, "shift 0 stored");
    }
}
