// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";

// Patch verification for the ATOHook (June 2026) guard-slot / rewards[] collision.
//
// The fix (patch/fix.diff): the vendored Solady ReentrancyGuard stores its lock at upstream
// Solady's 9-byte slot 0x929eee149b4bd21268 instead of 0x0221…928d, which is exactly
// keccak256(abi.encode(attackContract, 17)) = rewards[attackContract]. The patched runtime in
// patch/runtime/<address>.hex is the patched source compiled with the on-chain contract's exact
// compiler settings, immutables carried over; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-06-ATOHook_exp --match-path test/ATOHook_patch.sol -vv

interface IATOHookP {
    function rewards(address) external view returns (uint256);
    function earned(address) external view returns (uint256);
    function getReward() external returns (uint256);
    function addWeight(address user, uint256 basis) external;
    function lpManager() external view returns (address);
    function totalWeight() external view returns (uint256);
    function rewardRate() external view returns (uint256);
    function periodFinish() external view returns (uint256);
    function buffered() external view returns (uint256);
}

IATOHookP constant HOOK = IATOHookP(0xA10De71ddB4E0d51938ef6e0118822e157a62888);

/// A reward earner whose ETH callback tries to claim again (re-entry).
contract ReentrantClaimer {
    function claim() external returns (uint256) {
        return HOOK.getReward();
    }

    receive() external payable {
        HOOK.getReward(); // must hit the guard and revert
    }
}

contract ATOHookPatchTest is Test {
    address constant ATTACKER = 0x2D2AaFC193C24E59Bd16139056Ac9b4df4D37Ad0;
    address constant ATTACK_CONTRACT = 0x2441E480F62bf609A08dA09143e4BAf8a817D757;
    bytes4 constant SEL_ATTACK = 0x186091bf; // attack(address hook, uint256 n)
    bytes4 constant SEL_WITHDRAW = 0xf5c559d1; // withdraw()

    bytes32 constant OLD_GUARD_SLOT = 0x02215292eb9609279094554c6e223f800950648ddfa3da30329838d6c170928d;
    bytes32 constant NEW_GUARD_SLOT = bytes32(uint256(0x929eee149b4bd21268));
    uint256 constant SENTINEL = 0xffffffffffffff;
    uint256 constant ORIGINAL_CODESIZE = 15749; // left in the old guard slot by earlier unlocks

    string constant PATCHED_RUNTIME = "patch/runtime/0xa10de71ddb4e0d51938ef6e0118822e157a62888.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 25_244_685);
        vm.label(address(HOOK), "ATOHook");
        vm.label(ATTACK_CONTRACT, "AttackContract");
    }

    function _applyPatch() internal {
        vm.etch(address(HOOK), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The historical attack: attack(hook, 200) loops getReward() 200x, withdraw() sends the ETH home.
    function _attack() internal returns (uint256 profit, uint256 hookLost) {
        uint256 hookBefore = address(HOOK).balance;
        uint256 attackerBefore = ATTACKER.balance;
        vm.startPrank(ATTACKER, ATTACKER);
        (bool ok, bytes memory ret) = ATTACK_CONTRACT.call(abi.encodeWithSelector(SEL_ATTACK, address(HOOK), 200));
        require(ok, string(ret));
        (ok, ret) = ATTACK_CONTRACT.call(abi.encodeWithSelector(SEL_WITHDRAW));
        require(ok, string(ret));
        vm.stopPrank();
        profit = ATTACKER.balance - attackerBefore;
        hookLost = hookBefore - address(HOOK).balance;
    }

    /// Control: on the original code each claim pays the 0xffffffffffffff sentinel.
    function test_vulnerable_exploitDrainsHook() public {
        assertEq(keccak256(abi.encode(ATTACK_CONTRACT, uint256(17))), OLD_GUARD_SLOT, "collision");
        (uint256 profit, uint256 hookLost) = _attack();
        emit log_named_decimal_uint("vulnerable: attacker profit (ETH)", profit, 18);
        emit log_named_decimal_uint("vulnerable: ATOHook lost (ETH)", hookLost, 18);
        assertEq(profit, 200 * SENTINEL, "200 sentinels paid");
        assertEq(hookLost, 200 * SENTINEL);
    }

    /// Same attack on the patched hook: the guard no longer writes into rewards[attackContract].
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 hookBefore = address(HOOK).balance;
        // The only value in rewards[attackContract] is the stale codesize the old guard left behind.
        assertEq(HOOK.rewards(ATTACK_CONTRACT), ORIGINAL_CODESIZE, "stale word");

        (uint256 profit, uint256 hookLost) = _attack();
        emit log_named_decimal_uint("patched: ATOHook balance before (ETH)", hookBefore, 18);
        emit log_named_uint("patched: attacker profit (wei)", profit);
        emit log_named_uint("patched: ATOHook lost (wei)", hookLost);

        // At most the stale 15749 wei is paid, once; not 200 x 0.072 ETH.
        assertLe(profit, ORIGINAL_CODESIZE, "attacker must not profit");
        assertLe(hookLost, ORIGINAL_CODESIZE, "hook must not be drained");
        assertGe(address(HOOK).balance, hookBefore - ORIGINAL_CODESIZE);
        // rewards[attackContract] is zero after the claim and the guard never wrote into it again.
        assertEq(HOOK.rewards(ATTACK_CONTRACT), 0, "rewards[attack] cleared");
        assertEq(uint256(vm.load(address(HOOK), OLD_GUARD_SLOT)), 0, "old slot untouched by the guard");
        // The lock lives in Solady's slot and is unlocked (codesize of the patched runtime) on exit.
        assertEq(uint256(vm.load(address(HOOK), NEW_GUARD_SLOT)), address(HOOK).code.length, "guard unlocked");
    }

    /// Give `user` reward weight the way the LP manager does for an LP position. (The offline fork
    /// snapshot has no ATO token code, so tier-1 `stake()` cannot run here; `addWeight` is the
    /// tier-2/3 path into the same `_updateReward` / `getReward` accounting.)
    function _addWeight(address user, uint256 basis) internal {
        vm.prank(HOOK.lpManager());
        HOOK.addWeight(user, basis);
    }

    /// The fork-block stream has finished (rewardRate == 0). A donation to `receive()` starts a new
    /// 7-day stream, exactly as fee accrual or any donor would.
    function _fundStream(uint256 amount) internal {
        address donor = makeAddr("donor");
        vm.deal(donor, amount);
        vm.prank(donor);
        (bool ok,) = address(HOOK).call{value: amount}("");
        require(ok, "donation");
    }

    /// The reward stream still works: an honest earner accrues ETH and claims exactly what it earned.
    function test_patched_earnerAccruesAndClaims() public {
        _applyPatch();
        address alice = makeAddr("alice");
        emit log_named_uint("totalWeight", HOOK.totalWeight());
        emit log_named_uint("rewardRate (wei/s)", HOOK.rewardRate());
        emit log_named_uint("buffered", HOOK.buffered());

        _addWeight(alice, 1_000 ether);
        _fundStream(7 ether); // 1 ETH/day to all weight
        emit log_named_uint("rewardRate after donation (wei/s)", HOOK.rewardRate());
        vm.warp(block.timestamp + 1 days);
        vm.roll(block.number + 7200);
        uint256 owed = HOOK.earned(alice);
        emit log_named_decimal_uint("alice earned after 1 day (ETH)", owed, 18);
        assertGt(owed, 0, "earner accrues rewards");

        uint256 before = alice.balance;
        vm.prank(alice);
        uint256 paid = HOOK.getReward();
        assertEq(paid, owed, "claims what it earned");
        assertEq(alice.balance - before, owed, "ETH received");
        assertEq(HOOK.rewards(alice), 0);

        // Claiming again right away pays nothing: no guard value leaks into anyone's balance.
        vm.prank(alice);
        assertEq(HOOK.getReward(), 0, "second claim pays nothing");
    }

    /// The guard still guards: a claim that re-enters getReward() from its ETH callback reverts.
    function test_patched_reentrantClaimReverts() public {
        _applyPatch();
        ReentrantClaimer claimer = new ReentrantClaimer();
        _addWeight(address(claimer), 1_000 ether);
        _fundStream(7 ether);
        vm.warp(block.timestamp + 1 days);
        assertGt(HOOK.earned(address(claimer)), 0);

        // Inner getReward() hits Reentrancy(); the outer call then fails with TransferFailed().
        vm.expectRevert(bytes4(keccak256("TransferFailed()")));
        claimer.claim();
    }
}
