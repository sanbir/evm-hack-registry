// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Stable2.decodeWellData
// defaults decimal1 to 18 when decimal1 == 0 (it used to test decimal0), the fix Basin
// shipped in commit 0143ccf. Everything else is byte-for-byte the vulnerable file,
// including Stable2Fixed and the Exploit and the run it performs.
import "../patch/src/test/36914-h-02-incorrectly-assigned-decimal1-parameter-upon-decoding-c.sol";

// Patch verification for finding 36914 (Basin Stable2.decodeWellData mis-assigns decimal1).
// The control (the mis-scaling happens on the original code) is the PoC's own test,
// test/36914-h-02-incorrectly-assigned-decimal1-parameter-upon-decoding-c_exp.sol.
//
// Run offline: forge test --offline -vv
contract BasinDecimal1DecodePatchTest is Test {
    /// Same run, patched Stable2: decimal1 = 0 is defaulted to 18, so the run's check that
    /// the decoder left it at 0 fails and the 1e36 LP valuation is never produced.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Stable2 s = e.vulnerable();

        vm.expectRevert(bytes("vuln leaves decimal1 as 0"));
        e.run();

        // The run was rolled back: nothing recorded.
        assertEq(e.wrongLp(), 0, "no wrong LP recorded");
        assertEq(e.misvaluation(), 0, "no misvaluation recorded");
        assertFalse(e.scaledBlewOrWrong(), "no mis-scale");

        // The same inputs on the patched Stable2: decimals [6, 18], LP 2e18 (not 1e18 + 1e36).
        bytes memory data = abi.encode(uint256(6), uint256(0));
        uint256[] memory dec = s.decodeWellData(data);
        assertEq(dec[0], 6, "decimal0 kept");
        assertEq(dec[1], 18, "decimal1 defaulted to 18");

        uint256[] memory reserves = new uint256[](2);
        reserves[0] = 1_000_000;
        reserves[1] = 1 ether;
        uint256 lp = s.calcLpTokenSupply(reserves, data);
        assertEq(lp, 2 ether, "LP is 1e18 + 1e18");
        assertEq(lp, e.fixedFn().calcLpTokenSupply(reserves, data), "same as the correct decoder");
        console2.log("patched LP for reserves (1e6, 1e18), data (6, 0)");
        console2.log(lp);
    }

    /// The patched decoder still handles every other configuration: explicit decimals pass
    /// through, each zero is defaulted independently, and > 18 still reverts.
    function test_patched_decodeDefaultsEachZeroIndependently() public {
        Stable2 s = new Stable2();

        uint256[] memory d = s.decodeWellData(abi.encode(uint256(6), uint256(8)));
        assertEq(d[0], 6, "explicit decimal0");
        assertEq(d[1], 8, "explicit decimal1");

        d = s.decodeWellData(abi.encode(uint256(0), uint256(6)));
        assertEq(d[0], 18, "decimal0 defaulted");
        assertEq(d[1], 6, "decimal1 kept when decimal0 is 0");

        d = s.decodeWellData(abi.encode(uint256(0), uint256(0)));
        assertEq(d[0], 18, "both defaulted (0)");
        assertEq(d[1], 18, "both defaulted (1)");

        vm.expectRevert(Stable2.InvalidTokenDecimals.selector);
        s.decodeWellData(abi.encode(uint256(6), uint256(19)));

        // LP supply with mixed decimals: 1 whole token at 6 dec + 1 whole token at 8 dec.
        uint256[] memory reserves = new uint256[](2);
        reserves[0] = 1_000_000;
        reserves[1] = 100_000_000;
        assertEq(s.calcLpTokenSupply(reserves, abi.encode(uint256(6), uint256(8))), 2 ether, "mixed decimals");
    }
}
