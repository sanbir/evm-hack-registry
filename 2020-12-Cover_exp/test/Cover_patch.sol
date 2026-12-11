// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.10;

import "forge-std/Test.sol";

// Patch verification for the Cover Protocol Blacksmith infinite mint (Dec 2020).
//
// The fix (patch/fix.diff): deposit() reloads `pool = pools[_lpToken]` right after
// updatePool(), so the miner's new rewardWriteoff is computed from the accumulator a
// later claim reads, not from the stale pre-update memory copy. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/...) compiled with the
// on-chain contract's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in
// "Patched" mode.
//
// Run: _shared/run_poc.sh 2020-12-Cover_exp --match-path test/Cover_patch.sol -vv

interface IBlacksmithP {
    function deposit(address _lpToken, uint256 _amount) external;
    function withdraw(address _lpToken, uint256 _amount) external;
    function claimRewards(address _lpToken) external;
    function viewMined(address _lpToken, address _miner) external view returns (uint256, uint256);
    function miners(address, address) external view returns (uint256 amount, uint256 rewardWriteoff, uint256 bonusWriteoff);
    function pools(address) external view returns (uint256 weight, uint256 accRewardsPerToken, uint256 lastUpdatedAt);
    function totalWeight() external view returns (uint256);
    function weeklyTotal() external view returns (uint256);
}

interface IERC20P {
    function balanceOf(address) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
}

contract CoverPatchTest is Test {
    IBlacksmithP constant BS = IBlacksmithP(0xE0B94a7BB45dD905c79bB1992C9879f40F1CAeD5);
    IERC20P constant BPT = IERC20P(0x59686E01Aa841f622a43688153062C2f24F8fDed);
    IERC20P constant COVER = IERC20P(0x5D8d9F5b96f4438195BE9b99eee6118Ed4304286);
    address constant ATTACKER = 0x00007569643bc1709561ec2E86F385Df3759e5DD;
    uint256 constant DEPOSIT = 15_255_552_810_089_260_015_361;
    string constant PATCHED_RUNTIME = "patch/runtime/0xe0b94a7bb45dd905c79bb1992c9879f40f1caed5.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 11_542_309);
        vm.label(address(BS), "Blacksmith");
        vm.label(address(BPT), "BPT");
        vm.label(address(COVER), "COVER");
    }

    function _applyPatch() internal {
        vm.etch(address(BS), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The PoC's attack: deposit 15,255.55 BPT, then claimRewards, as the attacker EOA.
    function _attack() internal returns (uint256 minted, uint256 supplyBefore) {
        supplyBefore = COVER.totalSupply();
        uint256 balBefore = COVER.balanceOf(ATTACKER);
        vm.prank(ATTACKER);
        BS.deposit(address(BPT), DEPOSIT);
        vm.prank(ATTACKER);
        BS.claimRewards(address(BPT));
        minted = COVER.balanceOf(ATTACKER) - balBefore;
    }

    /// Control: on the original Blacksmith the deposit/claim pair mints ~4.03e19 COVER.
    function test_vulnerable_infiniteMint() public {
        (uint256 minted, uint256 supplyBefore) = _attack();
        emit log_named_decimal_uint("vulnerable: COVER supply before", supplyBefore, 18);
        emit log_named_decimal_uint("vulnerable: COVER minted to attacker", minted, 18);
        assertGt(minted, supplyBefore * 1e14, "vulnerable Blacksmith should mint > 1e14x the supply");
    }

    /// Patched: the same attack only collects the honest pool emission its existing 1-wei
    /// stake earned since the last update; nothing is minted from the accumulator gap.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (uint256 stakeBefore,,) = BS.miners(address(BPT), ATTACKER);
        (uint256 honestPending,) = BS.viewMined(address(BPT), ATTACKER); // what the old stake has earned
        (uint256 minted, uint256 supplyBefore) = _attack();
        (uint256 stakeAfter, uint256 writeoff,) = BS.miners(address(BPT), ATTACKER);
        (, uint256 acc,) = BS.pools(address(BPT));

        emit log_named_uint("patched: attacker stake before (BPT wei)", stakeBefore);
        emit log_named_decimal_uint("patched: honest pending before attack", honestPending, 18);
        emit log_named_decimal_uint("patched: COVER minted to attacker", minted, 18);
        emit log_named_decimal_uint("patched: COVER supply before", supplyBefore, 18);
        emit log_named_decimal_uint("patched: COVER supply after", COVER.totalSupply(), 18);

        assertEq(minted, honestPending, "only the stake's honest pending reward is paid");
        assertLt(minted, 0.01 ether, "no gap mint");
        assertEq(COVER.totalSupply(), supplyBefore + minted, "supply grows by the honest reward only");
        assertEq(stakeAfter, stakeBefore + DEPOSIT);
        assertEq(writeoff, stakeAfter * acc / 1e12, "writeoff matches the fresh accumulator");
        (uint256 pendingAfter,) = BS.viewMined(address(BPT), ATTACKER);
        assertEq(pendingAfter, 0, "nothing left pending in the same block");
    }

    /// Patched: an honest new miner deposits, earns its share of the pool emission over a
    /// day, claims it, and withdraws its BPT.
    function test_patched_depositEarnsAndWithdraws() public {
        _applyPatch();
        address alice = makeAddr("alice");
        uint256 amount = 1_000 ether;
        vm.prank(ATTACKER);
        BPT.transfer(alice, amount);

        vm.startPrank(alice);
        BPT.approve(address(BS), type(uint256).max);
        BS.deposit(address(BPT), amount);
        vm.stopPrank();
        (uint256 justDeposited,) = BS.viewMined(address(BPT), alice);
        assertEq(justDeposited, 0, "a fresh deposit has nothing pending");
        assertEq(COVER.balanceOf(alice), 0);

        uint256 lpTotal = BPT.balanceOf(address(BS));
        (uint256 weight,,) = BS.pools(address(BPT));
        vm.warp(block.timestamp + 1 days);
        uint256 poolEmission = BS.weeklyTotal() * weight * 1 days / BS.totalWeight() / 7 days;
        uint256 aliceShare = poolEmission * amount / lpTotal;
        (uint256 pending,) = BS.viewMined(address(BPT), alice);

        vm.prank(alice);
        BS.claimRewards(address(BPT));
        uint256 got = COVER.balanceOf(alice);
        emit log_named_decimal_uint("patched: pool emission for 1 day", poolEmission, 18);
        emit log_named_decimal_uint("patched: alice claimed", got, 18);
        assertEq(got, pending, "claim pays what viewMined shows");
        assertGt(got, 0, "alice earns rewards");
        assertApproxEqRel(got, aliceShare, 1e10, "alice gets her pro-rata share of the emission (1e-12 acc precision)");

        vm.prank(alice);
        BS.withdraw(address(BPT), amount);
        assertEq(BPT.balanceOf(alice), amount, "alice gets her BPT back");
        assertEq(COVER.balanceOf(alice), got, "no extra COVER on withdraw in the same block");
    }
}
