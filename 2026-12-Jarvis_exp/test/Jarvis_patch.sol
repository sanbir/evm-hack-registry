// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import {Exploit} from "./2026-12-Jarvis.sol";

// Patch verification for the Jarvis jEUR pool collateral-accounting drain (Base, 2026-12-14).
//
// The fix (patch/fix.diff): the MorphoModule values the pool's steakUSDC position with
// convertToAssets(balanceOf(pool)) instead of maxWithdraw(pool), in the three places that feed the
// pool's collateral accounting (deposit, withdraw, calculateGeneratedInterest). MetaMorpho caps
// maxWithdraw by the USDC it can pull out of Morpho Blue right now, so a Morpho flash loan could
// push it to almost zero for the length of a callback; the share value does not depend on that
// liquidity. No storage, interface or constructor change.
//
// The LendingManager runs the module with delegatecall, so the module's code is what matters:
// patch/runtime/<address>.hex is the patched source compiled with the on-chain module's exact
// settings (the original source reproduces the deployed bytecode); crypto-training's
// scripts/build-poc-patch.mjs builds it, and it is the same code the EVM Playground runs in
// "Patched" mode.
//
// Run offline: _shared/run-poc/run_poc.sh 2026-12-Jarvis_exp --match-path test/Jarvis_patch.sol -vv

interface IERC20 {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

interface IMorpho {
    function flashLoan(address token, uint256 assets, bytes calldata data) external;
}

interface IJarvisPool {
    struct MintParams {
        uint256 minNumTokens;
        uint256 collateralAmount;
        uint256 expiration;
        address recipient;
    }

    struct RedeemParams {
        uint256 numTokens;
        uint256 minCollateral;
        uint256 expiration;
        address recipient;
    }

    struct LPInfo {
        uint256 actualCollateralAmount;
        uint256 tokensCollateralized;
        uint256 overCollateralization;
        uint256 capacity;
        uint256 utilization;
        uint256 coverage;
        uint256 mintShares;
        uint256 redeemShares;
        uint256 interestShares;
        bool isOvercollateralized;
    }

    function mint(MintParams calldata) external returns (uint256, uint256);
    function redeem(RedeemParams calldata) external returns (uint256, uint256);
    function positionLPInfo(address lp) external view returns (LPInfo memory);
}

interface ILendingStorageManager {
    function getCollateralDeposited(address pool) external view returns (uint256);
}

IERC20 constant USDC = IERC20(0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913);
IERC20 constant JEUR = IERC20(0x4154550f4Db74Dc38d1FE98e1F3F28ed6daD627d);
IMorpho constant MORPHO = IMorpho(0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb);
IJarvisPool constant POOL = IJarvisPool(0x67aEFc812Ec0A83A327C05d6E7913C35b48BfB94);
ILendingStorageManager constant STORAGE_MANAGER = ILendingStorageManager(0x1e2De5e3F7E8383E61AD06Fe17A6de955ac1921c);

uint256 constant EXPIRATION = type(uint160).max;
uint256 constant LOAN = 45_142_911_422; // USDC: the exploit's mint amount
uint256 constant DRAIN_1 = 185_477_237_638_029; // USDC: the exploit's first nested flash loan
uint256 constant REDEEM_DUST = 0.01 ether; // jEUR

// The exploit's drain step on its own: mint jEUR, then redeem 0.01 jEUR inside a Morpho flash loan
// that has taken almost all of Morpho Blue's USDC, and report how much collateral the pool booked
// as withdrawn against how much USDC it really paid out. The capital is dealt, not flash-borrowed,
// because this probe stops after the step and has no profit to repay an outer loan with. In the
// exploit the mint amount is itself on loan from Morpho Blue, so to leave Morpho Blue with the same
// USDC as the exploit does, the probe's flash loan takes the mint amount on top of DRAIN_1.
contract DrainStepProbe {
    uint256 public bookedOut; // drop of the pool's collateralDeposited across the dust redeem
    uint256 public paidOut; // USDC the dust redeem really sent out

    function run() external {
        USDC.approve(address(POOL), LOAN);
        POOL.mint(IJarvisPool.MintParams(0, LOAN, EXPIRATION, address(this)));
        MORPHO.flashLoan(address(USDC), DRAIN_1 + LOAN, "");
    }

    function onMorphoFlashLoan(uint256 assets, bytes calldata) external {
        uint256 depositedBefore = STORAGE_MANAGER.getCollateralDeposited(address(POOL));
        uint256 usdcBefore = USDC.balanceOf(address(this));
        JEUR.approve(address(POOL), REDEEM_DUST);
        POOL.redeem(IJarvisPool.RedeemParams(REDEEM_DUST, 0, EXPIRATION, address(this)));
        paidOut = USDC.balanceOf(address(this)) - usdcBefore;
        bookedOut = depositedBefore - STORAGE_MANAGER.getCollateralDeposited(address(POOL));
        USDC.approve(address(MORPHO), assets);
    }
}

contract JarvisPatchTest is Test {
    address constant ATTACKER = 0x1111111111111111111111111111111111111111; // Exploit's payee
    address constant MODULE = 0x63ec2B83B5090d99f37b535C74bF6124013a0Cb3; // MorphoModule
    address constant LP = 0x877935876F1b0Ac524d557d31fD4654233Db4524; // the main LP
    string constant PATCHED_RUNTIME = "patch/runtime/0x63ec2b83b5090d99f37b535c74bf6124013a0cb3.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8548", 70_454_311);
        vm.label(address(USDC), "USDC");
        vm.label(address(JEUR), "jEUR");
        vm.label(address(MORPHO), "MorphoBlue");
        vm.label(address(POOL), "JarvisPool");
        vm.label(MODULE, "MorphoModule");
        vm.label(LP, "MainLP");
    }

    function _applyPatch() internal {
        vm.etch(MODULE, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _lpCollateral() internal view returns (uint256) {
        return POOL.positionLPInfo(LP).actualCollateralAmount;
    }

    // ------------------------------------------------------------------
    // The Playground exploit (test/2026-12-Jarvis.sol), unchanged
    // ------------------------------------------------------------------

    /// Control: on the original module the exploit pushes the main LP under its requirement,
    /// liquidates it and leaves with 1000.880589 USDC.
    function test_vulnerable_exploitDrainsLpCollateral() public {
        uint256 attackerBefore = USDC.balanceOf(ATTACKER);
        uint256 lpBefore = _lpCollateral();

        Exploit exploit = new Exploit();
        exploit.run();

        uint256 gain = USDC.balanceOf(ATTACKER) - attackerBefore;
        uint256 lpAfter = _lpCollateral();
        emit log_named_decimal_uint("vulnerable: attacker USDC gain", gain, 6);
        emit log_named_decimal_uint("vulnerable: main LP collateral before", lpBefore, 6);
        emit log_named_decimal_uint("vulnerable: main LP collateral after", lpAfter, 6);
        assertEq(gain, 1_000_880_589, "vulnerable: the attacker's profit");
        assertLt(lpAfter, lpBefore, "vulnerable: the main LP lost collateral");
    }

    /// Patched module: the same exploit books only the dust it redeems, so the main LP never falls
    /// under its requirement and the liquidation it needs reverts. Nothing reaches the attacker and
    /// the LP's collateral and the pool's booked collateral are untouched.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 attackerBefore = USDC.balanceOf(ATTACKER);
        uint256 lpBefore = _lpCollateral();
        uint256 depositedBefore = STORAGE_MANAGER.getCollateralDeposited(address(POOL));

        Exploit exploit = new Exploit();
        vm.expectRevert(bytes("LP is overcollateralized"));
        exploit.run();

        emit log_named_decimal_uint("patched: attacker USDC gain", USDC.balanceOf(ATTACKER) - attackerBefore, 6);
        emit log_named_decimal_uint("patched: main LP collateral", _lpCollateral(), 6);
        assertEq(USDC.balanceOf(ATTACKER), attackerBefore, "patched: attacker gains nothing");
        assertEq(USDC.balanceOf(address(exploit)), 0, "patched: nothing left on the exploit contract");
        assertEq(_lpCollateral(), lpBefore, "patched: main LP collateral untouched");
        assertEq(STORAGE_MANAGER.getCollateralDeposited(address(POOL)), depositedBefore, "patched: booked collateral untouched");
    }

    // ------------------------------------------------------------------
    // The drain step on its own: what a dust redeem books while Morpho Blue is emptied
    // ------------------------------------------------------------------

    function _drainStep() internal returns (uint256 bookedOut, uint256 paidOut) {
        DrainStepProbe probe = new DrainStepProbe();
        deal(address(USDC), address(probe), LOAN);
        probe.run();
        return (probe.bookedOut(), probe.paidOut());
    }

    /// Control: on the original module a 0.01 jEUR redeem inside the flash loan books thousands of
    /// USDC as having left the pool, although it paid out about a cent.
    function test_vulnerable_dustRedeemBooksThousands() public {
        (uint256 bookedOut, uint256 paidOut) = _drainStep();
        emit log_named_decimal_uint("vulnerable: USDC paid out by the dust redeem", paidOut, 6);
        emit log_named_decimal_uint("vulnerable: USDC booked as withdrawn", bookedOut, 6);
        assertLt(paidOut, 20_000, "the dust redeem pays about a cent");
        assertGt(bookedOut, 1_000e6, "vulnerable: thousands of USDC booked as withdrawn");
    }

    /// Patched module: the same redeem, with Morpho Blue emptied in the same way, books what it
    /// paid out (give or take the vault's share rounding) and the redeem itself still works.
    function test_patched_dustRedeemBooksWhatItPays() public {
        _applyPatch();
        (uint256 bookedOut, uint256 paidOut) = _drainStep();
        emit log_named_decimal_uint("patched: USDC paid out by the dust redeem", paidOut, 6);
        emit log_named_decimal_uint("patched: USDC booked as withdrawn", bookedOut, 6);
        assertGt(paidOut, 0, "patched: the redeem still pays out");
        assertApproxEqAbs(bookedOut, paidOut, 2, "patched: booked == paid, within rounding");
    }

    // ------------------------------------------------------------------
    // Functionality on the patched code
    // ------------------------------------------------------------------

    function _roundTrip() internal returns (uint256 minted, uint256 redeemed, uint256 depositedAfterMint) {
        deal(address(USDC), address(this), LOAN);
        USDC.approve(address(POOL), LOAN);
        (minted,) = POOL.mint(IJarvisPool.MintParams(0, LOAN, EXPIRATION, address(this)));
        depositedAfterMint = STORAGE_MANAGER.getCollateralDeposited(address(POOL));
        JEUR.approve(address(POOL), minted);
        (redeemed,) = POOL.redeem(IJarvisPool.RedeemParams(minted, 0, EXPIRATION, address(this)));
    }

    /// An honest mint-then-redeem with normal Morpho liquidity gives the same numbers on the patched
    /// module as on the original one: with nothing capping it, maxWithdraw equals the share value.
    function test_patched_mintRedeemUnchanged() public {
        uint256 snap = vm.snapshotState();
        (uint256 mintedOrig, uint256 redeemedOrig, uint256 depositedOrig) = _roundTrip();
        vm.revertToState(snap);

        _applyPatch();
        uint256 depositedBefore = STORAGE_MANAGER.getCollateralDeposited(address(POOL));
        (uint256 minted, uint256 redeemed, uint256 deposited) = _roundTrip();

        emit log_named_decimal_uint("patched: jEUR minted for 45142.911422 USDC", minted, 18);
        emit log_named_decimal_uint("patched: USDC redeemed for it", redeemed, 6);
        emit log_named_decimal_uint("patched: booked collateral added by the mint (deposit + accrued interest)", deposited - depositedBefore, 6);
        assertGt(minted, 0, "patched: mint works");
        assertEq(minted, mintedOrig, "patched: same jEUR minted as on the original code");
        assertEq(redeemed, redeemedOrig, "patched: same USDC redeemed as on the original code");
        assertEq(deposited, depositedOrig, "patched: same collateral booked as on the original code");
        assertLt(redeemed, LOAN, "the round trip costs the pool fee, it is not a profit");
    }
}
