// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched DyadXPv2: initialize() does not walk dnftSupply. syncNote(id) writes
// one note. The Exploit below is the same attack as the vulnerable file.
import "../patch/src/test/41691-h-04-initialization-of-dyadxpv2-is-impossible-pashov-audit-g.sol";

// Patch verification for Pashov H-04 (DyadXPv2.initialize loops the DNFT supply).
// The control is the PoC's own test:
// test/41691-h-04-initialization-of-dyadxpv2-is-impossible-pashov-audit-g_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
/// @dev Same gasleft window Exploit.run uses around initialize().
contract InitProbe {
    function measure(DyadXPv2 xp) external returns (uint256 used) {
        uint256 g = gasleft();
        xp.initialize(address(this));
        used = g - gasleft();
    }
}

contract DyadXPv2InitDoSPatchTest is Test {
    uint256 constant BLOCK_GAS_LIMIT = 30_000_000;

    /// Same attack, patched initializer: the 88-note sample no longer implies a
    /// 882-note cost above the block gas limit, so run() reverts. A direct
    /// 882-note initialize fits in a block and writes no noteData.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("not a DoS: full-supply init fits inside a block"));
        e.run();

        assertFalse(e.xp().initialized(), "reverted run left initialize uncommitted");
        assertEq(e.extrapolatedMainnetGas(), 0, "reverted run recorded no extrapolated cost");
        (uint40 sampleNote,,,,) = e.xp().noteData(0);
        assertEq(sampleNote, 0, "reverted run snapshotted no note");

        InitProbe probe = new InitProbe();
        uint256 probedSample = probe.measure(e.xp());
        uint256 extrapolated = (probedSample / 88) * 882;
        emit log_named_uint("patched initialize() gas @ 88-note sample", probedSample);
        emit log_named_uint("extrapolated to 882 notes", extrapolated);
        assertLt(extrapolated, BLOCK_GAS_LIMIT, "extrapolated 882-note init must fit in a block");
        assertTrue(e.xp().initialized(), "sample initialize commits");
        (uint40 afterSample,,,,) = e.xp().noteData(0);
        assertEq(afterSample, 0, "initialize must not snapshot note 0");

        MockDNft dnft = new MockDNft(882);
        MockKeroseneVault kv = new MockKeroseneVault();
        MockDyad dy = new MockDyad();
        DyadXPv2 xp = new DyadXPv2(address(dnft), address(kv), address(dy));
        uint256 fullGas = probe.measure(xp);
        emit log_named_uint("patched initialize() REAL gas @ 882 notes", fullGas);
        assertLt(fullGas, BLOCK_GAS_LIMIT, "real 882-note init must fit in a block");
        assertTrue(xp.initialized(), "882-note initialize commits");
        (uint40 note0,,,,) = xp.noteData(0);
        (uint40 note881,,,,) = xp.noteData(881);
        assertEq(note0, 0, "note 0 stays empty");
        assertEq(note881, 0, "note 881 stays empty");
    }

    /// Honest path: initialize is one-shot and cheap at the real supply, and
    /// syncNote writes exactly one note with the snapshot the old loop wrote.
    function test_patched_syncNoteSnapshotsOneNote() public {
        MockDNft dnft = new MockDNft(882);
        MockKeroseneVault kv = new MockKeroseneVault();
        MockDyad dy = new MockDyad();
        DyadXPv2 xp = new DyadXPv2(address(dnft), address(kv), address(dy));

        uint256 g = gasleft();
        xp.initialize(address(this));
        uint256 used = g - gasleft();
        emit log_named_uint("patched initialize() gas @ 882 notes", used);
        assertLt(used, BLOCK_GAS_LIMIT, "initialize fits a block");
        assertTrue(xp.initialized(), "initialized");

        xp.syncNote(7);
        (uint40 lastAction, uint96 keroseneDeposited, uint120 lastXP, uint256 totalXP, uint256 dyadMinted) =
            xp.noteData(7);
        assertEq(lastAction, uint40(block.timestamp), "lastAction");
        assertEq(keroseneDeposited, uint96(1e18 + 7), "keroseneDeposited");
        assertEq(lastXP, 0, "lastXP");
        assertEq(totalXP, 0, "totalXP");
        assertEq(dyadMinted, 5e17 + 7, "dyadMinted");

        (uint40 other,,,,) = xp.noteData(8);
        assertEq(other, 0, "note 8 was not snapshotted");

        vm.expectRevert(bytes("already initialized"));
        xp.initialize(address(this));

        vm.expectRevert(bytes("id out of range"));
        xp.syncNote(882);

        DyadXPv2 fresh = new DyadXPv2(address(dnft), address(kv), address(dy));
        vm.expectRevert(bytes("not initialized"));
        fresh.syncNote(0);
    }
}
