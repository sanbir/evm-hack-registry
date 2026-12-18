// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

// The PoC's own attack contracts (AventaRewardClaimBatch / AventaRewardClaimHelper) and
// constants, reused unchanged.
import "./AventaRewardClaim_exp.sol";

// Patch verification for the AventaRewardClaim reward drain (Ethereum, April 2025).
//
// The fix (patch/fix.diff): getClaimableAmount() sizes the reward from
// getEligibleBalance(user) = min(IntelliQuant.balanceOf(user), snapshotBalance[user]), where
// snapshotBalance is a new mapping (appended after all existing state) that the owner fills
// from a snapshot of the entitled holders. IntelliQuant bought after the snapshot earns nothing.
// The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/contracts/IntelliQuantRewardClaim.sol) compiled with the on-chain contract's exact
// compiler settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the
// same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2025-04-AventaRewardClaim_exp --match-path test/AventaRewardClaim_patch.sol -vv

interface IAventaRewardClaimPatched {
    function Owner() external view returns (address);
    function ROI_PERCENTAGE(uint256 planId) external view returns (uint256);
    function getClaimableAmount(address user) external view returns (uint256);
    function claim(address user) external;
    function c_blacklist(address user) external view returns (bool);
    // added by the patch
    function snapshotBalance(address user) external view returns (uint256);
    function setSnapshotBalances(address[] calldata holders, uint256[] calldata balances) external;
    function getEligibleBalance(address user) external view returns (uint256);
}

contract AventaRewardClaimPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x33b860fc7787e9e4813181b227eaffa0cada4c73.hex";
    // The fork state already holds code at this test contract's first CREATE address (the
    // original PoC's batch, recorded into anvil_state.json), so the batch is deployed with CREATE2.
    bytes32 constant SALT = keccak256("AventaRewardClaim_patch");

    IAventaRewardClaimPatched constant rewardClaim = IAventaRewardClaimPatched(AVENTA_REWARD_CLAIM);
    IERC20 constant aventa = IERC20(AVENTA_TOKEN);
    IERC20 constant intelliQuant = IERC20(INTELLIQUANT_TOKEN);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 22_358_982);
        vm.label(AVENTA_REWARD_CLAIM, "AventaRewardClaim");
        vm.label(AVENTA_TOKEN, "AVENTA");
        vm.label(INTELLIQUANT_TOKEN, "IntelliQuant");
        vm.label(VICTIM_OWNER, "Aventa owner");
        vm.label(ATTACKER, "Attacker");
    }

    function _applyPatch() internal {
        vm.etch(AVENTA_REWARD_CLAIM, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _record(address holder, uint256 balance) internal {
        address[] memory holders = new address[](1);
        uint256[] memory balances = new uint256[](1);
        holders[0] = holder;
        balances[0] = balance;
        vm.prank(rewardClaim.Owner());
        rewardClaim.setSnapshotBalances(holders, balances);
    }

    /// Control: on the original code the 12-helper batch drains the owner's AVENTA allowance.
    function test_vulnerable_exploitDrainsOwnerAllowance() public {
        uint256 ownerAventaBefore = aventa.balanceOf(VICTIM_OWNER);
        uint256 attackerBefore = ATTACKER.balance;

        new AventaRewardClaimBatch{salt: SALT}().attack();

        uint256 drained = ownerAventaBefore - aventa.balanceOf(VICTIM_OWNER);
        uint256 profit = ATTACKER.balance - attackerBefore;
        emit log_named_decimal_uint("vulnerable: owner AVENTA drained", drained, 18);
        emit log_named_decimal_uint("vulnerable: attacker ETH profit", profit, 18);
        assertGt(drained, 16_000_000 ether, "owner loses ~16M AVENTA");
        assertGt(profit, 3 ether, "attacker profits");
    }

    /// The patched contract: the same batch reverts on the first helper's claim; nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        assertEq(rewardClaim.Owner(), VICTIM_OWNER, "owner at the fork block");
        uint256 ownerAventaBefore = aventa.balanceOf(VICTIM_OWNER);
        uint256 allowanceBefore = aventa.allowance(VICTIM_OWNER, AVENTA_REWARD_CLAIM);
        uint256 attackerBefore = ATTACKER.balance;

        AventaRewardClaimBatch batch = new AventaRewardClaimBatch{salt: SALT}();
        vm.expectRevert(bytes("No available"));
        batch.attack();

        emit log_named_decimal_uint("patched: owner AVENTA kept", aventa.balanceOf(VICTIM_OWNER), 18);
        emit log_named_decimal_uint("patched: attacker ETH profit", ATTACKER.balance - attackerBefore, 18);
        assertEq(aventa.balanceOf(VICTIM_OWNER), ownerAventaBefore, "owner keeps its AVENTA");
        assertEq(aventa.allowance(VICTIM_OWNER, AVENTA_REWARD_CLAIM), allowanceBefore, "allowance untouched");
        assertEq(ATTACKER.balance, attackerBefore, "attacker gains nothing");
    }

    /// The patched contract still pays a snapshotted holder: 25% bonus plus accrual, capped at
    /// ROI% of the holding (fully vested at the fork block), out of the owner's allowance.
    function test_patched_snapshottedHolderClaims() public {
        _applyPatch();
        address alice = makeAddr("alice");
        uint256 holding = 1_000_000 ether;
        deal(INTELLIQUANT_TOKEN, alice, holding);
        _record(alice, holding);
        assertEq(rewardClaim.snapshotBalance(alice), holding);
        assertEq(rewardClaim.getEligibleBalance(alice), holding);

        uint256 expected = (holding * rewardClaim.ROI_PERCENTAGE(1)) / 100;
        assertEq(rewardClaim.getClaimableAmount(alice), expected, "full ROI on the snapshotted holding");

        uint256 ownerBefore = aventa.balanceOf(VICTIM_OWNER);
        uint256 aliceBefore = aventa.balanceOf(alice);
        vm.prank(alice);
        rewardClaim.claim(alice);
        emit log_named_decimal_uint("patched: alice claimed AVENTA", aventa.balanceOf(alice) - aliceBefore, 18);
        assertEq(ownerBefore - aventa.balanceOf(VICTIM_OWNER), expected, "paid from the owner");
        assertEq(aventa.balanceOf(alice) - aliceBefore, expected, "alice receives her reward");
        assertFalse(rewardClaim.c_blacklist(alice), "kept holding: not blacklisted");
        assertEq(rewardClaim.getClaimableAmount(alice), 0, "nothing left to claim");
    }

    /// IntelliQuant bought after the snapshot does not count: a top-up is capped at the
    /// snapshot, and a holder with no snapshot entry cannot claim at all.
    function test_patched_balanceAboveSnapshotDoesNotCount() public {
        _applyPatch();
        address bob = makeAddr("bob");
        address carol = makeAddr("carol");
        uint256 snap = 1_000_000 ether;
        deal(INTELLIQUANT_TOKEN, bob, 3 * snap); // bob tripled his holding after the snapshot
        deal(INTELLIQUANT_TOKEN, carol, snap); // carol bought in after the snapshot
        _record(bob, snap);

        assertEq(rewardClaim.getEligibleBalance(bob), snap, "capped at the snapshot");
        assertEq(rewardClaim.getClaimableAmount(bob), (snap * rewardClaim.ROI_PERCENTAGE(1)) / 100);
        assertEq(rewardClaim.getClaimableAmount(carol), 0, "no snapshot, no reward");

        vm.prank(carol);
        vm.expectRevert(bytes("No available"));
        rewardClaim.claim(carol);

        // Only the owner records the snapshot.
        address[] memory holders = new address[](1);
        uint256[] memory balances = new uint256[](1);
        holders[0] = carol;
        balances[0] = snap;
        vm.prank(carol);
        vm.expectRevert(bytes("Caller is not the owner"));
        rewardClaim.setSnapshotBalances(holders, balances);
    }
}
