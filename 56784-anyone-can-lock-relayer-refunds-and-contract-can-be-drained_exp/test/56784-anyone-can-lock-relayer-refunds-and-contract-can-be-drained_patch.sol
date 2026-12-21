// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): claimRelayerRefund
// zeroes relayerRefund[token][msg.sender], the fix Across shipped in PR 826.
// Everything else is byte-for-byte the vulnerable file, including Exploit and
// the attack it runs. SpokePoolFixed is left unchanged.
import "../patch/src/test/56784-anyone-can-lock-relayer-refunds-and-contract-can-be-drained.sol";

contract Relayer {
    function claim(SpokePool pool, address token, address to) external {
        pool.claimRelayerRefund(token, to);
    }
}

// Patch verification for finding 56784 (claimRelayerRefund clears the wrong slot).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/56784-anyone-can-lock-relayer-refunds-and-contract-can-be-drained_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56784PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address internal constant VICTIM = 0x2222222222222222222222222222222222222222;

    /// Same attack, patched SpokePool: the first claim clears the caller's credit
    /// instead of the victim's, and the second claim reverts with "no refund".
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("no refund"));
        e.run();

        // run() deploys inside the reverting call, so replay the same setup and
        // claims on a fresh patched pool to assert the victim's credit and the pool.
        Mini token = new Mini();
        SpokePool pool = new SpokePool(token);
        token.mint(address(pool), 1_000 ether);
        pool.recordRefund(address(this), 100 ether);
        pool.recordRefund(VICTIM, 900 ether);

        pool.claimRelayerRefund(address(token), VICTIM);
        assertEq(pool.refundOf(VICTIM), 900 ether, "victim credit untouched");
        assertEq(pool.refundOf(address(this)), 0, "caller credit cleared");
        assertEq(token.balanceOf(VICTIM), 100 ether, "only the caller's 100 paid out");
        assertEq(token.balanceOf(address(pool)), 900 ether, "victim's 900 still in the pool");
        assertEq(token.balanceOf(ATTACKER), 0, "attacker EOA got nothing");

        vm.expectRevert(bytes("no refund"));
        pool.claimRelayerRefund(address(token), ATTACKER);

        vm.prank(VICTIM);
        pool.claimRelayerRefund(address(token), VICTIM);
        assertEq(token.balanceOf(VICTIM), 1_000 ether, "victim still paid in full");
        assertEq(token.balanceOf(address(pool)), 0, "pool paid the two honest credits");
        assertEq(pool.refundOf(VICTIM), 0, "victim credit cleared by the victim");
    }

    /// An honest relayer can still claim to a different refundAddress. The caller's
    /// credit is cleared, a second claim reverts, and another relayer is paid in full.
    function test_patched_claimToOtherAddressPaysOnce() public {
        Mini token = new Mini();
        SpokePool pool = new SpokePool(token);
        Relayer attacker = new Relayer();
        Relayer victim = new Relayer();
        token.mint(address(pool), 1_000 ether);
        pool.recordRefund(address(attacker), 100 ether);
        pool.recordRefund(address(victim), 900 ether);

        attacker.claim(pool, address(token), ATTACKER);
        assertEq(token.balanceOf(ATTACKER), 100 ether, "one honest claim");
        assertEq(pool.relayerRefund(address(token), address(attacker)), 0, "caller credit cleared");
        assertEq(pool.relayerRefund(address(token), address(victim)), 900 ether, "victim credit untouched");

        vm.expectRevert(bytes("no refund"));
        attacker.claim(pool, address(token), ATTACKER);

        victim.claim(pool, address(token), VICTIM);
        assertEq(token.balanceOf(VICTIM), 900 ether, "victim still paid in full");
        assertEq(token.balanceOf(address(pool)), 0, "pool paid both credits once");
    }
}
