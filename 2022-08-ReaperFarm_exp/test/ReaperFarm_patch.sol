// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch verification for the Reaper Farm rfUSDC drain (Fantom, Aug 2022).
//
// The fix (patch/fix.diff): ReaperVaultV2.withdraw() and redeem() spend the caller's
// share allowance when the caller is not `owner`, before any share is burned:
//
//     if (msg.sender != owner) _spendAllowance(owner, msg.sender, shares);
//
// The patched runtime patch/runtime/<vault>.hex is patch/src/ReaperVaultV2.sol compiled
// by patch/build-runtime.py with the settings that reproduce the deployed code (solc
// 0.8.11, optimizer 200 runs), with the deployed `asset` immutable (USDC) carried over.
// The script first checks that the unpatched verified source (patch/verified/) compiles
// to the on-chain runtime.
//
// Run: _shared/run_poc.sh 2022-08-ReaperFarm_exp --match-path test/ReaperFarm_patch.sol -vv

interface IReaperVault {
    function balanceOf(address owner) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function allowance(address owner, address spender) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
    function previewRedeem(uint256 shares) external view returns (uint256);
    function redeem(uint256 shares, address receiver, address owner) external returns (uint256 assets);
    function withdraw(uint256 assets, address receiver, address owner) external returns (uint256 shares);
}

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
}

IReaperVault constant VAULT = IReaperVault(0xcdA5deA176F2dF95082f4daDb96255Bdb2bc7C7D);
IERC20Min constant USDC = IERC20Min(0x04068DA6C83AFCFA0e13ba15A6696662335D5B75);
address constant VICTIM = 0x59cb9F088806E511157A6c92B293E5574531022A;

/// The attack from test/ReaperFarm_exp.sol (Attacker.testExploit), moved into its own
/// contract so it can run against both versions.
contract ReaperFarmAttacker {
    function run() external {
        uint256 victim_bal = VAULT.balanceOf(VICTIM);
        VAULT.redeem(victim_bal, address(this), VICTIM);
    }
}

contract ReaperFarmPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xcda5dea176f2df95082f4dadb96255bdb2bc7c7d.hex";
    uint256 constant VICTIM_SHARES = 12_461_358_730; // 12,461.358730 rfUSDC
    uint256 constant VICTIM_ASSETS = 12_505_610_392; // 12,505.610392 USDC

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8552", 44_045_899);
        vm.label(address(VAULT), "ReaperVaultV2 (rfUSDC)");
        vm.label(address(USDC), "USDC");
        vm.label(VICTIM, "victim");
    }

    function _applyPatch() internal {
        vm.etch(address(VAULT), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original vault anyone redeems the victim's shares to themselves.
    function test_vulnerable_thirdPartyRedeemDrainsVictim() public {
        assertEq(VAULT.balanceOf(VICTIM), VICTIM_SHARES);
        ReaperFarmAttacker attacker = new ReaperFarmAttacker();
        assertEq(VAULT.allowance(VICTIM, address(attacker)), 0, "victim never approved the attacker");

        attacker.run();

        emit log_named_decimal_uint("vulnerable: victim rfUSDC", VAULT.balanceOf(VICTIM), 6);
        emit log_named_decimal_uint("vulnerable: attacker USDC", USDC.balanceOf(address(attacker)), 6);
        assertEq(VAULT.balanceOf(VICTIM), 0, "victim's shares burned");
        assertEq(USDC.balanceOf(address(attacker)), VICTIM_ASSETS, "attacker got the victim's USDC");
    }

    /// Patched: the same attack reverts at the allowance check; the victim keeps every share.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 supplyBefore = VAULT.totalSupply();
        ReaperFarmAttacker attacker = new ReaperFarmAttacker();

        vm.expectRevert(bytes("ERC20: insufficient allowance"));
        attacker.run();

        // The withdraw() path is closed the same way.
        vm.prank(address(attacker));
        vm.expectRevert(bytes("ERC20: insufficient allowance"));
        VAULT.withdraw(1_000e6, address(attacker), VICTIM);

        emit log_named_decimal_uint("patched: victim rfUSDC", VAULT.balanceOf(VICTIM), 6);
        emit log_named_decimal_uint("patched: attacker USDC", USDC.balanceOf(address(attacker)), 6);
        assertEq(VAULT.balanceOf(VICTIM), VICTIM_SHARES, "victim keeps its shares");
        assertEq(VAULT.totalSupply(), supplyBefore, "nothing burned");
        assertEq(USDC.balanceOf(address(attacker)), 0, "attacker gets nothing");
    }

    /// Patched: the owner still redeems its own shares, no approval needed.
    function test_patched_ownerRedeemStillWorks() public {
        _applyPatch();
        uint256 before = USDC.balanceOf(VICTIM);

        vm.prank(VICTIM);
        uint256 assets = VAULT.redeem(VICTIM_SHARES, VICTIM, VICTIM);

        emit log_named_decimal_uint("patched: owner redeemed USDC", assets, 6);
        assertEq(assets, VICTIM_ASSETS);
        assertEq(USDC.balanceOf(VICTIM) - before, VICTIM_ASSETS, "owner gets its USDC");
        assertEq(VAULT.balanceOf(VICTIM), 0);
    }

    /// Patched: an approved operator (router, zap) can still redeem / withdraw on the
    /// owner's behalf, and spends exactly the shares it burns from the allowance.
    function test_patched_approvedOperatorCanRedeem() public {
        _applyPatch();
        address operator = makeAddr("operator");
        address receiver = makeAddr("receiver");
        uint256 half = VICTIM_SHARES / 2;

        vm.prank(VICTIM);
        VAULT.approve(operator, half);

        // more than approved: reverts
        vm.prank(operator);
        vm.expectRevert(bytes("ERC20: insufficient allowance"));
        VAULT.redeem(half + 1, receiver, VICTIM);

        uint256 expected = VAULT.previewRedeem(half);
        vm.prank(operator);
        uint256 assets = VAULT.redeem(half, receiver, VICTIM);

        emit log_named_decimal_uint("patched: operator redeemed USDC", assets, 6);
        // the strategy's money-market redemption can return a few wei less than previewed
        assertApproxEqAbs(assets, expected, 10);
        assertEq(USDC.balanceOf(receiver), assets, "receiver paid");
        assertEq(VAULT.balanceOf(VICTIM), VICTIM_SHARES - half, "only the approved shares burned");
        assertEq(VAULT.allowance(VICTIM, operator), 0, "allowance spent");

        // withdraw() spends allowance too
        vm.prank(VICTIM);
        VAULT.approve(operator, type(uint256).max);
        vm.prank(operator);
        uint256 shares = VAULT.withdraw(1_000e6, receiver, VICTIM);
        assertGt(shares, 0);
        assertApproxEqAbs(USDC.balanceOf(receiver), assets + 1_000e6, 10, "withdraw pays the requested assets");
        assertEq(VAULT.balanceOf(VICTIM), VICTIM_SHARES - half - shares);
    }
}
