// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): KelpCooldownHolder stores
// the request id returned by lido.requestWithdrawals() in triggerExtraStep(), and
// finalizeCooldown() checks and claims exactly that request instead of index 0 of
// lido.getWithdrawalRequests(holder). Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/35126-h-13-kelp-finalizecooldown-cannot-claim-the-withdrawal-if-ad.sol";

// Patch verification for finding 35126 (Kelp _finalizeCooldown hardcoded to index 0).
// The control (the dust request freezes the real withdrawal on the original code) is the
// PoC's own test, test/35126-h-13-kelp-finalizecooldown-cannot-claim-the-withdrawal-if-ad_exp.sol.
//
// Run offline: forge test --offline -vv
contract KelpDustWithdrawalPatchTest is Test {
    receive() external payable {}

    /// Same attack, patched holder: the dust request still lands at index 0, but
    /// finalizeCooldown() claims the real 10 ether request, so the exploit's check that
    /// only the dust was claimed fails and the whole run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.deal(address(this), 10.0001 ether);

        vm.expectRevert(bytes("harm not demonstrated: only the dust amount should have been claimed"));
        e.run{value: 10.0001 ether}();

        // The run was rolled back: the attacker kept its ETH, nothing was frozen.
        assertEq(address(this).balance, 10.0001 ether, "attack value returned");
        assertEq(address(e).balance, 0, "exploit holds nothing");

        // Replay the same sequence step by step against the patched holder to show
        // where the 10 ether goes: dust request first, then the real one.
        address vault = makeAddr("vault");
        MockLidoWithdraw lido = new MockLidoWithdraw();
        KelpCooldownHolder holder = new KelpCooldownHolder(vault, lido);
        (bool ok,) = address(lido).call{value: 10.0001 ether}("");
        require(ok);

        lido.requestWithdrawals(100, address(holder)); // adversary's dust request: id 1, index 0
        holder.triggerExtraStep(10 ether); // real request: id 2, index 1
        assertEq(holder.requestId(), 2, "holder recorded its own request");
        assertEq(lido.getWithdrawalRequests(address(holder))[0], 1, "dust still sits at index 0");
        lido.finalize(2);

        (uint256 tokensClaimed, bool finalized) = holder.finalizeCooldown();
        assertTrue(finalized, "finalized");
        assertEq(tokensClaimed, 10 ether, "the real withdrawal is claimed in full");
        assertEq(vault.balance, 10 ether, "vault received the 10 ether");
        (,, bool realClaimed) = lido.statuses(2);
        assertTrue(realClaimed, "real request claimed, not stranded");
        (,, bool dustClaimed) = lido.statuses(1);
        assertFalse(dustClaimed, "the dust request is ignored");
        console2.log("patched: claimed for the vault (wei)", tokensClaimed);
    }

    /// The patched holder waits for its OWN request: a finalized dust request at index 0
    /// does not make finalizeCooldown() report success while the real one is pending.
    function test_patched_waitsForItsOwnRequest() public {
        address vault = makeAddr("vault");
        MockLidoWithdraw lido = new MockLidoWithdraw();
        KelpCooldownHolder holder = new KelpCooldownHolder(vault, lido);
        (bool ok,) = address(lido).call{value: 10.0001 ether}("");
        require(ok);

        lido.requestWithdrawals(100, address(holder)); // id 1 (dust)
        holder.triggerExtraStep(10 ether); // id 2 (real)

        lido.finalize(1); // only the dust request is finalized
        (uint256 claimed, bool finalized) = holder.finalizeCooldown();
        assertFalse(finalized, "not finalized while the real request is pending");
        assertEq(claimed, 0);
        (,, bool realClaimed) = lido.statuses(2);
        assertFalse(realClaimed);

        lido.finalize(2); // now the real request is finalized too
        (claimed, finalized) = holder.finalizeCooldown();
        assertTrue(finalized);
        assertEq(claimed, 10 ether, "real withdrawal claimed once it is finalized");
        assertEq(vault.balance, 10 ether);
    }

    /// Honest flow with no third-party request: the real withdrawal is claimed in full,
    /// as on the original code.
    function test_patched_honestWithdrawalClaimed() public {
        MockLidoWithdraw lido = new MockLidoWithdraw();
        KelpCooldownHolder holder = new KelpCooldownHolder(address(this), lido);
        (bool ok,) = address(lido).call{value: 10 ether}("");
        require(ok);

        (uint256 c0, bool f0) = holder.finalizeCooldown();
        assertFalse(f0, "not triggered yet");
        assertEq(c0, 0);

        uint256 before = address(this).balance;
        holder.triggerExtraStep(10 ether);
        assertEq(holder.requestId(), 1);
        lido.finalize(1);

        (uint256 tokensClaimed, bool finalized) = holder.finalizeCooldown();
        assertTrue(finalized);
        assertEq(tokensClaimed, 10 ether, "claimed in full");
        assertEq(address(this).balance - before, 10 ether, "vault paid");

        vm.expectRevert(bytes("already triggered"));
        holder.triggerExtraStep(1 ether);
    }
}
