// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ServiceManager.updateDelegation
// always enforces MAX_DELEGATIONS entries and MAX_PUBKEY_LENGTH bytes per key, so the scan in
// verifyDoubleSigning is bounded and fits inside SLASH_GAS. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import {Exploit, ServiceManager, MockToken} from "../patch/src/test/47343-denial-of-slashing-ottersec-none-ethos-evm-pdf.sol";

// Patch verification for finding 47343 (Ethos: growing delegatedValidators blocks a slash).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/47343-denial-of-slashing-ottersec-none-ethos-evm-pdf_exp.sol.
//
// Run offline: forge test --offline -vv
contract DenialOfSlashingPatchTest is Test {
    address internal constant TREASURY = 0x0000000000000000000000000000000000000eE1;
    address internal constant OPERATOR = 0x0000000000000000000000000000000000000a11;
    uint256 internal constant N = 1000 ether;

    function _key(uint256 len) internal pure returns (string memory) {
        bytes memory b = new bytes(len);
        for (uint256 i = 0; i < len; i++) {
            b[i] = bytes1(uint8(65));
        }
        return string(b);
    }

    /// Same attack, patched manager: the first 320-byte delegation is rejected, so the list
    /// never grows, nothing is minted and the run reverts as a whole.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ServiceManager mgr = e.mgr();
        MockToken token = e.stakeToken();

        vm.expectRevert(bytes("pubkey length"));
        e.run();

        assertEq(mgr.delegatedCount(), 0, "delegatedValidators grew");
        assertEq(token.balanceOf(e.OFFENDER()), 0, "offender holds stake");
        assertEq(token.balanceOf(TREASURY), 0, "treasury balance");
        assertEq(mgr.slashedAmount(), 0, "slashed amount");
    }

    /// The worst list the patched manager accepts (MAX_DELEGATIONS keys of MAX_PUBKEY_LENGTH
    /// bytes, every one compared in full) is still slashed inside the same 130000 gas budget,
    /// and any further entry or longer key is rejected.
    function test_patched_fullListStillSlashedWithinBudget() public {
        MockToken token = new MockToken("Stake", "STAKE");
        ServiceManager mgr = new ServiceManager(address(token), OPERATOR, address(this), TREASURY, 0);
        token.mint(address(this), N);
        token.approve(address(mgr), N);

        string memory k = _key(mgr.MAX_PUBKEY_LENGTH());
        for (uint256 i = 0; i < mgr.MAX_DELEGATIONS(); i++) {
            mgr.updateDelegation(k);
        }
        vm.expectRevert(bytes("length cap"));
        mgr.updateDelegation(k);
        assertEq(mgr.delegatedCount(), 3, "cap did not hold");

        ServiceManager.DoubleSigningEvidence memory ev = ServiceManager.DoubleSigningEvidence({validatorPubkey: k});
        bytes memory slashCall = abi.encodeWithSelector(mgr.verifyDoubleSigning.selector, OPERATOR, ev);
        uint256 lo = 0;
        uint256 hi = mgr.SLASH_GAS();
        while (lo + 1 < hi) {
            uint256 mid = (lo + hi) / 2;
            uint256 snap = vm.snapshotState();
            (bool fits,) = address(mgr).call{gas: mid}(slashCall);
            vm.revertToState(snap);
            if (fits) hi = mid;
            else lo = mid;
        }
        console.log("least gas a full-list slash needs:", hi, "of", mgr.SLASH_GAS());

        (bool ok, bytes memory ret) = mgr.attemptSlash(k);
        assertTrue(ok, "slash of a full list failed");
        assertEq(ret.length, 0, "slash returned data");
        assertEq(token.balanceOf(address(this)), 0, "offender kept stake");
        assertEq(token.balanceOf(TREASURY), N, "treasury did not receive N");
        assertEq(mgr.slashedAmount(), N, "slashed amount");
    }

    /// The operator can still register a delegation with a normal key, and a slash still
    /// moves the stake to the treasury.
    function test_patched_oneDelegationSlashesN() public {
        MockToken token = new MockToken("Stake", "STAKE");
        ServiceManager mgr = new ServiceManager(address(token), OPERATOR, address(this), TREASURY, 0);
        token.mint(address(this), N);
        token.approve(address(mgr), N);
        mgr.updateDelegation("ethos-validator-pubkey");

        (bool ok,) = mgr.attemptSlash("ethos-validator-pubkey");

        assertTrue(ok, "short slash failed");
        assertEq(token.balanceOf(address(this)), 0, "offender kept stake");
        assertEq(token.balanceOf(TREASURY), N, "treasury did not receive N");
        assertEq(mgr.slashedAmount(), N, "slashed amount");
    }

    /// A key one byte over the bound is rejected even on an empty list.
    function test_patched_longKeyRejected() public {
        MockToken token = new MockToken("Stake", "STAKE");
        ServiceManager mgr = new ServiceManager(address(token), OPERATOR, address(this), TREASURY, 0);
        string memory tooLong = _key(mgr.MAX_PUBKEY_LENGTH() + 1);
        vm.expectRevert(bytes("pubkey length"));
        mgr.updateDelegation(tooLong);
        assertEq(mgr.delegatedCount(), 0, "long key stored");
    }
}
