// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Airdrop.withdrawAirdropTokens and
// Airdrop.getCurrentAirdropBalance divide the elapsed seconds by `1 days` instead of by 60,
// as Zokyo's recommendation asks. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/37617-calculation-of-tokenstowithdraw-is-wrong-zokyo-none-devve-ma.sol";

// Patch verification for finding 37617 (Devve airdrop withdrawal counts minutes as days).
// The control (2880 tokens paid for two days on the original code) is the PoC's own test,
// test/37617-calculation-of-tokenstowithdraw-is-wrong-zokyo-none-devve-ma_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding37617PatchTest is Test {
    function setUp() public {
        vm.warp(1_700_000_000);
    }

    /// Same run, patched Airdrop: two days pay 2 tokens, so the exploit's check that the
    /// preview showed 2880 fails and the whole run is rolled back. The pool keeps 2880.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        AirdropToken token = e.token();
        Airdrop airdrop = e.airdrop();

        // The patched preview for the same clock: two days, two tokens.
        assertEq(airdrop.getCurrentAirdropBalance(address(e)), 2 ether, "preview is 2 days, not 2880 minutes");

        vm.expectRevert(bytes("preview"));
        e.run();

        // Rolled back: nothing left the pool, the exploit holds nothing.
        assertEq(token.balanceOf(address(airdrop)), 2880 ether, "pool keeps 2880");
        assertEq(token.balanceOf(address(e)), 0, "exploit got nothing");
        assertEq(e.received(), 0, "received not recorded");
        console2.log("patched preview (wei)", airdrop.getCurrentAirdropBalance(address(e)));
    }

    /// An honest claimant is paid airdropTokensPerDay per whole day elapsed, and the view
    /// agrees with what the withdrawal pays.
    function test_patched_paysOneTokenPerDay() public {
        AirdropToken token = new AirdropToken();
        Airdrop airdrop = new Airdrop(token); // lastWithdraw[this] = now - 2 days

        assertEq(airdrop.getCurrentAirdropBalance(address(this)), 2 ether, "view: 2 days");
        airdrop.withdrawAirdropTokens();
        assertEq(token.balanceOf(address(this)), 2 ether, "paid 2 for 2 days");
        assertEq(airdrop.tokensToWithdraw(), 2 ether, "stored amount");
        assertEq(token.balanceOf(address(airdrop)), 2878 ether, "rest stays");

        // Less than a day later nothing has vested.
        vm.warp(block.timestamp + 23 hours);
        assertEq(airdrop.getCurrentAirdropBalance(address(this)), 0, "view: under a day");

        // Five days after the last withdrawal: five tokens.
        vm.warp(block.timestamp - 23 hours + 5 days);
        assertEq(airdrop.getCurrentAirdropBalance(address(this)), 5 ether, "view: 5 days");
        airdrop.withdrawAirdropTokens();
        assertEq(token.balanceOf(address(this)), 7 ether, "2 + 5 paid");
        assertEq(token.balanceOf(address(airdrop)), 2873 ether, "pool down by 7 in total");
    }
}
