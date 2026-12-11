// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "./SummerFi_exp.sol";

// Patch verification for the Summer.fi FleetCommander A drain (July 2026).
//
// The fix (patch/fix.diff): SiloManagedVaultArk keeps its own count of the vgUSDC
// shares it received from its deposits (`_board`) and values only those in
// totalAssets() / _withdrawableTotalAssets() / _disembark(). vgUSDC transferred into
// the ark from outside is no longer part of the fleet's NAV. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/...) compiled with the
// on-chain contract's exact compiler settings, immutables carried over; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-07-SummerFi_exp --match-path test/SummerFi_patch.sol -vv

interface IArkView {
    function totalAssets() external view returns (uint256);
    function withdrawableTotalAssets() external view returns (uint256);
    function board(uint256 amount, bytes calldata boardData) external;
    function disembark(uint256 amount, bytes calldata disembarkData) external;
}

interface IERC4626View {
    function convertToAssets(uint256 shares) external view returns (uint256);
    function maxWithdraw(address owner) external view returns (uint256);
}

interface IFleetView {
    function totalAssets() external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function convertToAssets(uint256 shares) external view returns (uint256);
}

contract SummerFiPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x61d7063041d83c8ca3e42c39181dfd14b3bc76c2.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 25_471_347);
        vm.label(ATTACKER, "Attacker");
        vm.label(ATTACK_CONTRACT, "AttackContract");
        vm.label(FLEET_A, "FleetCommanderA");
        vm.label(FLEET_A_ARK, "SiloManagedVaultArk");
        vm.label(VGUSDC, "vgUSDC");
    }

    function _applyPatch() internal {
        vm.etch(FLEET_A_ARK, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The PoC's Exploiter (test/SummerFi_exp.sol), placed at the historical attack
    /// contract exactly as the PoC does, so it holds the vgUSDC it pre-positioned.
    function _placeExploiter() internal {
        Exploiter impl = new Exploiter();
        vm.etch(ATTACK_CONTRACT, address(impl).code);
    }

    function _runAttack() internal {
        vm.prank(ATTACKER);
        Exploiter(ATTACK_CONTRACT).run(ATTACKER);
    }

    /// Control: the unpatched ark lets the donation inflate FleetA's NAV and the attack pays.
    function test_vulnerable_exploitDrainsFleet() public {
        _placeExploiter();
        uint256 daiBefore = IERC20(DAI).balanceOf(ATTACKER);
        uint256 navBefore = IFleetView(FLEET_A).totalAssets();
        _runAttack();
        uint256 profit = IERC20(DAI).balanceOf(ATTACKER) - daiBefore;
        emit log_named_decimal_uint("vulnerable: attacker DAI profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: FleetA totalAssets before (USDC)", navBefore, 6);
        emit log_named_decimal_uint("vulnerable: FleetA totalAssets after (USDC)", IFleetView(FLEET_A).totalAssets(), 6);
        assertGt(profit, 5_000_000e18, "vulnerable fleet should be drained");
    }

    /// The patched ark: the same attack reverts and FleetA's LPs keep their assets.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        _placeExploiter();
        assertEq(IERC20(VGUSDC).balanceOf(FLEET_A_ARK), 0, "the ark is empty at the fork block");

        uint256 daiBefore = IERC20(DAI).balanceOf(ATTACKER);
        uint256 navBefore = IFleetView(FLEET_A).totalAssets();
        uint256 supplyBefore = IFleetView(FLEET_A).totalSupply();
        emit log_named_decimal_uint("patched: FleetA totalAssets before (USDC)", navBefore, 6);

        // The donated vgUSDC no longer counts, so the redeem returns only the deposit: the
        // attacker cannot repay the Morpho USDC flash loan and the whole transaction reverts.
        vm.expectRevert(bytes("transferFrom reverted"));
        vm.prank(ATTACKER);
        Exploiter(ATTACK_CONTRACT).run(ATTACKER);

        assertEq(IERC20(DAI).balanceOf(ATTACKER), daiBefore, "attacker gains no DAI");
        assertEq(IFleetView(FLEET_A).totalAssets(), navBefore, "FleetA keeps its assets");
        assertEq(IFleetView(FLEET_A).totalSupply(), supplyBefore, "FleetA share supply unchanged");
        emit log_named_decimal_uint("patched: FleetA totalAssets after (USDC)", IFleetView(FLEET_A).totalAssets(), 6);
    }

    /// The patched ark ignores vgUSDC sent to it from outside: FleetA's NAV and share
    /// price do not move. (The same transfer is what lifted the ark to ~7.12M USDC in
    /// the vulnerable run.)
    function test_patched_donationDoesNotMoveNav() public {
        _applyPatch();
        uint256 donation = IERC20(VGUSDC).balanceOf(ATTACK_CONTRACT); // vgUSDC pre-positioned by the attacker
        assertGt(donation, 0, "attack contract holds vgUSDC at the fork block");
        uint256 navBefore = IFleetView(FLEET_A).totalAssets();
        uint256 priceBefore = IFleetView(FLEET_A).convertToAssets(1e18);

        vm.prank(ATTACK_CONTRACT);
        IERC20(VGUSDC).transfer(FLEET_A_ARK, donation);

        assertEq(IERC20(VGUSDC).balanceOf(FLEET_A_ARK), donation, "the vgUSDC did arrive");
        assertEq(IArkView(FLEET_A_ARK).totalAssets(), 0, "donated shares are not counted");
        assertEq(IArkView(FLEET_A_ARK).withdrawableTotalAssets(), 0, "nor offered as withdrawable");
        assertEq(IFleetView(FLEET_A).totalAssets(), navBefore, "FleetA NAV unchanged");
        assertEq(IFleetView(FLEET_A).convertToAssets(1e18), priceBefore, "FleetA share price unchanged");
    }

    /// The ark still reports the position it really holds: shares it obtained by
    /// depositing are valued as before; only shares sent in from outside are ignored.
    /// (vgUSDC.deposit() cannot run on the offline fork state, which does not hold the
    /// Silo vault's supply-cap config - it reverts AllCapsReached - so the boarded
    /// position is put in place directly: real vgUSDC moved into the ark plus the
    /// matching `boardedShares`, the patched ark's new variable at slot 10.)
    function test_patched_boardedPositionStillCounted() public {
        _applyPatch();
        uint256 stash = IERC20(VGUSDC).balanceOf(ATTACK_CONTRACT);
        uint256 boardedShares = stash / 2;
        vm.prank(ATTACK_CONTRACT);
        IERC20(VGUSDC).transfer(FLEET_A_ARK, boardedShares);
        vm.store(FLEET_A_ARK, bytes32(uint256(10)), bytes32(boardedShares));

        uint256 position = IERC4626View(VGUSDC).convertToAssets(boardedShares);
        assertGt(position, 0);
        assertEq(IArkView(FLEET_A_ARK).totalAssets(), position, "boarded shares are valued at the vault's rate");
        uint256 maxW = IERC4626View(VGUSDC).maxWithdraw(FLEET_A_ARK);
        assertEq(
            IArkView(FLEET_A_ARK).withdrawableTotalAssets(),
            maxW < position ? maxW : position,
            "withdrawable = what the vault lets the ark withdraw, capped at its own position"
        );
        emit log_named_decimal_uint("patched: boarded position (USDC)", position, 6);

        // the other half arrives as a donation: nothing changes
        vm.prank(ATTACK_CONTRACT);
        IERC20(VGUSDC).transfer(FLEET_A_ARK, stash - boardedShares);
        assertEq(IArkView(FLEET_A_ARK).totalAssets(), position, "donation not counted");
    }

    /// An honest LP can still deposit into FleetA and redeem the same assets back.
    function test_patched_honestDepositAndRedeem() public {
        _applyPatch();
        address alice = makeAddr("alice");
        uint256 amount = 100_000e6;
        deal(USDC, alice, amount);

        vm.startPrank(alice);
        IERC20(USDC).approve(FLEET_A, amount);
        uint256 shares = IFleetCommander(FLEET_A).deposit(amount, alice);
        uint256 got = IFleetCommander(FLEET_A).redeem(shares, alice, alice);
        vm.stopPrank();

        emit log_named_decimal_uint("patched: alice redeemed (USDC)", got, 6);
        assertGt(shares, 0);
        assertApproxEqAbs(got, amount, 1, "deposit round-trips (1 wei rounding)");
        assertEq(IERC20(USDC).balanceOf(alice), got);
    }
}
