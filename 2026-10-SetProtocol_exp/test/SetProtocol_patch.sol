// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import {SetAttacker} from "./SetProtocol_exp.sol";

// Patch verification for the Set Protocol RebalancingSetTokenV3 actualizeFee rounding bug (Oct 2026).
//
// The fix (patch/fix.diff): IncentiveFee.calculateNewUnitShares() floors
// currentSetAmount * naturalUnit / totalSupply with .div instead of rounding it up with .divCeil,
// the same rounding RebalancingSettlement uses when a rebalance settles. A zero-fee actualizeFee()
// can then no longer bump unitShares 4927 -> 4928.
//
// patch/runtime/<address>.hex is the patched source (patch/src/RebalancingSetTokenV3.sol) compiled
// with the on-chain contract's exact compiler settings by crypto-training's
// scripts/build-poc-patch.mjs; it is the same code the EVM Playground runs in "Patched" mode.
//
// Same fork as the PoC (test/SetProtocol_exp.sol): a live mainnet archive RPC at the parent of the
// attack block. Run from this folder: forge test --match-path test/SetProtocol_patch.sol -vv

interface IWETHLike {
    function deposit() external payable;
    function approve(address, uint256) external returns (bool);
    function balanceOf(address) external view returns (uint256);
}

interface IERC20Like {
    function approve(address, uint256) external returns (bool);
    function balanceOf(address) external view returns (uint256);
    function totalSupply() external view returns (uint256);
}

interface ICoreLike {
    function issue(address set, uint256 quantity) external;
    function redeem(address set, uint256 quantity) external;
    function withdraw(address token, uint256 quantity) external;
}

interface IRSetLike {
    function actualizeFee() external;
    function unitShares() external view returns (uint256);
    function naturalUnit() external view returns (uint256);
    function currentSet() external view returns (address);
    function totalSupply() external view returns (uint256);
    function balanceOf(address) external view returns (uint256);
}

interface IVaultLike {
    function getOwnerBalance(address token, address owner) external view returns (uint256);
}

contract SetProtocolPatchTest is Test {
    uint256 internal constant FORK_BLOCK = 26131886; // parent of the attack block, as in the PoC
    uint256 internal constant EXPECTED_PROFIT = 5_083_148_662_083_682_304; // WETH surplus of the real attack
    string internal constant MAINNET_ARCHIVE = "https://eth-mainnet.public.blastapi.io"; // same RPC as the PoC

    address internal constant CORE = 0xf55186CC537E7067EA616F2aaE007b4427a120C8;
    address internal constant VAULT = 0x5B67871C3a857dE81A1ca0f9F7945e5670D986Dc;
    address internal constant TRANSFER_PROXY = 0x882d80D3a191859d64477eb78Cca46599307ec1C;
    address internal constant RSET = 0x54e8371C1EC43e58fB53D4ef4eD463C17Ba8a6bE;
    address internal constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;

    string internal constant PATCHED_RUNTIME = "patch/runtime/0x54e8371c1ec43e58fb53d4ef4ed463c17ba8a6be.hex";

    function setUp() public {
        vm.createSelectFork(MAINNET_ARCHIVE, FORK_BLOCK);
        vm.label(RSET, "RebalancingSetTokenV3");
        vm.label(CORE, "Core");
        vm.label(VAULT, "Vault");
    }

    function _applyPatch() internal {
        vm.etch(RSET, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The PoC's attack contract, unchanged: flash-borrow, issue, actualizeFee, redeem, unwind, repay.
    /// Returns the ETH the exploit contract gained (its pre-existing balance excluded).
    function _attack() internal returns (SetAttacker atk, uint256 profit) {
        atk = new SetAttacker(CORE, VAULT, TRANSFER_PROXY, RSET);
        uint256 before = address(atk).balance; // the CREATE address can hold ETH at the fork block
        atk.run();
        profit = address(atk).balance - before;
    }

    /// Control: on the original code the zero-fee actualizeFee bumps unitShares and the attack nets ~5.08 ETH.
    function test_vulnerable_unitSharesBumpPaysAttacker() public {
        address baseSet = IRSetLike(RSET).currentSet();
        uint256 vaultWethBefore = IWETHLike(WETH).balanceOf(VAULT);
        uint256 rsetBackingBefore = IVaultLike(VAULT).getOwnerBalance(baseSet, RSET);
        (SetAttacker atk, uint256 profit) = _attack();
        uint256 rsetBackingAfter = IVaultLike(VAULT).getOwnerBalance(baseSet, RSET);
        emit log_named_uint("vulnerable: unitShares before actualizeFee", atk.unitSharesBefore());
        emit log_named_uint("vulnerable: unitShares after  actualizeFee", atk.unitSharesAfter());
        emit log_named_decimal_uint("vulnerable: attacker profit (ETH)", profit, 18);
        emit log_named_decimal_uint("vulnerable: Vault WETH lost", vaultWethBefore - IWETHLike(WETH).balanceOf(VAULT), 18);
        assertEq(atk.unitSharesBefore(), 4927);
        assertEq(atk.unitSharesAfter(), 4928, "zero-fee actualizeFee ceils unitShares up");
        assertEq(profit, EXPECTED_PROFIT, "attacker keeps the +1 unitShares surplus");
        assertEq(vaultWethBefore - IWETHLike(WETH).balanceOf(VAULT), EXPECTED_PROFIT, "Vault pays it");
        emit log_named_uint("vulnerable: set's base-set backing before", rsetBackingBefore);
        emit log_named_uint("vulnerable: set's base-set backing after ", rsetBackingAfter);
        // The extra base set is the set's own backing: one wei per naturalUnit redeemed (37872.408793e18 / 1e6).
        assertEq(rsetBackingBefore - rsetBackingAfter, 37_872_408_793_000_000, "taken from the set's holders");
    }

    /// The same attack against the patched code: unitShares stays 4927 and nothing leaves the Vault.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        address baseSet = IRSetLike(RSET).currentSet();
        uint256 vaultWethBefore = IWETHLike(WETH).balanceOf(VAULT);
        uint256 rsetBackingBefore = IVaultLike(VAULT).getOwnerBalance(baseSet, RSET);
        uint256 rsetSupplyBefore = IRSetLike(RSET).totalSupply();

        (SetAttacker atk, uint256 profit) = _attack();

        emit log_named_uint("patched: unitShares before actualizeFee", atk.unitSharesBefore());
        emit log_named_uint("patched: unitShares after  actualizeFee", atk.unitSharesAfter());
        emit log_named_decimal_uint("patched: attacker profit (ETH)", profit, 18);
        emit log_named_decimal_uint("patched: Vault WETH before", vaultWethBefore, 18);
        emit log_named_decimal_uint("patched: Vault WETH after", IWETHLike(WETH).balanceOf(VAULT), 18);
        assertEq(atk.unitSharesBefore(), 4927);
        assertEq(atk.unitSharesAfter(), 4927, "zero-fee actualizeFee must not move unitShares");
        assertEq(profit, 0, "attacker must not profit");
        assertEq(IWETHLike(WETH).balanceOf(VAULT), vaultWethBefore, "Vault WETH untouched");
        assertEq(IVaultLike(VAULT).getOwnerBalance(baseSet, RSET), rsetBackingBefore, "set backing untouched");
        assertEq(IRSetLike(RSET).totalSupply(), rsetSupplyBefore, "set supply unchanged");
    }

    /// actualizeFee still works and now always leaves the stored rate covered by the set's own backing:
    /// unitShares * totalSupply / naturalUnit <= the set's base-set balance in the Vault.
    function test_patched_actualizeFeeKeepsRateCovered() public {
        _applyPatch();
        IRSetLike rset = IRSetLike(RSET);
        address baseSet = rset.currentSet();

        rset.actualizeFee();

        uint256 backing = IVaultLike(VAULT).getOwnerBalance(baseSet, RSET);
        uint256 promised = rset.unitShares() * rset.totalSupply() / rset.naturalUnit();
        emit log_named_uint("patched: unitShares after actualizeFee", rset.unitShares());
        emit log_named_uint("patched: base set promised to holders", promised);
        emit log_named_uint("patched: base set held by the set", backing);
        emit log_named_uint("patched: rebalancing set supply", rset.totalSupply());
        assertGt(rset.unitShares(), 0);
        assertEq(rset.unitShares(), backing * rset.naturalUnit() / rset.totalSupply(), "floored ratio");
        assertLe(promised, backing, "rate covered by the set's own backing");
    }

    /// The honest flow: a keeper actualizes the fee (unitShares moves up to the set's floored backing
    /// ratio), a holder issues at that rate, actualizeFee runs again, and the redeem returns exactly
    /// what issuance charged, down to the WETH.
    function test_patched_issueActualizeRedeemRoundTrip() public {
        _applyPatch();
        IRSetLike rset = IRSetLike(RSET);
        IERC20Like baseSet = IERC20Like(rset.currentSet());
        address alice = makeAddr("alice");

        rset.actualizeFee(); // sync the stored rate to the set's own backing
        uint256 rate = rset.unitShares();

        uint256 rsetQty = 1e18; // multiple of the 1e6 naturalUnit; the base set it needs is a 1e6 multiple
        uint256 baseQty = rsetQty / rset.naturalUnit() * rate;
        vm.deal(alice, 10 ether);

        vm.startPrank(alice);
        IWETHLike(WETH).deposit{value: 10 ether}();
        IWETHLike(WETH).approve(TRANSFER_PROXY, type(uint256).max);
        baseSet.approve(TRANSFER_PROXY, type(uint256).max);
        uint256 wethStart = IWETHLike(WETH).balanceOf(alice);

        ICoreLike(CORE).issue(address(baseSet), baseQty);
        ICoreLike(CORE).issue(RSET, rsetQty);
        assertEq(rset.balanceOf(alice), rsetQty, "alice holds the issued set");

        rset.actualizeFee(); // anyone may still call it
        assertEq(rset.unitShares(), rate, "a zero-fee actualizeFee leaves a synced rate alone");

        ICoreLike(CORE).redeem(RSET, rsetQty);
        uint256 baseBack = IVaultLike(VAULT).getOwnerBalance(address(baseSet), alice);
        assertEq(baseBack, baseQty, "redeem returns exactly the base set issuance charged");
        ICoreLike(CORE).withdraw(address(baseSet), baseBack);
        ICoreLike(CORE).redeem(address(baseSet), baseBack);
        ICoreLike(CORE).withdraw(WETH, IVaultLike(VAULT).getOwnerBalance(WETH, alice));
        vm.stopPrank();

        emit log_named_uint("patched: synced unitShares", rate);
        emit log_named_uint("patched: base set issued and redeemed", baseQty);
        emit log_named_decimal_uint("patched: alice WETH after round trip", IWETHLike(WETH).balanceOf(alice), 18);
        assertEq(IWETHLike(WETH).balanceOf(alice), wethStart, "alice gets all her WETH back");
    }
}
