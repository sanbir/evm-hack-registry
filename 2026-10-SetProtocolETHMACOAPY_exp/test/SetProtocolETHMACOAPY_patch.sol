// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import {SetAttacker} from "./SetProtocolETHMACOAPY_exp.sol";

// Patch verification for the ETHMACOAPY (Set Protocol v1 RebalancingSetTokenV3) rounding exploit.
//
// The fix (patch/fix.diff): IncentiveFee.calculateNewUnitShares() rounds the recomputed
// unitShares DOWN (`div`) instead of UP (`divCeil`). The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/RebalancingSetTokenV3.sol)
// compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground runs
// in "Patched" mode.
//
// Run (same archive fork as the PoC): _shared/run_poc.sh 2026-10-SetProtocolETHMACOAPY_exp -vv

interface ICoreP {
    function issue(address set, uint256 quantity) external;
    function redeem(address set, uint256 quantity) external;
    function withdraw(address token, uint256 quantity) external;
}

interface IRSetP {
    function actualizeFee() external;
    function unitShares() external view returns (uint256);
    function naturalUnit() external view returns (uint256);
    function currentSet() external view returns (address);
    function totalSupply() external view returns (uint256);
    function balanceOf(address) external view returns (uint256);
}

interface IVaultP {
    function getOwnerBalance(address token, address owner) external view returns (uint256);
}

interface IERC20P {
    function approve(address, uint256) external returns (bool);
    function balanceOf(address) external view returns (uint256);
}

contract SetProtocolETHMACOAPY_patch is Test {
    uint256 internal constant ATTACK_BLOCK = 26132514;
    uint256 internal constant PRINCIPAL = 116_000 ether;
    uint256 internal constant EXPECTED_PROFIT = 4_047_988_247_781_965_824;

    address internal constant CORE = 0xf55186CC537E7067EA616F2aaE007b4427a120C8;
    address internal constant VAULT = 0x5B67871C3a857dE81A1ca0f9F7945e5670D986Dc;
    address internal constant TRANSFER_PROXY = 0x882d80D3a191859d64477eb78Cca46599307ec1C;
    address internal constant RSET = 0xB647a1D7633c6C4d434e22eE9756b36F2b219525; // ETHMACOAPY
    address internal constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;

    string internal constant MAINNET_ARCHIVE = "https://eth-mainnet.public.blastapi.io";
    string internal constant PATCHED_RUNTIME = "patch/runtime/0xb647a1d7633c6c4d434e22ee9756b36f2b219525.hex";

    function setUp() public {
        vm.createSelectFork(MAINNET_ARCHIVE, ATTACK_BLOCK - 1);
        vm.label(RSET, "ETHMACOAPY");
        vm.label(CORE, "Core");
        vm.label(VAULT, "Vault");
    }

    function _applyPatch() internal {
        vm.etch(RSET, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _baseSet() internal view returns (address) {
        return IRSetP(RSET).currentSet();
    }

    /// Base set credited to the rebalancing set in the Vault, and the amount its supply claims.
    function _backing() internal view returns (uint256 held, uint256 claimed) {
        held = IVaultP(VAULT).getOwnerBalance(_baseSet(), RSET);
        claimed = IRSetP(RSET).unitShares() * IRSetP(RSET).totalSupply() / IRSetP(RSET).naturalUnit();
    }

    /// The PoC's own attack contract and call sequence (test/SetProtocolETHMACOAPY_exp.sol).
    function _attack() internal returns (SetAttacker atk, uint256 vaultWethBefore) {
        vaultWethBefore = IERC20P(WETH).balanceOf(VAULT);
        atk = new SetAttacker(CORE, VAULT, TRANSFER_PROXY, RSET);
        deal(WETH, address(atk), PRINCIPAL);
        atk.run();
    }

    /// Control: on the original code the zero-fee actualizeFee ceils 12253 -> 12264 and the
    /// round trip takes ~4.048 WETH of other depositors' backing.
    function test_vulnerable_exploitProfits() public {
        (SetAttacker atk, uint256 vaultWethBefore) = _attack();
        uint256 finalWeth = atk.wethBalance();
        emit log_named_uint("vulnerable: unitShares before", atk.unitSharesBefore());
        emit log_named_uint("vulnerable: unitShares after", atk.unitSharesAfter());
        emit log_named_decimal_uint("vulnerable: WETH profit", finalWeth - PRINCIPAL, 18);
        emit log_named_decimal_uint(
            "vulnerable: Vault WETH lost", vaultWethBefore - IERC20P(WETH).balanceOf(VAULT), 18
        );
        assertEq(atk.unitSharesBefore(), 12253);
        assertEq(atk.unitSharesAfter(), 12264);
        assertApproxEqRel(finalWeth - PRINCIPAL, EXPECTED_PROFIT, 0.01e18);
    }

    /// Patched: the same attack (same contract, same quantities, same donation) ends with
    /// less WETH than it started with, and the Vault's WETH is not drained.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (SetAttacker atk, uint256 vaultWethBefore) = _attack();
        uint256 finalWeth = atk.wethBalance();
        uint256 vaultWethAfter = IERC20P(WETH).balanceOf(VAULT);
        (uint256 held, uint256 claimed) = _backing();

        emit log_named_uint("patched: unitShares before", atk.unitSharesBefore());
        emit log_named_uint("patched: unitShares after", atk.unitSharesAfter());
        emit log_named_decimal_uint("patched: attacker final WETH", finalWeth, 18);
        if (finalWeth < PRINCIPAL) emit log_named_decimal_uint("patched: attacker WETH loss", PRINCIPAL - finalWeth, 18);
        emit log_named_decimal_uint("patched: Vault WETH gained", vaultWethAfter - vaultWethBefore, 18);
        emit log_named_decimal_uint("patched: rSet backing held", held, 18);
        emit log_named_decimal_uint("patched: rSet backing claimed", claimed, 18);

        assertEq(atk.unitSharesBefore(), 12253, "same starting rate");
        assertLt(atk.unitSharesAfter(), 12264, "no ceil bump");
        assertLt(finalWeth, PRINCIPAL, "attacker must not profit");
        assertGe(vaultWethAfter, vaultWethBefore, "other depositors' WETH stays in the Vault");
        assertGe(held, claimed, "remaining rSet supply stays fully backed");
    }

    /// Patched: an honest holder can still issue and redeem at unitShares, and the public
    /// actualizeFee() still runs: it stores the floor of the real backing per natural unit,
    /// leaves the set fully backed, and calling it again does not move the rate.
    function test_patched_issueRedeemAndActualizeFeeStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        uint256 u0 = IRSetP(RSET).unitShares();

        (uint256 rQty, uint256 basePaid) = _honestIssue(alice, u0);
        _honestRedeem(alice, rQty, basePaid);
        emit log_named_decimal_uint("patched: alice WETH after round trip", IERC20P(WETH).balanceOf(alice), 18);
        assertGt(IERC20P(WETH).balanceOf(alice), 999.99 ether, "round trip costs at most natural-unit dust");

        // Anyone may still actualize the (zero) fee. The new rate is the floor of the base set the
        // Vault really holds per natural unit of supply, so the supply is never owed more than that.
        (uint256 held,) = _backing();
        uint256 expected = held * IRSetP(RSET).naturalUnit() / IRSetP(RSET).totalSupply();
        IRSetP(RSET).actualizeFee();
        uint256 u1 = IRSetP(RSET).unitShares();
        (uint256 heldAfter, uint256 claimed) = _backing();
        emit log_named_uint("patched: unitShares before actualizeFee", u0);
        emit log_named_uint("patched: unitShares after  actualizeFee", u1);
        emit log_named_decimal_uint("patched: backing held", heldAfter, 18);
        emit log_named_decimal_uint("patched: backing claimed", claimed, 18);
        assertEq(u1, expected, "rate = floor(held * naturalUnit / totalSupply)");
        assertGe(heldAfter, claimed, "set fully backed after actualizeFee");

        IRSetP(RSET).actualizeFee();
        assertEq(IRSetP(RSET).unitShares(), u1, "a second call does not ratchet the rate");
    }

    /// Alice turns ~1,000 WETH into base set, then into the rebalancing set at unitShares.
    function _honestIssue(address alice, uint256 u0) internal returns (uint256 rQty, uint256 basePaid) {
        address baseSet = _baseSet();
        uint256 nu = IRSetP(RSET).naturalUnit();
        deal(WETH, alice, 1_000 ether);
        vm.startPrank(alice);
        IERC20P(WETH).approve(TRANSFER_PROXY, type(uint256).max);
        IERC20P(baseSet).approve(TRANSFER_PROXY, type(uint256).max);
        // 1,000 WETH / 67.108864 WETH per base set, rounded down to the base set's natural unit.
        uint256 baseQty = 14_901_161_000_000_000_000;
        ICoreP(CORE).issue(baseSet, baseQty);
        rQty = (baseQty * nu / u0) / nu * nu; // rSet quantity this base set pays for
        basePaid = rQty / nu * u0;
        ICoreP(CORE).issue(RSET, rQty);
        vm.stopPrank();
        assertEq(IRSetP(RSET).balanceOf(alice), rQty, "rSet issued");
        assertEq(IERC20P(baseSet).balanceOf(alice), baseQty - basePaid, "base set charged at unitShares");
    }

    /// Alice redeems all her rSet, gets back exactly the base set she paid, and unwinds to WETH.
    function _honestRedeem(address alice, uint256 rQty, uint256 basePaid) internal {
        address baseSet = _baseSet();
        uint256 nu = IRSetP(RSET).naturalUnit();
        uint256 baseBefore = IERC20P(baseSet).balanceOf(alice);
        vm.startPrank(alice);
        ICoreP(CORE).redeem(RSET, rQty);
        ICoreP(CORE).withdraw(baseSet, IVaultP(VAULT).getOwnerBalance(baseSet, alice));
        assertEq(IERC20P(baseSet).balanceOf(alice) - baseBefore, basePaid, "redeem returns what issue charged");
        uint256 bal = IERC20P(baseSet).balanceOf(alice);
        ICoreP(CORE).redeem(baseSet, bal - (bal % nu));
        ICoreP(CORE).withdraw(WETH, IVaultP(VAULT).getOwnerBalance(WETH, alice));
        vm.stopPrank();
    }
}
