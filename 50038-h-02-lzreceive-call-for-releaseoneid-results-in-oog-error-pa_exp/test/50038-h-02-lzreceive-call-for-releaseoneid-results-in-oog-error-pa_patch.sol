// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): NFTShadow's per-token
// lzReceive gas (_INCREMENTAL_OWNERSHIP_UPDATE_COST) is raised from 20_000 to 600_000 so
// getSendOptions() covers what the destination unlock/mint really costs in this model.
// Everything else is byte-for-byte the vulnerable file, including the Exploit it runs.
import "../patch/src/test/50038-h-02-lzreceive-call-for-releaseoneid-results-in-oog-error-pa.sol";

// Patch verification for finding 50038 (NFTMirror H-02, lzReceive for releaseOnEid OOGs).
// The control (the budgeted lzReceive OOGs on the original code) is the PoC's own test,
// test/50038-h-02-lzreceive-call-for-releaseoneid-results-in-oog-error-pa_exp.sol.
//
// Run offline: forge test --offline -vv
contract LzReceiveGasPatchTest is Test {
    /// Same run, patched NFTShadow: getSendOptions no longer returns the underfunded 100_000,
    /// so the run's check of the buggy budget reverts. The same message, delivered with the
    /// budget the patched contract now computes, executes and mints instead of being stored
    /// for retry.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Beacon beacon = e.beacon();
        NFTShadow shadow = e.shadow();

        vm.expectRevert(bytes("budget formula"));
        e.run();
        assertFalse(e.oogStored(), "no stuck message recorded");

        // The message the PoC sends: token 8903 to 0xCAFE, with the budget getSendOptions gives.
        uint256[] memory ids = new uint256[](1);
        ids[0] = 8903;
        uint128 budget = shadow.getSendOptions(ids);
        assertEq(uint256(budget), 680_000, "patched budget for one token");

        bool ok = beacon.lzReceive(budget, ids, address(0xCAFE));
        assertTrue(ok, "lzReceive executes within the budget");
        assertTrue(shadow.exists(8903), "token minted on the destination");
        assertEq(shadow.ownerOf(8903), address(0xCAFE), "minted to the recipient");
        assertEq(
            beacon.payloadHashes(1, bytes32(uint256(uint160(address(this)))), 0),
            bytes32(0),
            "nothing stored for retry"
        );
        emit log_named_uint("budget (1 token)", budget);
        emit log_named_uint("destination unlock gas (1 token)", shadow.lastMintGas());
    }

    /// Releases of 1 to 10 tokens all execute within the default options: the formula covers
    /// the destination cost of every batch size, and full-gas unlocks still work.
    function test_patched_budgetCoversMultiTokenRelease() public {
        Exploit e = new Exploit();
        Beacon beacon = e.beacon();
        NFTShadow shadow = e.shadow();

        for (uint256 n = 1; n <= 10; n++) {
            uint256[] memory ids = new uint256[](n);
            for (uint256 i; i < n; i++) ids[i] = 1000 * n + i;
            uint128 budget = shadow.getSendOptions(ids);
            assertEq(uint256(budget), 80_000 + 600_000 * n, "formula");

            assertTrue(beacon.lzReceive(budget, ids, address(0xCAFE)), "batch executes");
            for (uint256 i; i < n; i++) {
                assertEq(shadow.ownerOf(ids[i]), address(0xCAFE), "every token minted");
            }
            assertLe(shadow.lastMintGas(), uint256(budget), "cost within budget");
            if (n == 10) {
                emit log_named_uint("budget (10 tokens)", budget);
                emit log_named_uint("destination unlock gas (10 tokens)", shadow.lastMintGas());
            }
        }
        assertEq(
            beacon.payloadHashes(1, bytes32(uint256(uint160(address(this)))), 0),
            bytes32(0),
            "no message stored for retry"
        );

        // The unbudgeted path is unchanged.
        uint256[] memory one = new uint256[](1);
        one[0] = 1;
        beacon.unlockFull(one, address(0xBEEF));
        assertEq(shadow.ownerOf(1), address(0xBEEF), "full-gas unlock still mints");
    }
}
