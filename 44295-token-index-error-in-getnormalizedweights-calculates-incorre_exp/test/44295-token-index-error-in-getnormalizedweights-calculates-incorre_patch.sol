// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _getNormalizedWeights
// no longer decrements tokenIndex before reading the second weight word, the fix
// QuantAMM shipped in commit 60815f2. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/44295-token-index-error-in-getnormalizedweights-calculates-incorre.sol";

// Patch verification for finding 44295 (tokenIndex -= 4 in _getNormalizedWeights).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/44295-token-index-error-in-getnormalizedweights-calculates-incorre_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44295PatchTest is Test {
    /// Same attack, patched pool: token 4's weight stays 0.2e18, so the run's
    /// check for the buggy 0.6e18 reverts and the withdrawal is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        QuantAMMWeightedPool pool = e.pool();

        vm.expectRevert(bytes("buggy weight"));
        e.run();

        assertEq(token.balanceOf(address(pool)), 1000e18, "pool kept the reserve");
        assertEq(token.balanceOf(address(e)), 0, "withdrawer received nothing");
        assertEq(pool._getNormalizedWeights()[4], 2e17, "token 4 weight stays 0.2e18");
    }

    /// An honest withdrawal still works: token 4 is paid at the fair 0.2e18 weight.
    function test_patched_withdrawPaysFairToken4Share() public {
        MockToken token = new MockToken();
        QuantAMMWeightedPool pool = new QuantAMMWeightedPool(token);
        token.mint(address(pool), 1000e18);

        uint256[] memory w = pool._getNormalizedWeights();
        assertEq(w[0], 2e17, "token 0 weight unchanged");
        assertEq(w[4], 2e17, "token 4 weight is the stored 0.2e18");

        uint256 paid = pool.withdrawToken4();
        assertEq(paid, 200e18, "fair payment at weight 0.2e18");
        assertEq(token.balanceOf(address(this)), 200e18, "caller received 200e18");
        assertEq(token.balanceOf(address(pool)), 800e18, "LPs keep 800e18");
    }
}
