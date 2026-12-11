// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AmpleEarnRouter.batchSetMerkleRootsStrict()
// now checks its own caller with the target vault's role check (payout manager or owner) before
// forwarding to vault.setMerkleRoots(). Everything else is the vulnerable file, including the
// Exploit, the Attacker and the setup that registers the router as a payout manager.
import "../patch/src/test/64041-c-01-unrestricted-router-allows-unauthorized-merkle-root-set.sol";

// Patch verification for finding 64041 (Pashov AmpleEarn C-01).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/64041-c-01-unrestricted-router-allows-unauthorized-merkle-root-set_exp.sol.
//
// Run offline: forge test --offline -vv
contract AmpleEarnRouterAuthPatchTest is Test {
    /// Same attack, patched router: the attacker is neither a payout manager nor the
    /// vault owner, so the router refuses to forward the forged root.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken tok = e.tok();
        AmpleEarn vault = e.vault();
        assertTrue(vault.isPayoutManager(address(e.router())), "setup: router is a payout manager");
        assertEq(tok.balanceOf(address(vault)), e.STEAL(), "setup: vault funded");

        vm.expectRevert(AmpleErrorsLib.NotPayoutManagerRole.selector);
        e.run();

        // No root was set and nothing left the vault.
        assertEq(vault.nextPayoutId(), 0, "no payout created");
        assertEq(vault.designatedRecipientsRoot(0), bytes32(0), "no forged root");
        assertEq(tok.balanceOf(address(vault)), e.STEAL(), "vault keeps its 100 USDC");
        assertEq(tok.balanceOf(address(e.attacker())), 0, "attacker got nothing");
    }

    /// The router still batches root updates for real payout managers and the vault
    /// owner, and the designated recipient can claim the payout.
    function test_patched_managerBatchSetAndClaimStillWork() public {
        MockToken tok = new MockToken();
        address owner = makeAddr("owner");
        address manager = makeAddr("manager");
        address alice = makeAddr("alice");
        AmpleEarn vault = new AmpleEarn(tok, owner);
        AmpleEarnRouter router = new AmpleEarnRouter();

        vm.startPrank(owner);
        vault.setPayoutManager(address(router), true); // the deployment that exposed the bug
        vault.setPayoutManager(manager, true);
        vm.stopPrank();
        tok.mint(address(vault), 100e6);

        // A payout manager sets a root through the router.
        SetMerkleRootsParams[] memory params = new SetMerkleRootsParams[](1);
        params[0] = _params(address(vault), keccak256(abi.encode(alice, uint256(40e6))));
        vm.prank(manager);
        uint256[] memory ids = router.batchSetMerkleRootsStrict(params);
        assertEq(ids[0], 0, "payout 0 created");

        // The designated recipient claims it.
        vault.claimDesignated(ids[0], alice, 40e6, bytes32(0));
        assertEq(tok.balanceOf(alice), 40e6, "alice paid");
        assertEq(tok.balanceOf(address(vault)), 60e6, "vault keeps the rest");

        // The vault owner can use the router too.
        params[0] = _params(address(vault), bytes32(uint256(7)));
        vm.prank(owner);
        ids = router.batchSetMerkleRootsStrict(params);
        assertEq(ids[0], 1, "payout 1 created by owner");
        assertEq(vault.designatedRecipientsRoot(1), bytes32(uint256(7)), "owner root stored");

        // Anyone else is refused, even though the router itself is a payout manager.
        vm.prank(alice);
        vm.expectRevert(AmpleErrorsLib.NotPayoutManagerRole.selector);
        router.batchSetMerkleRootsStrict(params);
        assertEq(vault.nextPayoutId(), 2, "no extra payout");
    }

    function _params(address vault, bytes32 root) internal pure returns (SetMerkleRootsParams memory) {
        return SetMerkleRootsParams({
            vault: vault,
            participantsRoot: bytes32(uint256(1)),
            designatedRecipientsRoot: root,
            designatedRecipientsCount: 1,
            totalTickets: 1,
            vrfProofDetails: VRFProofDetails({
                proof: bytes32(0), seed: bytes32(0), publicKey: bytes32(0), vrfHash: bytes32(0)
            })
        });
    }
}
