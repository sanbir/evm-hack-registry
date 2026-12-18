// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): HatsSignerGate.checkTransaction()
// records a hash of the safe's owners and checkAfterExecution() reverts
// SignersCannotChangeOwners if the owner list changed during the transaction, as Hats
// shipped in hats-zodiac commit 3ba11e0 (PR #5). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/10281-h-9-signers-can-bypass-checks-and-change-threshold-within-a.sol";

/// Replays the attack's steps on the patched gate, but catches the removal so the
/// rest of the scenario (the two-signature transfer) can be observed.
contract PatchedScenario is ThresholdScenario {
    bool public removed;
    bytes public removeRevert;
    bool public shortPaid;
    bytes public shortRevert;

    constructor() {
        _wire(false); // the patched HatsSignerGate
    }

    function attempt() external {
        token.mint(address(safe), LOCKED);
        address[] memory owners_ = safe.getOwners();
        bytes memory drop = abi.encodeWithSignature(
            "removeOwner(address,address,uint256)", owners_[owners_.length - 2], owners_[owners_.length - 1], 2
        );
        try safe.execTransaction(address(safe), drop, _sigs(3)) {
            removed = true;
        } catch (bytes memory reason) {
            removeRevert = reason;
        }
        try safe.execTransaction(address(token), _payout(), _sigs(2)) {
            shortPaid = true;
        } catch (bytes memory reason) {
            shortRevert = reason;
        }
    }
}

/// Honest signers using the patched safe: two ordinary 3-of-3 transactions in a row.
contract HonestSigners is ThresholdScenario {
    address public constant PAYEE = 0x000000000000000000000000000000000000bEEF;

    constructor() {
        _wire(false); // the patched HatsSignerGate
    }

    function pay(uint256 amount) external {
        token.mint(address(safe), amount);
        safe.execTransaction(
            address(token), abi.encodeWithSignature("transfer(address,uint256)", PAYEE, amount), _sigs(3)
        );
    }
}

// Patch verification for finding 10281 (signers change the threshold inside one transaction).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/10281-h-9-signers-can-bypass-checks-and-change-threshold-within-a_exp.sol.
//
// Run offline: cd 10281-h-9-signers-can-bypass-checks-and-change-threshold-within-a_exp && forge test --offline -vv
contract Finding10281PatchTest is Test {
    /// Same Exploit, patched gate: the 3-signature removeOwner transaction reverts
    /// SignersCannotChangeOwners in the post-check, and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Safe safe = e.safe();
        Token token = e.token();

        vm.expectRevert(HatsSignerGate.SignersCannotChangeOwners.selector);
        e.run();

        assertEq(safe.getThreshold(), 3, "threshold stays 3");
        assertEq(safe.ownerCount(), 3, "no owner removed");
        assertEq(token.balanceOf(e.ATTACKER()), 0, "attacker got nothing");
        assertEq(e.gate().correctThreshold(), 3, "correct threshold stays 3");

        console2.log("threshold after blocked run", safe.getThreshold());
        console2.log("attacker balance", token.balanceOf(e.ATTACKER()));
    }

    /// The attack's steps with the removal caught: the removal reverts
    /// SignersCannotChangeOwners, the threshold stays 3, and the two-signature
    /// transfer still reverts InvalidSigners, so the safe keeps its 1,000.
    function test_patched_removalRejectedAndFundsStay() public {
        PatchedScenario s = new PatchedScenario();
        s.attempt();

        assertFalse(s.removed(), "removal rejected");
        assertEq(
            s.removeRevert(),
            abi.encodeWithSelector(HatsSignerGate.SignersCannotChangeOwners.selector),
            "SignersCannotChangeOwners"
        );
        assertEq(s.safe().getThreshold(), 3, "threshold stays 3");
        assertEq(s.safe().ownerCount(), 3, "three owners");
        assertFalse(s.shortPaid(), "two signatures cannot pay");
        assertEq(s.shortRevert(), abi.encodeWithSelector(HatsSignerGate.InvalidSigners.selector), "InvalidSigners");
        assertEq(s.token().balanceOf(s.ATTACKER()), 0, "attacker got nothing");
        assertEq(s.token().balanceOf(address(s.safe())), 1000 ether, "safe keeps 1000");

        console2.log("safe balance", s.token().balanceOf(address(s.safe())));
    }

    /// The patched guard still lets honest signers transact: two ordinary 3-of-3
    /// transfers in a row pass both checks (the owner hash is re-recorded each time).
    function test_patched_honestTransactionsStillWork() public {
        HonestSigners h = new HonestSigners();
        h.pay(600 ether);
        h.pay(400 ether);

        assertEq(h.token().balanceOf(h.PAYEE()), 1000 ether, "payee received 1000");
        assertEq(h.token().balanceOf(address(h.safe())), 0, "safe paid out");
        assertEq(h.safe().getThreshold(), 3, "threshold unchanged");
        assertEq(h.safe().ownerCount(), 3, "owners unchanged");

        console2.log("payee received", h.token().balanceOf(h.PAYEE()));
    }
}
