// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Aggregator.execute() builds the
// leaf from abi.encode(hook, args), the leaf schema Superform shipped in v2-periphery PR #10
// (_createLeaf(hookAddress, hookArgs)). Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import {
    Aggregator,
    Asset,
    Exploit
} from "../patch/src/test/63080-lack-of-hookaddress-in-merkle-tree-schema-in-supervaultaggre.sol";

// Patch verification for finding 63080 (SuperVaultAggregator merkle leaf omits the hook address).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63080-lack-of-hookaddress-in-merkle-tree-schema-in-supervaultaggre_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding63080PatchTest is Test {
    address internal constant HOOK_A = address(0xA11CE);
    address internal constant HOOK_B = address(0xB0B);
    uint256 internal constant N = 100 ether;

    /// Superform's fixed leaf: keccak256(bytes.concat(keccak256(abi.encode(hookAddress, hookArgs)))).
    function _superformLeaf(address hook, bytes memory hookArgs) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(hook, hookArgs))));
    }

    /// Same attack, patched Aggregator: the root built from the arguments alone no longer matches
    /// the leaf execute() computes for hook B, so the proof check reverts and nothing moves.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset asset = e.asset();
        Aggregator agg = e.agg();

        vm.expectRevert(bytes("proof"));
        e.run();

        assertEq(e.taken(), 0, "attacker took nothing");
        assertEq(asset.balanceOf(address(e)), 0, "attacker holds no ASSET");
        assertEq(agg.moved(), 0, "nothing recorded as moved");
        assertEq(agg.root(), bytes32(0), "root write rolled back with the attack");
    }

    /// The exact cross-hook replay from the finding, with the root built the patched way: a
    /// one-leaf tree authorizing hook A for 100 ASSET. Hook B presents the same arguments and the
    /// same empty proof and is rejected; the 100 ASSET stays in the aggregator.
    function test_patched_hookAProofRejectedForHookB() public {
        Asset asset = new Asset();
        Aggregator agg = new Aggregator(asset);
        asset.mint(address(agg), N);
        agg.setRoot(agg.leafFor(abi.encode(HOOK_A, abi.encode(N))));
        bytes32[] memory proof = new bytes32[](0);

        vm.expectRevert(bytes("proof"));
        agg.execute(HOOK_B, N, proof);

        assertEq(asset.balanceOf(address(this)), 0, "hook B caller got nothing");
        assertEq(asset.balanceOf(address(agg)), N, "aggregator keeps 100 ASSET");
        assertEq(agg.moved(), 0, "nothing recorded as moved");
    }

    /// The authorized hook still works: with a two-leaf tree (hook A for 100, hook B for 40) each
    /// hook executes with its own proof, and the leaf equals Superform's fixed leaf schema.
    function test_patched_authorizedHooksStillExecute() public {
        Asset asset = new Asset();
        Aggregator agg = new Aggregator(asset);
        asset.mint(address(agg), 140 ether);

        bytes32 leafA = agg.leafFor(abi.encode(HOOK_A, abi.encode(N)));
        bytes32 leafB = agg.leafFor(abi.encode(HOOK_B, abi.encode(uint256(40 ether))));
        assertEq(leafA, _superformLeaf(HOOK_A, abi.encode(N)), "leaf matches Superform's fixed schema");
        assertTrue(leafA != leafB, "different hooks, different leaves");
        bytes32 root = leafA < leafB
            ? keccak256(abi.encodePacked(leafA, leafB))
            : keccak256(abi.encodePacked(leafB, leafA));
        agg.setRoot(root);

        bytes32[] memory proofA = new bytes32[](1);
        proofA[0] = leafB;
        agg.execute(HOOK_A, N, proofA);
        assertEq(agg.moved(), N, "hook A moved 100");
        assertEq(asset.balanceOf(address(this)), N, "caller received 100 ASSET");

        bytes32[] memory proofB = new bytes32[](1);
        proofB[0] = leafA;
        agg.execute(HOOK_B, 40 ether, proofB);
        assertEq(agg.moved(), 40 ether, "hook B moved 40");
        assertEq(asset.balanceOf(address(this)), 140 ether, "caller received 140 ASSET in total");
        assertEq(asset.balanceOf(address(agg)), 0, "aggregator paid out exactly the authorized amounts");

        // Hook A's proof does not authorize hook B for hook A's amount.
        asset.mint(address(agg), N);
        vm.expectRevert(bytes("proof"));
        agg.execute(HOOK_B, N, proofA);
        assertEq(asset.balanceOf(address(agg)), N, "the replay moved nothing");
    }
}
