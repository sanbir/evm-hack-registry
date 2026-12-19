// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BunniToken._mint keeps
// a holder's referrer once it is set, as Bunni shipped in ERC20Referrer (commit
// 3694e8c). Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs. BunniTokenFixed is left unchanged.
import "../patch/src/test/43540-c-01-any-referrer-can-steal-others-scores-pashov-audit-group.sol";

// Patch verification for finding 43540 (any referrer can steal others' scores).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/43540-c-01-any-referrer-can-steal-others-scores-pashov-audit-group_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding43540PatchTest is Test {
    uint24 internal constant REF_A = 0xA;
    uint24 internal constant REF_B = 0xB;
    address internal constant VICTIM = address(0xA11CE);

    /// Same attack, patched token: the dust mint keeps referrer A, so run()'s
    /// check that A's score was stolen reverts and the reward pot is untouched.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        BunniToken token = e.token();
        Asset reward = e.reward();
        Hub hub = e.hub();

        assertEq(token.scoreOf(REF_A), 100 ether, "setup: A holds the score");
        assertEq(token.balanceOf(VICTIM), 100 ether, "setup: victim shares");
        assertEq(reward.balanceOf(address(hub)), 100 ether + 1, "setup: reward pot");

        vm.expectRevert(bytes("stolen"));
        e.run();

        // The run was rolled back: A still holds the original score, B has none,
        // the attacker received no rewards, and the pot is intact.
        assertEq(token.scoreOf(REF_A), 100 ether, "A keeps the score");
        assertEq(token.scoreOf(REF_B), 0, "B receives nothing");
        assertEq(token.balanceOf(VICTIM), 100 ether, "victim shares unchanged");
        assertEq(reward.balanceOf(address(e)), 0, "attacker paid nothing");
        assertEq(reward.balanceOf(address(hub)), 100 ether + 1, "reward pot intact");
        assertEq(reward.balanceOf(VICTIM), 0, "victim did not claim");
    }

    /// Honest mints still work: the first mint sets the referrer, a later mint
    /// with a different referrer credits the original one, and that referrer
    /// can still claim the score.
    function test_patched_laterMintKeepsFirstReferrer() public {
        Asset asset = new Asset();
        Asset reward = new Asset();
        BunniToken token = new BunniToken();
        Hub hub = new Hub(asset, token, reward);

        token.setPayee(REF_A, VICTIM);
        token.setPayee(REF_B, address(this));

        token.mint(VICTIM, 100 ether, REF_A);
        assertEq(token.scoreOf(REF_A), 100 ether, "first mint sets A");
        assertEq(token.balanceOf(VICTIM), 100 ether, "shares minted");

        token.mint(VICTIM, 1, REF_B);
        assertEq(token.scoreOf(REF_A), 100 ether + 1, "later mint stays on A");
        assertEq(token.scoreOf(REF_B), 0, "B still empty");
        assertEq(token.balanceOf(VICTIM), 100 ether + 1, "dust credited");

        // A mint with referrer 0 also leaves the stored referrer in place.
        token.mint(VICTIM, 1, 0);
        assertEq(token.scoreOf(REF_A), 100 ether + 2, "zero referrer ignored");
        assertEq(token.scoreOf(0), 0, "referrer 0 gets nothing");

        reward.mint(address(hub), 100 ether + 2);
        vm.prank(VICTIM);
        uint256 paid = hub.claim(REF_A);
        assertEq(paid, 100 ether + 2, "A claims the full score");
        assertEq(reward.balanceOf(VICTIM), 100 ether + 2, "payee received rewards");
        assertEq(token.scoreOf(REF_A), 0, "score cleared after claim");

        uint256 paidB = hub.claim(REF_B);
        assertEq(paidB, 0, "B has no score to claim");
        assertEq(reward.balanceOf(address(this)), 0, "B payee received nothing");
    }
}
