// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vulnerable.loadSwapState (the
// model of Treasury._loadSwapState's xNav calculation) returns 0 when the debt side is at
// least the collateral side, instead of underflowing, as the finding recommends. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/63647-rwfx-undercollateralized-underflow.sol";

// Patch verification for finding 63647 (RWf(x): critical functions revert if the system is
// undercollateralized, because xNav = (baseSupplyNav - fSupplyNav) / xSupply underflows).
// The control (the call reverts on the original code) is the PoC's own test,
// test/63647-rwfx-undercollateralized-underflow_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding63647PatchTest is Test {
    /// Same attack, patched contract: in the undercollateralized state (collateral 1, debt 2)
    /// loadSwapState answers 0 instead of reverting, so the exploit's low-level call succeeds
    /// and it records no denial of service.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vulnerable v = e.bug();
        assertEq(v.collateral(), 1, "setup: collateral");
        assertEq(v.debt(), 2, "setup: debt exceeds collateral (undercollateralized)");

        e.attack();

        assertFalse(e.success(), "loadSwapState no longer reverts when undercollateralized");
        assertEq(v.loadSwapState(), 0, "undercollateralized: x side valued at 0");
        console2.log("patched: loadSwapState() while undercollateralized =", v.loadSwapState());
    }

    /// The patched loadSwapState still serves a healthy system: with collateral above debt it
    /// returns the surplus exactly as before; at exactly 100% it returns 0 without reverting.
    function test_patched_healthyAndBoundaryStates() public {
        Vulnerable v = new Vulnerable();
        // collateral is slot 0, debt is slot 1 (two full uint256 slots, no packing)
        vm.store(address(v), bytes32(uint256(0)), bytes32(uint256(5)));
        assertEq(v.collateral(), 5, "collateral raised");
        assertEq(v.loadSwapState(), 3, "healthy: surplus 5 - 2 = 3, as on the original code");

        vm.store(address(v), bytes32(uint256(0)), bytes32(uint256(2)));
        assertEq(v.loadSwapState(), 0, "exactly collateralized: 0, no revert");

        vm.store(address(v), bytes32(uint256(0)), bytes32(uint256(1e30)));
        vm.store(address(v), bytes32(uint256(1)), bytes32(uint256(4e29)));
        assertEq(v.loadSwapState(), 6e29, "large healthy values unchanged");
    }
}
