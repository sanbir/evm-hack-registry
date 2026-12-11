// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.17;

import "forge-std/Test.sol";

// Patch verification for the Opyn ETH put exploit, August 2020.
//
// The fix (patch/fix.diff): exercise() checks the ETH payment once, before the vault loop,
// against the underlying owed for ALL oTokens being exercised
// (`msg.value == underlyingRequiredToExercise(oTokensToExercise)`), and _exercise() no
// longer compares msg.value with one vault's share. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/oToken.sol) compiled with the
// on-chain contract's exact compiler settings (v0.5.10, 200 runs); it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2020-08-Opyn_exp --match-path test/Opyn_patch.sol -vv

interface IOToken {
    function addERC20CollateralOption(uint256 amtToCreate, uint256 amtCollateral, address receiver) external;
    function exercise(uint256 oTokensToExercise, address payable[] calldata vaultsToExerciseFrom) external payable;
    function removeUnderlying() external;
    function getVault(address payable vaultOwner) external view returns (uint256, uint256, uint256, bool);
    function underlyingRequiredToExercise(uint256 oTokensToExercise) external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
}

interface IERC20Min {
    function balanceOf(address account) external view returns (uint256);
}

contract OpynPatchTest is Test {
    IOToken constant OTOKEN = IOToken(0x951D51bAeFb72319d9FBE941E1615938d89ABfe2);
    IERC20Min constant USDC = IERC20Min(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
    address payable constant ATTACKER = payable(0xe7870231992Ab4b1A01814FA0A599115FE94203f);
    address payable constant VAULT_B = payable(0x01BDb7Ada61C82E951b9eD9F0d312DC9Af0ba0f2);

    uint256 constant MINT = 300_000_000; // 300 oTokens (8 decimals)
    uint256 constant COLLATERAL = 9_900_000_000; // 9,900 USDC
    uint256 constant EXERCISE = 600_000_000; // 600 oTokens, 300 + 300 across two vaults
    string constant PATCHED_RUNTIME = "patch/runtime/0x951d51baefb72319d9fbe941e1615938d89abfe2.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 10_592_516);
        vm.label(address(OTOKEN), "oToken");
        vm.label(address(USDC), "USDC");
        vm.label(ATTACKER, "attacker");
        vm.label(VAULT_B, "vaultB");
    }

    function _applyPatch() internal {
        vm.etch(address(OTOKEN), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _vaults() internal pure returns (address payable[] memory v) {
        v = new address payable[](2);
        v[0] = ATTACKER;
        v[1] = VAULT_B;
    }

    function _collateral(address payable owner) internal view returns (uint256 c) {
        (c,,,) = OTOKEN.getVault(owner);
    }

    function _underlying(address payable owner) internal view returns (uint256 u) {
        (,, u,) = OTOKEN.getVault(owner);
    }

    /// Control: on the original code one 30 ETH payment exercises two vaults, and the
    /// attacker gets the 30 ETH back through removeUnderlying().
    function test_vulnerable_doubleExerciseWithOnePayment() public {
        uint256 usdcBefore = USDC.balanceOf(ATTACKER);
        uint256 ethBefore = ATTACKER.balance;
        uint256 vaultBBefore = _collateral(VAULT_B);
        uint256 vaultBEthBefore = _underlying(VAULT_B);
        uint256 otokenEthBefore = address(OTOKEN).balance;

        vm.startPrank(ATTACKER);
        OTOKEN.addERC20CollateralOption(MINT, COLLATERAL, ATTACKER);
        OTOKEN.exercise{value: 30 ether}(EXERCISE, _vaults());
        OTOKEN.removeUnderlying();
        vm.stopPrank();

        uint256 profit = USDC.balanceOf(ATTACKER) - usdcBefore;
        emit log_named_decimal_uint("vulnerable: attacker USDC profit", profit, 6);
        emit log_named_decimal_uint("vulnerable: vault B collateral lost", vaultBBefore - _collateral(VAULT_B), 6);
        emit log_named_decimal_uint("vulnerable: attacker net ETH spent", ethBefore - ATTACKER.balance, 18);
        assertEq(profit, COLLATERAL, "attacker nets +9,900 USDC");
        assertEq(ATTACKER.balance, ethBefore, "the single 30 ETH payment came back");
        assertGe(vaultBBefore - _collateral(VAULT_B), COLLATERAL, "vault B paid out 9,900 USDC");
        // Vault B is credited 30 ETH on paper, but no ETH stayed in the oToken to back it.
        assertEq(_underlying(VAULT_B), vaultBEthBefore + 30 ether, "vault B credited 30 ETH");
        assertEq(address(OTOKEN).balance, otokenEthBefore, "the credit is unbacked");
    }

    /// The patched contract: the same three calls. exercise() reverts on the 30 ETH payment,
    /// vault B keeps its collateral and there is nothing to withdraw.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 usdcBefore = USDC.balanceOf(ATTACKER);
        uint256 ethBefore = ATTACKER.balance;
        uint256 vaultBBefore = _collateral(VAULT_B);
        uint256 otokenUsdcBefore = USDC.balanceOf(address(OTOKEN));

        vm.startPrank(ATTACKER);
        OTOKEN.addERC20CollateralOption(MINT, COLLATERAL, ATTACKER);
        assertEq(OTOKEN.underlyingRequiredToExercise(EXERCISE), 60 ether, "600 oTokens cost 60 ETH");
        vm.expectRevert(bytes("Incorrect msg.value"));
        OTOKEN.exercise{value: 30 ether}(EXERCISE, _vaults());
        vm.expectRevert(bytes("No underlying balance"));
        OTOKEN.removeUnderlying();
        vm.stopPrank();

        emit log_named_decimal_uint("patched: vault B collateral before", vaultBBefore, 6);
        emit log_named_decimal_uint("patched: vault B collateral after", _collateral(VAULT_B), 6);
        emit log_named_decimal_uint("patched: attacker USDC delta (deposit only)", usdcBefore - USDC.balanceOf(ATTACKER), 6);
        assertEq(_collateral(VAULT_B), vaultBBefore, "vault B keeps its collateral");
        assertEq(USDC.balanceOf(ATTACKER), usdcBefore - COLLATERAL, "attacker only made its deposit");
        assertEq(USDC.balanceOf(address(OTOKEN)), otokenUsdcBefore + COLLATERAL, "no USDC left the oToken");
        assertEq(ATTACKER.balance, ethBefore, "no ETH moved");
    }

    /// The patch keeps exercise working: paying the full 60 ETH for 600 oTokens across the
    /// same two vaults pays out 19,800 USDC, credits each vault 30 ETH, and the writer of
    /// vault B can withdraw its 30 ETH.
    function test_patched_multiVaultExerciseWithFullPayment() public {
        _applyPatch();
        vm.deal(ATTACKER, 100 ether);
        uint256 usdcBefore = USDC.balanceOf(ATTACKER);
        uint256 vaultBBefore = _collateral(VAULT_B);
        uint256 vaultBEthBefore = _underlying(VAULT_B);

        vm.startPrank(ATTACKER);
        OTOKEN.addERC20CollateralOption(MINT, COLLATERAL, ATTACKER);
        uint256 oTokensBefore = OTOKEN.balanceOf(ATTACKER);
        OTOKEN.exercise{value: 60 ether}(EXERCISE, _vaults());
        vm.stopPrank();

        assertEq(OTOKEN.balanceOf(ATTACKER), oTokensBefore - EXERCISE, "600 oTokens burned");
        assertEq(USDC.balanceOf(ATTACKER), usdcBefore - COLLATERAL + 2 * COLLATERAL, "19,800 USDC paid out");
        assertGe(vaultBBefore - _collateral(VAULT_B), COLLATERAL, "vault B paid its 9,900 USDC share");
        assertEq(_underlying(ATTACKER), 30 ether, "own vault credited 30 ETH");
        assertEq(_underlying(VAULT_B), vaultBEthBefore + 30 ether, "vault B credited 30 ETH");
        assertEq(address(OTOKEN).balance >= 60 ether, true, "oToken holds the 60 ETH");

        // The exerciser can only reclaim its own vault's 30 ETH; vault B's writer gets the rest.
        uint256 ethBefore = ATTACKER.balance;
        vm.prank(ATTACKER);
        OTOKEN.removeUnderlying();
        assertEq(ATTACKER.balance, ethBefore + 30 ether, "own vault's 30 ETH");

        uint256 writerBefore = VAULT_B.balance;
        vm.prank(VAULT_B);
        OTOKEN.removeUnderlying();
        assertEq(VAULT_B.balance, writerBefore + vaultBEthBefore + 30 ether, "vault B writer withdraws its ETH");
        emit log_named_decimal_uint("patched: holder USDC received", 2 * COLLATERAL, 6);
        emit log_named_decimal_uint("patched: vault B writer ETH received", vaultBEthBefore + 30 ether, 18);
    }

    /// A single-vault exercise with the exact payment still works; overpaying is rejected
    /// as before.
    function test_patched_singleVaultExercise() public {
        _applyPatch();
        vm.deal(ATTACKER, 100 ether);
        address payable[] memory one = new address payable[](1);
        one[0] = VAULT_B;
        uint256 usdcBefore = USDC.balanceOf(ATTACKER);

        vm.startPrank(ATTACKER);
        vm.expectRevert(bytes("Incorrect msg.value"));
        OTOKEN.exercise{value: 31 ether}(MINT, one);
        OTOKEN.exercise{value: 30 ether}(MINT, one);
        vm.stopPrank();

        assertEq(USDC.balanceOf(ATTACKER), usdcBefore + COLLATERAL, "300 oTokens -> 9,900 USDC");
    }
}
