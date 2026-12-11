// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vulnerable.newMaker() now only
// accepts a pool the Uniswap V3 factory deployed, the check Ammplify shipped in
// AmmplifyPublic PR #43 (commit 16626fc, PoolValidation.validate). The reduced model has no
// tokens or fee tiers, so the factory lookup getPool(token0, token1, fee) == pool becomes
// "the factory deployed this address" (UniV3FactoryModel.isPool). Everything else, including
// the Exploit and the attack it runs, is byte-for-byte the vulnerable file.
import "../patch/src/test/63179-ammplify-malicious-pool.sol";

// Patch verification for finding 63179 (Ammplify: malicious pool address drains protocol tokens).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63179-ammplify-malicious-pool_exp.sol.
//
// Run offline: forge test --offline -vv
contract Ammplify63179PatchTest is Test {
    /// Same attack, patched code: the exploit passes its own address 0xBEEF as the pool.
    /// The factory never deployed it, so newMaker reverts and the protocol keeps its tokens.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vulnerable bug = e.bug();
        assertEq(bug.protocolTokens(), 1000, "setup: protocol holds 1000 tokens");
        assertFalse(bug.factory().isPool(address(0xBEEF)), "setup: 0xBEEF is not a factory pool");

        vm.expectRevert(bytes("UnrecognizedPool"));
        e.attack();

        assertEq(bug.protocolTokens(), 1000, "protocol token accounting untouched");
        assertEq(bug.pool(), address(0), "attacker pool not recorded");
        assertFalse(e.success(), "attack recorded no success");
    }

    /// A contract the attacker deploys itself (the real attack's malicious pool) is refused too:
    /// having code is not enough, only factory-deployed pools count.
    function test_patched_selfDeployedPoolRejected() public {
        Vulnerable bug = new Vulnerable();
        address fake = address(new UniV3PoolModel()); // same code as a real pool, not from the factory
        address otherFactoryPool = new UniV3FactoryModel().createPool(); // a pool from another factory

        vm.expectRevert(bytes("UnrecognizedPool"));
        bug.newMaker(fake);
        vm.expectRevert(bytes("UnrecognizedPool"));
        bug.newMaker(otherFactoryPool);

        assertEq(bug.protocolTokens(), 1000, "protocol token accounting untouched");
        assertEq(bug.pool(), address(0), "no pool recorded");
    }

    /// Honest maker: a pool anyone created through the factory (permissionless, like Uniswap's
    /// createPool) is accepted and recorded as the position's pool.
    function test_patched_factoryPoolAccepted() public {
        Vulnerable bug = new Vulnerable();
        address maker = makeAddr("maker");

        vm.prank(maker);
        address genuine = bug.factory().createPool();
        assertTrue(bug.factory().isPool(genuine), "factory registered its pool");

        vm.prank(maker);
        bug.newMaker(genuine);

        assertEq(bug.pool(), genuine, "position opened on the genuine pool");
    }
}
