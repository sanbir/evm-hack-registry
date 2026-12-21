// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _getResourceLock
// reverts with RLV_InvalidBatchLength unless the batch has exactly one
// execution, the length check Etherspot shipped in commit bbbbf946.
// Everything else is byte-for-byte the vulnerable file, including Exploit.
import "../patch/src/test/61410-c-08-in-resourcelockvalidator-the-validateuserop-function-la.sol";

// Patch verification for finding 61410 (ResourceLockValidator batch length).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61410-c-08-in-resourcelockvalidator-the-validateuserop-function-la_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61410PatchTest is Test {
    uint256 internal constant OWNER_PK = 0x1;

    function _sig(bytes32 root) internal pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(OWNER_PK, root);
        return abi.encodePacked(r, s, v, root);
    }

    /// Same attack, patched validator: the two-item batch reverts, so the
    /// 1,000 USDC never leaves the wallet.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.token().balanceOf(address(e.wallet())), 1_000_000_000, "setup: wallet holds 1000 USDC");
        assertEq(e.token().balanceOf(ATTACKER), 0, "setup: attacker unpaid");

        vm.expectRevert(abi.encodeWithSelector(ResourceLockValidator.RLV_InvalidBatchLength.selector, uint256(2)));
        e.run();

        assertEq(e.token().balanceOf(ATTACKER), 0, "attacker was not paid");
        assertEq(e.token().balanceOf(address(e.wallet())), 1_000_000_000, "wallet kept 1000 USDC");
        assertEq(e.wallet().executions(), 0, "no batch execution ran");
    }

    /// Honest use still works: a length-1 enableSessionKey batch is accepted
    /// and does not move USDC. A wrong signature is still rejected.
    function test_patched_lengthOneEnableStillWorks() public {
        Exploit shape = new Exploit();
        Usdc token = new Usdc();
        ResourceLockValidator validator = new ResourceLockValidator();
        ModularWallet wallet = new ModularWallet(validator, token);
        token.mint(address(wallet), 1_000_000_000);
        wallet.install(WALLET_OWNER);

        PackedUserOperation memory single = shape.singleOp();
        single.signature = _sig(shape.expectedRoot());
        wallet.handleOp(single);
        assertEq(token.balanceOf(address(wallet)), 1_000_000_000, "length-1 op did not move USDC");
        assertEq(token.balanceOf(ATTACKER), 0, "attacker still unpaid");
        assertEq(wallet.executions(), 1, "enableSessionKey ran");

        PackedUserOperation memory bad = shape.singleOp();
        bad.signature = _sig(bytes32(uint256(1)));
        vm.expectRevert();
        wallet.handleOp(bad);
        assertEq(token.balanceOf(address(wallet)), 1_000_000_000, "bad signature left the 1000 USDC");
    }
}
