// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SgxVerifier.verifyProof is
// restricted to the registered TaikoL1 (`onlyTaiko`), the access control Taiko added in
// PR #15514. Everything else, including the Exploit and the attack it runs, is unchanged.
import "../patch/src/test/36000-sgx-verifyproof-allows-front-running-to-prevent-proving-l2-b.sol";

// Patch verification for finding 36000 (SgxVerifier.verifyProof can be front-run).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/36000-sgx-verifyproof-allows-front-running-to-prevent-proving-l2-b_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding36000PatchTest is Test {
    address constant INSTANCE = 0x70997970C51812dc3A010C7d01b50e0d17dc79C8;
    address constant NEW_INSTANCE = 0x5555555555555555555555555555555555555555;
    address constant PROVER = 0x2222222222222222222222222222222222222222;
    uint8 constant V = 27;
    bytes32 constant R = 0x221ba1e501f28021b838e56f616b339623d0917d77f35015d362577bdc555e45;
    bytes32 constant S = 0x6a1648d3bdf97395ff91cc16aaa07e1909f7ae7dacf31d428eddb4f71d4cbb04;

    /// Same attack, patched verifier: the front-runner's verifyProof call reverts, the
    /// instance does not rotate, and the assigned prover can still prove and is paid.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SgxVerifier verifier = e.verifier();
        TaikoL1 taiko = e.taiko();
        Reward reward = e.reward();
        assertEq(verifier.taiko(), address(taiko), "setup: TaikoL1 is the bound caller");

        vm.expectRevert(SgxVerifier.RESOLVER_DENIED.selector);
        e.run();

        // The front-run did not consume the rotation.
        assertEq(verifier.instances(1), INSTANCE, "instance not rotated");
        assertFalse(taiko.proved(1), "nothing proved yet");
        assertEq(reward.balanceOf(PROVER), 0, "prover not paid yet");

        // The assigned prover now submits the same proof through TaikoL1 and is paid.
        vm.prank(address(e));
        reward.transfer(address(taiko), 5 ether); // the same 5 TKO run() would have posted
        taiko.proveBlock(1, NEW_INSTANCE, V, R, S, PROVER);
        assertTrue(taiko.proved(1), "block proved");
        assertEq(reward.balanceOf(PROVER), 5 ether, "prover received 5 TKO");
        assertEq(reward.balanceOf(address(taiko)), 0, "reward forwarded");
        assertEq(verifier.instances(1), NEW_INSTANCE, "instance rotated by TaikoL1");
    }

    /// An outside caller presenting a copied proof directly is rejected as well.
    function test_patched_directFrontRunReverts() public {
        SgxVerifier verifier = new SgxVerifier(INSTANCE);
        new TaikoL1(verifier, new Reward());
        vm.prank(address(0xBEEF));
        vm.expectRevert(SgxVerifier.RESOLVER_DENIED.selector);
        verifier.verifyProof(1, NEW_INSTANCE, V, R, S);
        assertEq(verifier.instances(1), INSTANCE, "instance unchanged");
    }

    /// Honest flow still works: TaikoL1 proves with the instance signature, the instance
    /// rotates and the prover is paid; the TaikoL1 binding cannot be replaced afterwards.
    function test_patched_proveBlockStillPaysProver() public {
        Reward reward = new Reward();
        SgxVerifier verifier = new SgxVerifier(INSTANCE);
        TaikoL1 taiko = new TaikoL1(verifier, reward);
        reward.mint(address(taiko), 5 ether);

        taiko.proveBlock(1, NEW_INSTANCE, V, R, S, PROVER);
        assertTrue(taiko.proved(1), "proved");
        assertEq(reward.balanceOf(PROVER), 5 ether, "prover received 5 TKO");
        assertEq(reward.balanceOf(address(taiko)), 0, "TaikoL1 paid the reward");
        assertEq(verifier.instances(1), NEW_INSTANCE, "instance rotated");

        vm.expectRevert(bytes("bound"));
        verifier.bindTaiko();
        assertEq(verifier.taiko(), address(taiko), "binding unchanged");
    }
}
