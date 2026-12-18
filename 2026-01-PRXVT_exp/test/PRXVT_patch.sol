// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import "forge-std/interfaces/IERC20.sol";
import {Attack1} from "./PRXVT_exp.sol";

// Patch verification for the PRXVT staking (Jan 2026) reward drain.
//
// The fix (patch/fix.diff): PRXVTStaking overrides OpenZeppelin's _update() so a transfer
// between two accounts first runs the updateReward bookkeeping for the sender and the
// receiver. A fresh receiver gets userRewardPerTokenPaid = rewardPerToken() before the
// shares arrive, so earned() no longer counts them as staked since rewardPerToken == 0.
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain contract's exact compiler settings, immutables carried over;
// it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-01-PRXVT_exp --match-path test/PRXVT_patch.sol -vv

interface IPRXVTStaking {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function stake(uint256 amount) external;
    function withdraw(uint256 amount) external;
    function claimReward() external;
    function earned(address account) external view returns (uint256);
    function totalStaked() external view returns (uint256);
    function userRewardPerTokenPaid(address) external view returns (uint256);
    function rewardPerToken() external view returns (uint256);
    function burnFeePercent() external view returns (uint256);
    function owner() external view returns (address);
    function applyBoost(address user, uint256 multiplier, string calldata reason) external;
}

interface IUniversalRouter {
    function execute(bytes calldata commands, bytes[] calldata inputs) external payable;
}

contract PrxvtPatchTest is Test {
    IERC20 constant PRXVT = IERC20(0xC2FF2E5aa9023b1bb688178a4a547212f4614bc0);
    IPRXVTStaking constant STAKING = IPRXVTStaking(0xDAc30a5e2612206E2756836Ed6764EC5817e6Fff);
    address constant VIRTUAL = 0x0b3e328455c4059EEb9e3f84b5543F74E24e7E1b;
    address constant UNIVERSAL_ROUTER = 0x3fC91A3afd70395Cd496C647d5a6CC9D4B2b7FAD;
    address constant WETH = 0x4200000000000000000000000000000000000006;
    string constant PATCHED_RUNTIME = "patch/runtime/0xdac30a5e2612206e2756836ed6764ec5817e6fff.hex";

    uint256 constant STAKE = 400_000e18;
    // Same gas budget as the Playground's recorded attack() call (gasLimits.attack).
    uint256 constant ATTACK_GAS = 80_000_000;

    address attacker = makeAddr("attacker");

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8548", 40_229_653 - 1);
        vm.label(address(STAKING), "PRXVTStaking");
        vm.label(address(PRXVT), "PRXVT");
        vm.deal(attacker, 2 ether);
    }

    function _applyPatch() internal {
        vm.etch(address(STAKING), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The PoC's purchase: 1 ETH -> VIRTUAL (V3) -> PRXVT (V2) through the Universal Router.
    function _buyPrxvt(address recipient) internal {
        bytes memory commands = abi.encodePacked(bytes1(0x0b), bytes1(0x00), bytes1(0x08));
        bytes[] memory inputs = new bytes[](3);
        inputs[0] = abi.encode(address(2), 1 ether);
        inputs[1] = abi.encode(address(2), 1 ether, uint256(0), abi.encodePacked(WETH, uint24(500), VIRTUAL), false);
        address[] memory v2Path = new address[](2);
        v2Path[0] = VIRTUAL;
        v2Path[1] = address(PRXVT);
        inputs[2] = abi.encode(recipient, uint256(4599008521118671692028), 0, v2Path, false);
        IUniversalRouter(UNIVERSAL_ROUTER).execute{value: 1 ether}(commands, inputs);
    }

    /// The PoC's attack, unchanged: buy, stake 400k once (setup), then attack() + withdraw().
    function _attack() internal returns (uint256 gained, uint256 reserveBefore, uint256 reserveAfter) {
        vm.startPrank(attacker);
        _buyPrxvt(attacker);
        Attack1 att1 = new Attack1(attacker, address(PRXVT), address(STAKING));
        PRXVT.approve(address(att1), type(uint256).max);
        att1.prepare(STAKE);

        uint256 before = PRXVT.balanceOf(attacker);
        reserveBefore = PRXVT.balanceOf(address(STAKING)) - STAKING.totalStaked();
        att1.attack{gas: ATTACK_GAS}(600_000);
        att1.withdraw();
        vm.stopPrank();

        gained = PRXVT.balanceOf(attacker) - before;
        reserveAfter = PRXVT.balanceOf(address(STAKING)) - STAKING.totalStaked();
        assertEq(STAKING.balanceOf(attacker), STAKE, "stPRXVT principal returned to the attacker");
    }

    /// Control: the unpatched contract pays every fresh helper the full rewardPerToken.
    function test_vulnerable_freshHelpersDrainRewardReserve() public {
        (uint256 gained, uint256 reserveBefore, uint256 reserveAfter) = _attack();
        emit log_named_decimal_uint("vulnerable: attacker PRXVT gained", gained, 18);
        emit log_named_decimal_uint("vulnerable: reward reserve before", reserveBefore, 18);
        emit log_named_decimal_uint("vulnerable: reward reserve after", reserveAfter, 18);
        assertGt(gained, 100_000e18, "attacker drains the reward reserve");
        assertLt(reserveAfter, reserveBefore, "reserve shrinks");
    }

    /// Patched: the same attack claims nothing and the reward reserve is untouched.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (uint256 gained, uint256 reserveBefore, uint256 reserveAfter) = _attack();
        emit log_named_decimal_uint("patched: attacker PRXVT gained", gained, 18);
        emit log_named_decimal_uint("patched: reward reserve before", reserveBefore, 18);
        emit log_named_decimal_uint("patched: reward reserve after", reserveAfter, 18);
        assertEq(gained, 0, "attacker gains no PRXVT");
        assertEq(reserveAfter, reserveBefore, "reward reserve untouched");
    }

    /// Patched: an honest transfer keeps the sender's accrued rewards with the sender. A boost is
    /// applied at read time, and the checkpoint stores the pre-boost base, so the transfer does not
    /// change a boosted sender's claimable amount. The receiver starts from zero and then earns
    /// from the moment it holds the shares.
    function test_patched_transferSettlesBothSides() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        vm.deal(alice, 2 ether);
        vm.prank(alice);
        _buyPrxvt(alice);

        vm.startPrank(alice);
        PRXVT.approve(address(STAKING), STAKE);
        STAKING.stake(STAKE);
        vm.stopPrank();

        vm.warp(block.timestamp + 1 days);
        uint256 aliceAccrued = STAKING.earned(alice);
        assertGt(aliceAccrued, 0, "alice accrued rewards over a day");

        vm.prank(STAKING.owner());
        STAKING.applyBoost(alice, 2e18, "test");
        uint256 aliceBoosted = STAKING.earned(alice);

        vm.prank(alice);
        STAKING.transfer(bob, STAKE / 2);
        assertEq(STAKING.earned(alice), aliceBoosted, "transfer leaves alice's boosted rewards unchanged");
        assertEq(STAKING.earned(bob), 0, "bob starts at zero");
        assertEq(STAKING.userRewardPerTokenPaid(bob), STAKING.rewardPerToken(), "bob checkpointed on receipt");

        // The 10% burn leaves 90% of the boosted amount that the transfer did not change.
        uint256 aliceBefore = PRXVT.balanceOf(alice);
        vm.prank(alice);
        STAKING.claimReward();
        uint256 alicePaid = PRXVT.balanceOf(alice) - aliceBefore;
        assertEq(
            alicePaid,
            aliceBoosted - (aliceBoosted * STAKING.burnFeePercent()) / 10_000,
            "claim pays 90% of the unchanged boosted amount"
        );

        vm.warp(block.timestamp + 1 days);
        uint256 aliceNew = STAKING.earned(alice);
        uint256 bobNew = STAKING.earned(bob);
        emit log_named_decimal_uint("patched: alice accrued before boost", aliceAccrued, 18);
        emit log_named_decimal_uint("patched: alice boosted before transfer", aliceBoosted, 18);
        emit log_named_decimal_uint("patched: alice claim paid", alicePaid, 18);
        emit log_named_decimal_uint("patched: alice earned in the next day", aliceNew, 18);
        emit log_named_decimal_uint("patched: bob earned in the next day", bobNew, 18);
        assertGt(bobNew, 0, "bob earns while he holds the shares");
        assertEq(aliceNew, bobNew * 2, "boosted half earns twice the unboosted half");

        // Claim and withdraw still work: bob gets 90% (10% burn fee), alice gets her principal.
        uint256 bobEarned = STAKING.earned(bob);
        uint256 bobBefore = PRXVT.balanceOf(bob);
        vm.prank(bob);
        STAKING.claimReward();
        assertEq(PRXVT.balanceOf(bob) - bobBefore, bobEarned - (bobEarned * STAKING.burnFeePercent()) / 10_000);

        uint256 alicePrincipalBefore = PRXVT.balanceOf(alice);
        vm.prank(alice);
        STAKING.withdraw(STAKE / 2);
        assertEq(PRXVT.balanceOf(alice) - alicePrincipalBefore, STAKE / 2, "alice withdraws her principal");
        assertEq(STAKING.balanceOf(alice), 0);
    }
}
