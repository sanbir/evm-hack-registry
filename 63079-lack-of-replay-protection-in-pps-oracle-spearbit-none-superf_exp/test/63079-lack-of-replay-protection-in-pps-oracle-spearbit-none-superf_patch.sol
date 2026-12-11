// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Oracle.update() signs over
// block.chainid, the oracle's own address and a nonce, and consumes the nonce on every
// accepted update, as Superform did in ECDSAPPSOracle (EIP-712 domain + nonce).
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import {
    Asset,
    Exploit,
    Oracle,
    Vault
} from "../patch/src/test/63079-lack-of-replay-protection-in-pps-oracle-spearbit-none-superf.sol";

// Patch verification for finding 63079 (no replay protection in the PPS oracle).
// The control (the replay succeeds on the original code) is the PoC's own test,
// test/63079-lack-of-replay-protection-in-pps-oracle-spearbit-none-superf_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding63079PatchTest is Test {
    // anvil / hardhat default account 0, the PoC's validator 0xf39F...2266
    uint256 internal constant SIGNER_PK = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;
    address internal constant SIGNER = 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266;
    address internal constant STRATEGY = 0x000000000000000000000000000000000000bEEF;
    uint256 internal constant TS = 1_700_000_000;

    /// The digest the patched oracle expects for (price, current nonce).
    function _sign(Oracle oracle, uint256 price, uint256 nonce_)
        internal
        view
        returns (uint8 v, bytes32 r, bytes32 s)
    {
        bytes32 messageHash = keccak256(
            abi.encodePacked(block.chainid, address(oracle), STRATEGY, price, uint256(0), SIGNER, uint256(1), TS, nonce_)
        );
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", messageHash));
        (v, r, s) = vm.sign(SIGNER_PK, ethSigned);
    }

    /// Same attack, patched oracle: the PoC's signature carries no nonce or domain, so it
    /// no longer recovers the validator and run() reverts. Nothing is paid out.
    function test_patched_exploitBlocked() public {
        assertEq(vm.addr(SIGNER_PK), SIGNER, "setup: validator key");
        Exploit e = new Exploit();
        Oracle oracle = e.oracle();
        Asset asset = e.asset();

        vm.expectRevert(bytes("signer"));
        e.run();

        assertEq(oracle.pps(), 1 ether, "fair price stands");
        assertEq(oracle.uses(), 0, "no signature accepted");
        assertEq(oracle.nonce(), 0, "no nonce consumed");
        assertEq(asset.balanceOf(address(e)), 0, "redeemer paid nothing");
        assertEq(e.payout(), 0, "no payout");
    }

    /// The replay itself, with a signature that is valid for the patched oracle: the first
    /// use is accepted and consumes nonce 0, the second use of the same v/r/s reverts, and
    /// the 100-share redeem pays the fair 100 ASSET instead of 200.
    function test_patched_replayOfValidSignatureRejected() public {
        Exploit e = new Exploit();
        Oracle oracle = e.oracle();
        Asset asset = e.asset();
        Vault vault = e.vault();
        asset.mint(address(vault), 200 ether);
        vault.mintShares(address(this), 100 ether);

        (uint8 v, bytes32 r, bytes32 s) = _sign(oracle, 2 ether, 0);
        oracle.update(STRATEGY, 2 ether, 0, SIGNER, 1, TS, v, r, s);
        assertEq(oracle.pps(), 2 ether, "first use accepted");
        assertEq(oracle.nonce(), 1, "nonce 0 consumed");

        oracle.postFresh(1 ether);

        vm.expectRevert(bytes("signer"));
        oracle.update(STRATEGY, 2 ether, 0, SIGNER, 1, TS, v, r, s);

        assertEq(oracle.pps(), 1 ether, "fresh price stands");
        assertEq(oracle.uses(), 1, "signature used once");
        uint256 payout = vault.redeem(address(this));
        assertEq(payout, 100 ether, "fair payout");
        assertEq(asset.balanceOf(address(this)), 100 ether, "no overpay");
        assertEq(asset.balanceOf(address(vault)), 100 ether, "vault keeps the other 100");
    }

    /// Honest validators still update the price: each new signature over the current nonce
    /// is accepted in turn, and the vault pays at the latest signed price.
    function test_patched_sequentialSignedUpdatesWork() public {
        Asset asset = new Asset();
        Oracle oracle = new Oracle(SIGNER);
        Vault vault = new Vault(asset, oracle);
        asset.mint(address(vault), 300 ether);
        vault.mintShares(address(this), 100 ether);

        (uint8 v0, bytes32 r0, bytes32 s0) = _sign(oracle, 2 ether, 0);
        oracle.update(STRATEGY, 2 ether, 0, SIGNER, 1, TS, v0, r0, s0);
        (uint8 v1, bytes32 r1, bytes32 s1) = _sign(oracle, 1.5 ether, 1);
        oracle.update(STRATEGY, 1.5 ether, 0, SIGNER, 1, TS, v1, r1, s1);

        assertEq(oracle.nonce(), 2, "two nonces consumed");
        assertEq(oracle.uses(), 2, "two updates");
        assertEq(oracle.pps(), 1.5 ether, "latest signed price");
        assertEq(vault.redeem(address(this)), 150 ether, "redeem at the latest price");
        assertEq(asset.balanceOf(address(this)), 150 ether, "paid");
    }

    /// The domain part of the fix: a signature made for one oracle does not verify on
    /// another oracle with the same validator, even at the same nonce.
    function test_patched_signatureBoundToOracle() public {
        Oracle a = new Oracle(SIGNER);
        Oracle b = new Oracle(SIGNER);
        (uint8 v, bytes32 r, bytes32 s) = _sign(a, 2 ether, 0);

        vm.expectRevert(bytes("signer"));
        b.update(STRATEGY, 2 ether, 0, SIGNER, 1, TS, v, r, s);
        assertEq(b.pps(), 1 ether, "other oracle unchanged");

        a.update(STRATEGY, 2 ether, 0, SIGNER, 1, TS, v, r, s);
        assertEq(a.pps(), 2 ether, "intended oracle accepts it");
    }
}
