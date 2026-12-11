// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vault.valueOf scales an
// unfinalized split by vaultShares / totalShares instead of falling through to the
// whole withdrawal's value, the fix Notional shipped for Sherlock issue 78
// (notional-finance/leveraged-vaults commit ebeb195). Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/35125-h-12-the-withdrawvalue-calculation-in-calculatevalueofwithd.sol";

// Patch verification for finding 35125 (Notional _calculateValueOfWithdrawRequest values
// an unfinalized split at the whole withdrawal).
// The control (the 40-share piece is valued at 100 on the original code) is the PoC's own
// test, test/35125-h-12-the-withdrawvalue-calculation-in-calculatevalueofwithd_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding35125PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    function _vault(uint256 piece, uint256 total, uint256 value) internal returns (Vault v) {
        v = new Vault();
        v.seed(1, piece, total, value);
    }

    function _req(uint256 shares, bool split) internal pure returns (Vault.WithdrawRequest memory) {
        return Vault.WithdrawRequest({requestId: 1, vaultShares: shares, hasSplit: split});
    }

    /// Same run, patched vault: the 40-share piece of the 100-share withdrawal is valued
    /// at 40, so the exploit's check that it got the whole 100 fails and no over-value
    /// is marked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("valued as the whole withdrawal"));
        e.run();

        // The run was rolled back: no vault, no marker, nothing minted to the sink.
        assertEq(address(e.vault()), address(0), "run rolled back");
        assertEq(address(e.marker()), address(0), "no marker deployed");

        // The same state the exploit builds is now valued at the piece's share.
        Vault v = _vault(40 ether, 100 ether, 100 ether);
        uint256 got = v.valueOf(_req(40 ether, true));
        assertEq(got, 40 ether, "40 of 100 shares of a 100 withdrawal");
        assertEq(v.lastValue(), 40 ether, "stored value is 40, not 100");
        assertEq(v.piece(), 40 ether, "piece");
        assertFalse(v.wasFinal(), "split is not finalized");
        console2.log("patched value of the unfinalized 40-share piece");
        console2.log(got);
    }

    /// The patched valuation still serves every request shape: the pieces of a split add
    /// up to the whole, a request that is not split keeps its full value, a finalized
    /// split is scaled as before, and an empty request is worth 0.
    function test_patched_splitPiecesSumToWhole() public {
        Vault v = _vault(40 ether, 100 ether, 100 ether);

        uint256 a = v.valueOf(_req(40 ether, true));
        uint256 b = v.valueOf(_req(60 ether, true));
        assertEq(a, 40 ether, "piece A");
        assertEq(b, 60 ether, "piece B");
        assertEq(a + b, 100 ether, "pieces add up to the withdrawal");

        // Not split: the whole request is the account's own, valued in full.
        assertEq(v.valueOf(_req(100 ether, false)), 100 ether, "unsplit request");
        assertEq(v.lastValue(), 100 ether, "unsplit value stored");

        // Uneven value: 30 of 90 shares of a 45 withdrawal is 15.
        Vault v2 = _vault(30 ether, 90 ether, 45 ether);
        assertEq(v2.valueOf(_req(30 ether, true)), 15 ether, "30/90 of 45");

        // Finalized split (unchanged branch): splits is mapping slot 0, the struct's
        // `finalized` bool sits alone in the first slot of the entry.
        bytes32 slot = keccak256(abi.encode(uint256(1), uint256(0)));
        vm.store(address(v), slot, bytes32(uint256(1)));
        assertEq(v.valueOf(_req(40 ether, true)), 40 ether, "finalized piece");
        assertTrue(v.wasFinal(), "finalized branch taken");

        // Empty request.
        Vault.WithdrawRequest memory none = Vault.WithdrawRequest({requestId: 0, vaultShares: 0, hasSplit: false});
        assertEq(v.valueOf(none), 0, "no request");
    }
}
