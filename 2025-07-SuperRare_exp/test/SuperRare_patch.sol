// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {AttackContract, ERC1967Proxy, RARE_TOKEN, ATTACK_CONTRACT} from "./SuperRare_exp.sol";

// Patch verification for the SuperRare staking drain (July 2025).
//
// The fix (patch/fix.diff) is the guard SuperRare shipped in the post-incident
// implementation 0xfcaa7fbb6f6bf16aa546fe81261f590288fc21a1: updateMerkleRoot() reverts
// with NotAuthorized() when the caller is neither the owner nor the keeper
// (`!= && !=`), instead of the tautological `!= || !=` that passed for everyone.
// The patched runtime in patch/runtime/<address>.hex is the patched RareStakingV1
// source compiled with the on-chain contract's exact settings (immutables carried
// over); it is built by crypto-training's scripts/build-poc-patch.mjs and is the same
// code the EVM Playground runs in "Patched" mode. The staking proxy delegatecalls into
// that implementation address.
//
// Run: _shared/run_poc.sh 2025-07-SuperRare_exp --match-path test/SuperRare_patch.sol -vv

interface IRareStakingView {
    function updateMerkleRoot(bytes32 newRoot) external;
    function claim(uint256 amount, bytes32[] calldata proof) external;
    function currentClaimRoot() external view returns (bytes32);
    function currentRound() external view returns (uint256);
    function lastClaimedRound(address) external view returns (uint256);
    function owner() external view returns (address);
}

interface IRareToken {
    function balanceOf(address) external view returns (uint256);
}

contract SuperRarePatchTest is Test {
    IRareStakingView constant STAKING = IRareStakingView(ERC1967Proxy); // ERC1967 proxy
    address constant IMPL = 0xfFB512B9176D527C5D32189c3e310Ed4aB2Bb9eC; // RareStakingV1 implementation
    IRareToken constant RARE = IRareToken(RARE_TOKEN);
    address constant KEEPER = 0xc2F394a45e994bc81EfF678bDE9172e10f7c8ddc; // the second allowed root updater
    bytes32 constant FAKE_ROOT = 0x93f3c0d0d71a7c606fe87524887594a106b44c65d46fa72a42d80bd6259ade7e;
    string constant PATCHED_RUNTIME = "patch/runtime/0xffb512b9176d527c5d32189c3e310ed4ab2bb9ec.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 23016423 - 1);
        vm.label(address(STAKING), "SuperRare staking proxy");
        vm.label(IMPL, "RareStakingV1");
    }

    function _applyPatch() internal {
        vm.etch(IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The PoC's attack contract, etched at the historical attack-contract address so the
    /// forged root keccak256(attacker, amount) is the same one used on-chain. The throwaway
    /// copy is deployed with CREATE2: the fork state already has code at this test
    /// contract's first CREATE address (the original test hits CreateCollision there).
    function _attacker() internal returns (AttackContract ac) {
        AttackContract tmp = new AttackContract{salt: bytes32(uint256(0x5afe))}();
        vm.etch(ATTACK_CONTRACT, address(tmp).code);
        ac = AttackContract(ATTACK_CONTRACT);
    }

    /// Control: on the original code the forged single-leaf root plus an empty proof
    /// drains the staking proxy's entire RARE balance.
    function test_vulnerable_rootHijackDrainsStaking() public {
        AttackContract ac = _attacker();
        uint256 stakingBefore = RARE.balanceOf(address(STAKING));
        assertEq(keccak256(abi.encodePacked(address(ac), stakingBefore)), FAKE_ROOT, "forged root = single leaf");
        ac.attack(FAKE_ROOT, stakingBefore);
        emit log_named_decimal_uint("vulnerable: attacker RARE", RARE.balanceOf(address(ac)), 18);
        emit log_named_decimal_uint("vulnerable: staking RARE after", RARE.balanceOf(address(STAKING)), 18);
        assertEq(RARE.balanceOf(address(ac)), stakingBefore, "attacker takes the whole balance");
        assertEq(RARE.balanceOf(address(STAKING)), 0, "staking proxy drained");
        assertEq(STAKING.currentClaimRoot(), FAKE_ROOT, "root replaced by a stranger");
    }

    /// Patched: the same attack reverts with NotAuthorized(); root, round and RARE stay put.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        AttackContract ac = _attacker();
        uint256 stakingBefore = RARE.balanceOf(address(STAKING));
        bytes32 rootBefore = STAKING.currentClaimRoot();
        uint256 roundBefore = STAKING.currentRound();

        vm.expectRevert(abi.encodeWithSignature("NotAuthorized()"));
        ac.attack(FAKE_ROOT, stakingBefore);

        emit log_named_decimal_uint("patched: staking RARE before", stakingBefore, 18);
        emit log_named_decimal_uint("patched: staking RARE after", RARE.balanceOf(address(STAKING)), 18);
        emit log_named_decimal_uint("patched: attacker RARE", RARE.balanceOf(address(ac)), 18);
        assertEq(RARE.balanceOf(address(STAKING)), stakingBefore, "staking proxy keeps its RARE");
        assertEq(RARE.balanceOf(address(ac)), 0, "attacker gets nothing");
        assertEq(STAKING.currentClaimRoot(), rootBefore, "root unchanged");
        assertEq(STAKING.currentRound(), roundBefore, "round unchanged");
    }

    /// Patched: the owner and the keeper can still publish a root, and a real two-leaf
    /// reward tree pays each user exactly their entry once.
    function test_patched_ownerAndKeeperPublishRootAndUsersClaim() public {
        _applyPatch();
        address owner = STAKING.owner();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        address mallory = makeAddr("mallory");
        uint256 aliceAmt = 1_000 ether;
        uint256 bobAmt = 250 ether;
        bytes32 leafA = keccak256(abi.encodePacked(alice, aliceAmt));
        bytes32 leafB = keccak256(abi.encodePacked(bob, bobAmt));
        bytes32 root = leafA < leafB ? keccak256(abi.encode(leafA, leafB)) : keccak256(abi.encode(leafB, leafA));

        // A stranger is rejected.
        vm.prank(mallory);
        vm.expectRevert(abi.encodeWithSignature("NotAuthorized()"));
        STAKING.updateMerkleRoot(root);

        // The keeper and the owner are both accepted.
        uint256 round = STAKING.currentRound();
        vm.prank(KEEPER);
        STAKING.updateMerkleRoot(keccak256("keeper root"));
        assertEq(STAKING.currentRound(), round + 1, "keeper published a root");
        vm.prank(owner);
        STAKING.updateMerkleRoot(root);
        assertEq(STAKING.currentClaimRoot(), root, "owner published the reward root");
        assertEq(STAKING.currentRound(), round + 2);

        uint256 stakingBefore = RARE.balanceOf(address(STAKING));
        bytes32[] memory proofA = new bytes32[](1);
        proofA[0] = leafB;
        vm.prank(alice);
        STAKING.claim(aliceAmt, proofA);
        bytes32[] memory proofB = new bytes32[](1);
        proofB[0] = leafA;
        vm.prank(bob);
        STAKING.claim(bobAmt, proofB);
        assertEq(RARE.balanceOf(alice), aliceAmt, "alice paid her entry");
        assertEq(RARE.balanceOf(bob), bobAmt, "bob paid his entry");
        assertEq(RARE.balanceOf(address(STAKING)), stakingBefore - aliceAmt - bobAmt);

        // Each entry is paid once per round, and the empty-proof trick fails against a real tree.
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSignature("AlreadyClaimed()"));
        STAKING.claim(aliceAmt, proofA);
        vm.prank(mallory);
        vm.expectRevert(abi.encodeWithSignature("InvalidMerkleProof()"));
        STAKING.claim(stakingBefore, new bytes32[](0));
    }
}
