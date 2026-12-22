// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contract (patch/fix.diff): the withdraw request id is no
// longer `++` of a bounded batch nonce. Each request deploys its own holder contract and the
// id is the holder's address, the design Notional shipped for DineroWithdrawRequestManager in
// notional-exponent PR #20. Everything else is the vulnerable file, including run().
import "../patch/src/test/62487-h-6-dos-might-happen-to-dinerowithdrawrequestmanager-initiat.sol";

// Patch verification for finding 62487 (Notional Exponent H-6: `++s_batchNonce` runs out).
// The control (the nonce wraps on the original code) is the PoC's own test,
// test/62487-h-6-dos-might-happen-to-dinerowithdrawrequestmanager-initiat_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62487PatchTest is Test {
    /// Same run, patched code: the counter is still preset to its maximum, but the request id
    /// no longer comes from it. The new id is a fresh nonzero holder address, so the run's
    /// own check for the wrap fails and nothing is recorded.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("nonce did not wrap"));
        e.run();

        assertEq(e.nonce(), 0, "run() rolled back");
        assertFalse(e.harmed(), "no wrapped request id");

        // The same contract, with its counter slot at type(uint256).max, still issues a valid id.
        vm.store(address(e), bytes32(uint256(0)), bytes32(type(uint256).max));
        assertEq(e.nonce(), type(uint256).max, "counter at capacity");
        uint256 id = e.initiateWithdraw();
        assertTrue(id != 0, "id is not the wrapped value 0");
        assertGt(address(uint160(id)).code.length, 0, "id is a deployed holder");
        assertEq(WithdrawRequestHolder(address(uint160(id))).manager(), address(e), "holder belongs to the manager");
        console2.log("patched request id", id);
    }

    /// Honest use: many withdraw requests in a row all get distinct, nonzero ids, each one a
    /// holder owned by the manager. With the original uint16 counter the 65,536th request would
    /// revert; here nothing bounds the number of requests.
    function test_patched_requestIdsStayUnique() public {
        Exploit e = new Exploit();
        uint256 n = 300;
        uint256[] memory ids = new uint256[](n);
        for (uint256 i; i < n; ++i) {
            ids[i] = e.initiateWithdraw();
            assertTrue(ids[i] != 0, "nonzero id");
            assertEq(WithdrawRequestHolder(address(uint160(ids[i]))).manager(), address(e), "holder manager");
            for (uint256 j; j < i; ++j) {
                assertTrue(ids[i] != ids[j], "ids unique");
            }
        }
        assertEq(e.nonce(), 0, "no counter is consumed");
    }
}
