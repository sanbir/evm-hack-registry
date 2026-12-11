// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff):
// IPSeedTrust.checkIfBeneficiaryIsATrustedSafe() also requires the beneficiary proxy's
// singleton, read with masterCopy() from the proxy's own code, to be the canonical Safe
// singleton the protocol was configured with (the audit's recommendation). The Exploit
// and its attack are unchanged except that, as the protocol deployer, it passes the
// honest singleton to the IPSeedTrust constructor.
import "../patch/src/test/36310-c-01-withdrawing-collateral-and-fees-and-bypassing-trust-saf.sol";

// Patch verification for Catalyst C-01 (finding 36310). The control (the attack drains
// the escrow on the original code) is the PoC's own test,
// test/36310-c-01-withdrawing-collateral-and-fees-and-bypassing-trust-saf_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding36310PatchTest is Test {
    address internal constant PROTOCOL_TRUSTEE = address(0x7EEE);
    address internal constant SOURCER = address(0x50C5);
    uint256 internal constant COLLATERAL = 100e18;

    /// Same attack, patched trust check: the look-alike Safe (genuine proxy code,
    /// malicious singleton) is rejected, so nothing leaves the escrow.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        IPSeedTrust trust = e.vuln();
        MiniToken token = e.token();

        // the attack's premise still holds: both proxies have the same codehash
        assertEq(address(e.beneficiary()).codehash, address(e.refProxy()).codehash, "codehash differs");
        // but they report different singletons
        assertEq(ISafeProxy130(address(e.beneficiary())).masterCopy(), address(e.malSingleton()), "malicious singleton");
        assertEq(trust.SAFE_SINGLETON_130(), address(e.legitSingleton()), "trusted singleton");

        vm.expectRevert(IPSeedTrust.BeneficiaryIsNotTrustful.selector);
        e.run();

        // Nothing was drained: the escrow keeps all 100e18 and the attacker got nothing.
        assertEq(token.balanceOf(address(trust)), COLLATERAL, "escrow intact");
        assertEq(trust.collateral(), COLLATERAL, "collateral still booked");
        assertEq(token.balanceOf(address(e.beneficiary())), 0, "attacker safe got nothing");
        assertEq(token.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(e.profit(), 0, "no profit");

        // and the malicious safe is rejected on its own
        address maliciousSafe = address(e.beneficiary());
        vm.expectRevert(IPSeedTrust.BeneficiaryIsNotTrustful.selector);
        trust.checkIfBeneficiaryIsATrustedSafe(maliciousSafe);
        emit log_named_uint("escrow after attack", token.balanceOf(address(trust)));
    }

    /// An honest 2/2 Safe (canonical proxy over the canonical singleton, co-owned by the
    /// protocolTrustee) still passes the check and receives the collateral.
    function test_patched_honestSafeClaimsCollateral() public {
        MiniToken token = new MiniToken();
        LegitSafeSingleton singleton = new LegitSafeSingleton(SOURCER, PROTOCOL_TRUSTEE);
        GnosisSafeProxy safe = new GnosisSafeProxy(address(singleton));
        IPSeedTrust trust = new IPSeedTrust(token, PROTOCOL_TRUSTEE, address(safe).codehash, address(singleton));

        token.mint(address(trust), COLLATERAL);
        trust.configureProject(address(safe), COLLATERAL);

        trust.checkIfBeneficiaryIsATrustedSafe(address(safe));
        trust.claimCollateral();

        assertEq(token.balanceOf(address(safe)), COLLATERAL, "honest safe received the collateral");
        assertEq(token.balanceOf(address(trust)), 0, "escrow released");
        assertEq(trust.collateral(), 0, "collateral cleared");
        emit log_named_uint("honest safe balance", token.balanceOf(address(safe)));
    }

    /// The other checks keep working: a canonical Safe without the trustee as owner, a
    /// non-Safe contract and an EOA are rejected; with no trustee configured the check is off.
    function test_patched_otherBeneficiariesStillRejected() public {
        MiniToken token = new MiniToken();
        LegitSafeSingleton singleton = new LegitSafeSingleton(SOURCER, PROTOCOL_TRUSTEE);
        GnosisSafeProxy safe = new GnosisSafeProxy(address(singleton));
        IPSeedTrust trust = new IPSeedTrust(token, PROTOCOL_TRUSTEE, address(safe).codehash, address(singleton));

        // canonical proxy + canonical code, but the trustee is not an owner
        LegitSafeSingleton otherOwners = new LegitSafeSingleton(SOURCER, address(0xBEEF));
        IPSeedTrust trustOther = new IPSeedTrust(token, PROTOCOL_TRUSTEE, address(safe).codehash, address(otherOwners));
        GnosisSafeProxy noTrusteeSafe = new GnosisSafeProxy(address(otherOwners));
        vm.expectRevert(IPSeedTrust.BeneficiaryIsNotTrustful.selector);
        trustOther.checkIfBeneficiaryIsATrustedSafe(address(noTrusteeSafe));

        // a contract that is not the Safe proxy (codehash mismatch; masterCopy is never called)
        vm.expectRevert(IPSeedTrust.BeneficiaryIsNotTrustful.selector);
        trust.checkIfBeneficiaryIsATrustedSafe(address(singleton));

        // an EOA
        vm.expectRevert(IPSeedTrust.BeneficiaryIsNotTrustful.selector);
        trust.checkIfBeneficiaryIsATrustedSafe(address(0xCAFE));

        // no trustee configured: the check is skipped, as before
        IPSeedTrust open = new IPSeedTrust(token, address(0), address(safe).codehash, address(singleton));
        open.checkIfBeneficiaryIsATrustedSafe(address(0xCAFE));
    }
}
