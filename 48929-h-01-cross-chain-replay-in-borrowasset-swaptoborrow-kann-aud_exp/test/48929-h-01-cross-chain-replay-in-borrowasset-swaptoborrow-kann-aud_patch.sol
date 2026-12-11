// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BorrowPool._draw() hashes
// block.chainid as a seventh field, the change Kann Audits recommended for H-01.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the
// signature it replays.
import "../patch/src/test/48929-h-01-cross-chain-replay-in-borrowasset-swaptoborrow-kann-aud.sol";

// Patch verification for finding 48929 (cross-chain replay in borrowAsset / swapToBorrow).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/48929-h-01-cross-chain-replay-in-borrowasset-swaptoborrow-kann-aud_exp.sol.
//
// Run (local, no fork): forge test --offline -vv
contract Finding48929PatchTest is Test {
    // Anvil/Foundry default account #1, the key behind Exploit.BORROWER (0x7099...79C8).
    uint256 constant BORROWER_KEY = 0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d;

    /// Same attack, patched pools: the signature has no chain id in it, so it no longer
    /// recovers the borrower on chain A, and nothing is drawn from either pool.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset borrowToken = e.borrowToken();
        Asset collateral = e.collateral();
        BorrowPool chainA = e.chainA();
        BorrowPool chainB = e.chainB();

        vm.expectRevert(bytes("signer"));
        e.run();

        assertEq(borrowToken.balanceOf(e.BORROWER()), 0, "borrower got nothing");
        assertEq(borrowToken.balanceOf(address(chainA)), 1_000 ether, "chain A keeps 1000");
        assertEq(borrowToken.balanceOf(address(chainB)), 1_000 ether, "chain B keeps 1000");
        assertEq(chainA.drawn() + chainB.drawn(), 0, "nothing drawn");
        assertEq(chainA.nonceOf(e.BORROWER()) + chainB.nonceOf(e.BORROWER()), 0, "no nonce consumed");
        assertEq(collateral.balanceOf(address(e)), 3_000 ether, "no collateral escrowed");
    }

    /// The patched pool still serves honest borrowers: a signature over the chain-bound
    /// hash borrows on its own chain, the same signature is rejected on another chain,
    /// and a signature made for that other chain borrows there.
    function test_patched_chainBoundSignatureBorrowsOnlyOnItsChain() public {
        address borrower = vm.addr(BORROWER_KEY);
        Asset collateral = new Asset("COLL");
        Asset borrowToken = new Asset("USDC");
        BorrowPool poolA = new BorrowPool(collateral, borrowToken, borrower);
        BorrowPool poolB = new BorrowPool(collateral, borrowToken, borrower);
        collateral.mint(address(this), 3_000 ether);
        borrowToken.mint(address(poolA), 1_000 ether);
        borrowToken.mint(address(poolB), 1_000 ether);
        collateral.approve(address(poolA), 1_500 ether);
        collateral.approve(address(poolB), 1_500 ether);

        // Chain A (the test chain): a signature for this chain id borrows.
        uint256 chainA = block.chainid;
        (uint8 v, bytes32 r, bytes32 s) = _sign(0, chainA);
        poolA.borrowAsset(1, 1, 1_500 ether, 1_000 ether, r, s, v);
        assertEq(borrowToken.balanceOf(borrower), 1_000 ether, "borrowed on chain A");
        assertEq(poolA.nonceOf(borrower), 1, "chain A nonce consumed");
        assertEq(poolA.drawn(), 1_000 ether, "chain A drawn");
        assertEq(collateral.balanceOf(address(poolA)), 1_500 ether, "chain A collateral escrowed");

        // Chain B (another chain id, nonce still 0): the chain A signature is rejected.
        vm.chainId(chainA + 1);
        vm.expectRevert(bytes("signer"));
        poolB.swapToBorrow(1, 1, 1_500 ether, 1_000 ether, r, s, v);
        assertEq(borrowToken.balanceOf(address(poolB)), 1_000 ether, "chain B keeps 1000");

        // A signature the borrower makes for chain B works there.
        (v, r, s) = _sign(0, chainA + 1);
        poolB.swapToBorrow(1, 1, 1_500 ether, 1_000 ether, r, s, v);
        assertEq(borrowToken.balanceOf(borrower), 2_000 ether, "borrowed on chain B with its own signature");
        assertEq(poolB.nonceOf(borrower), 1, "chain B nonce consumed");
    }

    function _sign(uint256 nonce, uint256 chainId) internal pure returns (uint8 v, bytes32 r, bytes32 s) {
        address borrower = vm.addr(BORROWER_KEY);
        bytes32 borrowHash =
            keccak256(abi.encode(uint256(1), uint256(1), 1_500 ether, 1_000 ether, borrower, nonce, chainId));
        bytes32 digest = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", borrowHash));
        (v, r, s) = vm.sign(BORROWER_KEY, digest);
    }
}
