// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): HatsSignerGate.claimSigner()
// checks maxSigners against the live valid-signer count (_countValidSigners over the
// safe's owners) instead of the cached signerCount, as Hats shipped in hats-zodiac
// commit a29582c. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import "../patch/src/test/10280-h-8-hatssignergate-multihatssignergate-more-than-maxsignatur.sol";

/// Replays the attack's steps on the patched gate, but catches the claim so the
/// rest of the scenario (the payout from the safe) can be observed.
contract PatchedScenario is HatScenario {
    bool public claimed;
    bytes public claimRevert;

    constructor() {
        _wire(false); // the patched HatsSignerGate
    }

    function attempt() external {
        token.mint(address(safe), LOCKED);
        _addInvalidOwner();
        _dropAndReconcile();
        try claimant.callClaim(gate) {
            claimed = true;
        } catch (bytes memory reason) {
            claimRevert = reason;
        }
        bytes memory payout = abi.encodeWithSignature("transfer(address,uint256)", PAYEE, LOCKED);
        safe.execTransaction(address(token), payout, _twoSigs());
    }
}

/// An honest wearer claiming a seat on a gate that has room (grant path) and on a
/// full-owner safe that still has an invalid owner to replace (swap path).
contract HonestClaims is HatScenario {
    Caller public second;

    constructor() {
        token = new Token();
        safe = new Safe();
        gate = new HatsSignerGate(safe, 3, 2, 1);
        claimant = new Caller();
        second = new Caller();
        address[] memory initial = new address[](2);
        initial[0] = A;
        initial[1] = B;
        safe.init(initial, 2, address(gate));
        gate.initSignerCount(2);
        gate.setWearer(A, true);
        gate.setWearer(B, true);
        gate.setWearer(address(claimant), true);
        gate.setWearer(address(second), true);
    }

    function claimFirst() external {
        claimant.callClaim(gate);
    }

    function dropA() external {
        gate.setWearer(A, false);
    }

    function claimSecond() external {
        second.callClaim(gate);
    }
}

// Patch verification for finding 10280 (HatsSignerGate claimSigner exceeds maxSigners).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/10280-h-8-hatssignergate-multihatssignergate-more-than-maxsignatur_exp.sol.
//
// Run offline: cd 10280-h-8-hatssignergate-multihatssignergate-more-than-maxsignatur_exp && forge test --offline -vv
contract Finding10280PatchTest is Test {
    /// Same Exploit, patched gate: claimSigner sees the 2 live valid signers, reverts
    /// MaxSignersReached, and the whole run is rolled back. The safe is never bricked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        Safe safe = e.safe();
        HatsSignerGate gate = e.gate();

        vm.expectRevert(HatsSignerGate.MaxSignersReached.selector);
        e.run();

        // No third valid signer was swapped in: the live count never exceeds the max.
        assertEq(gate.liveValidSigners(), 2, "two valid signers");
        assertLe(gate.liveValidSigners(), gate.maxSigners(), "max held");
        assertFalse(safe.isOwner(address(e.claimant())), "claimant not an owner");

        // The safe still executes: fund it and pay the 1,000 out with the signers' signatures.
        token.mint(address(safe), 1000 ether);
        address[] memory two = new address[](2);
        two[0] = e.A();
        two[1] = e.B();
        bytes memory payout = abi.encodeWithSignature("transfer(address,uint256)", e.PAYEE(), 1000 ether);
        safe.execTransaction(address(token), payout, abi.encode(two));
        assertEq(token.balanceOf(e.PAYEE()), 1000 ether, "payee paid");
        assertEq(token.balanceOf(address(safe)), 0, "safe paid out");

        console2.log("valid signers after blocked claim", gate.liveValidSigners());
        console2.log("payee received", token.balanceOf(e.PAYEE()));
    }

    /// The attack's exact steps with the claim caught: the extra claim is rejected with
    /// MaxSignersReached, the guard's reconcile still passes, and a payout signed by the
    /// two valid signers moves the 1,000 (on the original gate every exec reverts here).
    function test_patched_claimRejectedAndPayoutSucceeds() public {
        PatchedScenario s = new PatchedScenario();
        s.attempt();

        assertFalse(s.claimed(), "extra claim rejected");
        assertEq(s.claimRevert(), abi.encodeWithSelector(HatsSignerGate.MaxSignersReached.selector), "MaxSignersReached");
        assertEq(s.gate().liveValidSigners(), 2, "still two valid signers");
        assertEq(s.token().balanceOf(s.PAYEE()), 1000 ether, "payee received 1000");
        assertEq(s.token().balanceOf(address(s.safe())), 0, "safe paid out");

        console2.log("payout received", s.token().balanceOf(s.PAYEE()));
    }

    /// claimSigner still works for honest wearers: it grants a seat while below the max,
    /// rejects a claim at the max, and swaps out an owner who lost the hat.
    function test_patched_claimSignerStillWorks() public {
        HonestClaims h = new HonestClaims();
        HatsSignerGate gate = h.gate();
        Safe safe = h.safe();

        h.claimFirst(); // 2 valid < 3 max, 2 owners < 3: grant path
        assertTrue(safe.isOwner(address(h.claimant())), "first claimant added");
        assertEq(safe.ownerCount(), 3, "three owners");
        assertEq(gate.liveValidSigners(), 3, "three valid");
        assertEq(gate.signerCount(), 3, "cache follows");

        vm.expectRevert(HatsSignerGate.MaxSignersReached.selector);
        h.claimSecond(); // 3 valid = max

        h.dropA(); // A loses the hat: 2 valid, 3 owners
        h.claimSecond(); // swap path replaces A
        assertTrue(safe.isOwner(address(h.second())), "second claimant swapped in");
        assertFalse(safe.isOwner(h.A()), "invalid owner A swapped out");
        assertEq(gate.liveValidSigners(), 3, "back to three valid");
        assertLe(gate.liveValidSigners(), gate.maxSigners(), "max held");
    }
}
