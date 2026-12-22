// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PccsRouter.getCrl()
// rejects a CRL whose expiry is before block.timestamp, as Automata shipped in
// DCAP PR #19. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/53368-certificate-chain-verification-allows-expired-and-irrelevant.sol";

// Patch verification for finding 53368 (expired / irrelevant CRLs accepted).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53368-certificate-chain-verification-allows-expired-and-irrelevant_exp.sol.
//
// Run offline: cd 53368-certificate-chain-verification-allows-expired-and-irrelevant_exp && forge test --offline -vv
contract Finding53368PatchTest is Test {
    /// Same Exploit, patched router: getCrl reverts on the expired platform CRL,
    /// so verifyCertChain never returns true and the escrow keeps its 5 tokens.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Usd usd = e.usd();
        Escrow escrow = e.escrow();

        vm.expectRevert(abi.encodeWithSelector(PccsRouter.CrlExpiredOrNotFound.selector, uint8(1)));
        e.run();

        assertEq(usd.balanceOf(address(escrow)), 5 ether, "escrow keeps the bounty");
        assertEq(usd.balanceOf(address(e)), 0, "attacker got nothing");
        // The revert also rolls back the Exploit's own storage, so these two only
        // confirm the rollback; the balance asserts above prove the harm is gone.
        assertFalse(e.accepted(), "chain did not accept the revoked cert");
        assertEq(e.taken(), 0, "no payout");
    }

    /// An honest caller with a current CRL that does not list the serial still
    /// verifies and is paid the 5 token bounty.
    function test_patched_currentCrlStillPaysHonestCert() public {
        Usd usd = new Usd();
        PcsDao dao = new PcsDao();
        CrlHelper helper = new CrlHelper();
        PccsRouter router = new PccsRouter(dao);
        X509ChainBase chain = new X509ChainBase(router, helper);
        Escrow escrow = new Escrow(usd, chain);

        dao.setCrl(1, abi.encode(uint256(1), uint256(2)), 100, bytes32(uint256(0x111)));
        dao.setCrl(0, abi.encode(uint256(9)), 100, bytes32(uint256(0x222)));
        usd.mint(address(escrow), 5 ether);

        (bool valid, bytes memory crl) = router.getCrl(1);
        assertTrue(valid, "current platform CRL is returned");
        assertEq(crl.length, 64, "stored serials 1 and 2");

        Cert[] memory certs = new Cert[](3);
        certs[0] = Cert("Intel SGX PCK Platform CA", 42);
        certs[1] = Cert("Intel SGX Root CA", 7);
        certs[2] = Cert("leaf", 8);

        assertTrue(chain.verifyCertChain(certs), "honest serial verifies");
        uint256 paid = escrow.claim(certs);
        assertEq(paid, 5 ether, "escrow paid the honest caller");
        assertEq(usd.balanceOf(address(this)), 5 ether, "caller holds 5");
        assertEq(usd.balanceOf(address(escrow)), 0, "escrow emptied");
    }

    /// A current CRL still rejects a listed serial, and an expired CRL still
    /// cannot be read even when the serial is absent from the stored bytes.
    function test_patched_revokedAndExpiredCrlStillRejected() public {
        Usd usd = new Usd();
        PcsDao dao = new PcsDao();
        CrlHelper helper = new CrlHelper();
        PccsRouter router = new PccsRouter(dao);
        X509ChainBase chain = new X509ChainBase(router, helper);
        Escrow escrow = new Escrow(usd, chain);

        dao.setCrl(1, abi.encode(uint256(1), uint256(2)), 100, bytes32(uint256(0x111)));
        dao.setCrl(0, abi.encode(uint256(9)), 100, bytes32(uint256(0x222)));
        usd.mint(address(escrow), 5 ether);

        Cert[] memory revoked = new Cert[](3);
        revoked[0] = Cert("Intel SGX PCK Platform CA", 1);
        revoked[1] = Cert("Intel SGX Root CA", 7);
        revoked[2] = Cert("leaf", 8);
        assertFalse(chain.verifyCertChain(revoked), "listed serial is revoked");
        vm.expectRevert(bytes("revoked"));
        escrow.claim(revoked);
        assertEq(usd.balanceOf(address(escrow)), 5 ether, "revoked serial is not paid");

        dao.setCrl(1, abi.encode(uint256(1), uint256(2)), 0, bytes32(uint256(0x111)));
        vm.expectRevert(abi.encodeWithSelector(PccsRouter.CrlExpiredOrNotFound.selector, uint8(1)));
        router.getCrl(1);
        assertEq(usd.balanceOf(address(escrow)), 5 ether, "expired CRL pays nothing");
    }
}
