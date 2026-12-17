// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import "forge-std/Test.sol";
import {Attacker, IFS, VulVault, uniBTC, WBTC, weth} from "./Bedrock_DeFi_exp.sol";

// Patch verification for the Bedrock uniBTC mispriced native mint (Sep 2024).
//
// The fix (patch/fix.diff) is Bedrock's own "VaultWithoutNative" change
// (Bedrock-Technology/uniBTC commit 800513b): the payable mint() and its native helpers
// are removed from the Ethereum Vault and setCap() rejects the NATIVE_BTC key. uniBTC can
// then only be minted against wrapped BTC that the Vault actually pulls in.
// The patched runtime in patch/runtime/<address>.hex is the patched Vault source compiled
// with the on-chain contract's exact settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched"
// mode. The Vault proxy 0x047D41... delegatecalls into that implementation address.
//
// Run: _shared/run_poc.sh 2024-09-Bedrock_DeFi_exp --match-path test/Bedrock_DeFi_patch.sol -vv

interface IVaultPatched {
    function mint() external payable;
    function mint(address _token, uint256 _amount) external;
    function setCap(address _token, uint256 _cap) external;
    function caps(address) external view returns (uint256);
    function paused(address) external view returns (bool);
    function hasRole(bytes32 role, address account) external view returns (bool);
    function NATIVE_BTC() external view returns (address);
    function supplyFeeder() external view returns (address);
}

interface ISupplyFeeder {
    function totalSupply(address _token) external view returns (uint256);
}

contract BedrockPatchTest is Test {
    address constant IMPL = 0x702696b2aA47fD1D4feAAF03CE273009Dc47D901; // Vault implementation
    IVaultPatched constant VAULT = IVaultPatched(VulVault); // TransparentUpgradeableProxy
    string constant PATCHED_RUNTIME = "patch/runtime/0x702696b2aa47fd1d4feaaf03ce273009dc47d901.hex";
    uint256 constant ACCESS_CONTROL_ROLES_SLOT = 101; // AccessControlUpgradeable._roles

    address attacker = makeAddr("attacker");
    bytes32 constant SALT = keccak256("Bedrock_DeFi_patch");

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 20_836_584 - 1);
        vm.label(VulVault, "Bedrock Vault (proxy)");
        vm.label(IMPL, "Bedrock Vault (implementation)");
    }

    function _applyPatch() internal {
        vm.etch(IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original Vault the flash-loan round mints 30.8 uniBTC for 30.8 ETH
    /// and nets ~649.60 WETH.
    function test_vulnerable_nativeMintDrainsPools() public {
        uint256 supplyBefore = IFS(uniBTC).totalSupply();
        vm.startPrank(attacker);
        Attacker attackerC = new Attacker{salt: SALT}(); // CREATE2: the CREATE address collides
        attackerC.attack();
        vm.stopPrank();
        uint256 profit = IFS(weth).balanceOf(attacker);
        emit log_named_decimal_uint("vulnerable: attacker WETH profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: uniBTC minted", IFS(uniBTC).totalSupply() - supplyBefore, 8);
        assertGt(profit, 600 ether, "vulnerable Vault should pay ~649.60 WETH");
    }

    /// Patched: the same attack reverts at the native mint; nothing is minted, no profit.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 supplyBefore = IFS(uniBTC).totalSupply();
        uint256 vaultEthBefore = VulVault.balance;

        vm.startPrank(attacker);
        Attacker attackerC = new Attacker{salt: SALT}(); // CREATE2: the CREATE address collides
        vm.expectRevert(bytes(""));
        attackerC.attack();
        vm.stopPrank();

        emit log_named_decimal_uint("patched: attacker WETH", IFS(weth).balanceOf(attacker), 18);
        emit log_named_decimal_uint("patched: uniBTC supply change", IFS(uniBTC).totalSupply() - supplyBefore, 8);
        assertEq(IFS(weth).balanceOf(attacker), 0, "attacker must not profit");
        assertEq(IFS(uniBTC).totalSupply(), supplyBefore, "no uniBTC may be minted");
        assertEq(VulVault.balance, vaultEthBefore, "Vault ETH unchanged");

        // The simple 200 ETH native mint from testPoCMinimal is gone too.
        vm.deal(attacker, 200 ether);
        vm.prank(attacker);
        vm.expectRevert(bytes(""));
        VAULT.mint{value: 200 ether}();
        assertEq(IFS(uniBTC).balanceOf(attacker), 0, "no uniBTC for ETH");
    }

    /// Grants DEFAULT_ADMIN_ROLE to a fresh test address (AccessControlUpgradeable._roles
    /// is at slot 101 of the Vault proxy's storage; RoleData.members is its first field).
    function _testAdmin() internal returns (address admin) {
        admin = makeAddr("admin");
        bytes32 roleSlot = keccak256(abi.encode(bytes32(0), ACCESS_CONTROL_ROLES_SLOT));
        vm.store(VulVault, keccak256(abi.encode(admin, roleSlot)), bytes32(uint256(1)));
        assertTrue(VAULT.hasRole(bytes32(0), admin), "test admin granted");
    }

    /// The patch keeps the wrapped-BTC path: depositing 1 WBTC mints exactly 1 uniBTC.
    /// The fork state (anvil_state.json) reads caps[WBTC] = 0, so mint() would revert with
    /// USR003 on the original code too; an admin first sets the cap to the tracked supply
    /// plus exactly the amount minted.
    function test_patched_wrappedBtcMintStillWorks() public {
        _applyPatch();
        address user = makeAddr("user");
        uint256 amount = 1e8; // 1 WBTC (8 decimals)
        uint256 wbtcSupply = ISupplyFeeder(VAULT.supplyFeeder()).totalSupply(WBTC);
        emit log_named_decimal_uint("fork block: WBTC supply tracked", wbtcSupply, 8);
        emit log_named_decimal_uint("fork block: WBTC cap", VAULT.caps(WBTC), 8);
        address admin = _testAdmin();
        vm.prank(admin);
        VAULT.setCap(WBTC, wbtcSupply + amount);
        deal(WBTC, user, amount);
        assertFalse(VAULT.paused(WBTC), "WBTC minting is live at the fork block");

        uint256 vaultWbtcBefore = IFS(WBTC).balanceOf(VulVault);
        vm.startPrank(user);
        IFS(WBTC).approve(VulVault, amount);
        VAULT.mint(WBTC, amount);
        vm.stopPrank();

        emit log_named_decimal_uint("patched: user uniBTC after 1 WBTC", IFS(uniBTC).balanceOf(user), 8);
        assertEq(IFS(uniBTC).balanceOf(user), amount, "1 WBTC mints 1 uniBTC");
        assertEq(IFS(WBTC).balanceOf(user), 0, "WBTC pulled from the user");
        assertEq(IFS(WBTC).balanceOf(VulVault) - vaultWbtcBefore, amount, "Vault holds the WBTC");
    }

    /// The patch's setCap() guard: an admin can no longer configure a cap for NATIVE_BTC,
    /// but can still set caps for wrapped BTC tokens.
    function test_patched_setCapRejectsNativeBtc() public {
        _applyPatch();
        address admin = _testAdmin();

        address nativeBtc = VAULT.NATIVE_BTC();
        vm.prank(admin);
        vm.expectRevert(bytes("SYS011"));
        VAULT.setCap(nativeBtc, 1e30);

        vm.prank(admin);
        VAULT.setCap(WBTC, 123e8);
        assertEq(VAULT.caps(WBTC), 123e8, "wrapped-BTC cap still settable");
    }
}
